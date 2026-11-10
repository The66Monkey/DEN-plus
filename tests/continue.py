#!/usr/bin/env python3
"""Tests for local Continue/DEN protocol, failures and repeatable installation."""
import contextlib
import importlib.util
import io
import json
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]


def load(name, filename):
    spec = importlib.util.spec_from_file_location(name, ROOT / "tools" / filename)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


bridge = load("continue_den", "continue-den.py")
installer = load("continue_installer", "install-continue.py")


class ContinueTests(unittest.TestCase):
    def test_initialize_and_notifications(self):
        response = bridge.handle({"jsonrpc": "2.0", "id": 1, "method": "initialize"}, "den", "model")
        self.assertEqual(response["result"]["capabilities"], {"tools": {}})
        self.assertIsNone(bridge.handle(
            {"jsonrpc": "2.0", "method": "notifications/initialized"}, "den", "model"))

    def test_list_and_unknown_method(self):
        response = bridge.handle({"jsonrpc": "2.0", "id": 2, "method": "tools/list"}, "den", "model")
        self.assertEqual([item["name"] for item in response["result"]["tools"]],
                         ["local_review", "den_retrieve"])
        response = bridge.handle({"jsonrpc": "2.0", "id": 3, "method": "unknown"}, "den", "model")
        self.assertEqual(response["error"]["code"], -32601)
        self.assertEqual(bridge.handle([], "den", "model")["error"]["code"], -32600)

    def test_invalid_tool_input_is_explicit(self):
        for name, args in [
            ("invented", {}), ("den_review", {"code": "x", "requirements": ""}),
            ("den_review", {"code": "x" * 10001, "requirements": "r"}),
            ("den_review", {"code": "x", "requirements": "r", "extra": "x"}),
            ("den_retrieve", {"namespace": "../private", "query": "x"}),
        ]:
            with self.subTest(name=name, args=str(args)[:40]), contextlib.redirect_stderr(io.StringIO()):
                response = bridge.handle({"jsonrpc": "2.0", "id": 1, "method": "tools/call",
                                          "params": {"name": name, "arguments": args}}, "den", "model")
                self.assertIs(response["result"]["isError"], True)

    def test_review_payload_and_local_transport(self):
        result = subprocess.CompletedProcess([], 0, stdout=json.dumps({
            "model": "qwen2.5-coder:3b", "review": "A supported issue", "advisory": True,
        }), stderr="")
        with patch.object(bridge.subprocess, "run", return_value=result) as run:
            answer = bridge.call_tool("den", "qwen2.5-coder:3b", "den_review",
                                      {"code": "return x", "requirements": "x must be positive"})
        self.assertIs(answer["advisory"], True)
        payload = json.loads(run.call_args.kwargs["input"])
        self.assertEqual(payload["model"], "qwen2.5-coder:3b")
        self.assertFalse(payload["think"])
        self.assertEqual(payload["options"]["num_ctx"], 8192)
        self.assertEqual(payload["options"]["num_predict"], 1024)
        self.assertNotIn("tools", payload)
        self.assertEqual(run.call_args.args[0][-2], "den")

    def test_local_review_rejects_incomplete_empty_and_tool_answers(self):
        for result in [
            {"done": True, "done_reason": "length", "message": {"content": "partial"}},
            {"done": True, "done_reason": "stop", "message": {"content": ""}},
            {"done": True, "done_reason": "stop", "message": {"content": "x", "tool_calls": [{}]}},
        ]:
            response = unittest.mock.MagicMock()
            response.__enter__.return_value = io.StringIO(json.dumps(result))
            opener = unittest.mock.Mock()
            opener.open.return_value = response
            with patch.object(bridge.urllib.request, "build_opener", return_value=opener):
                with self.assertRaises(ValueError):
                    bridge.call_tool("den", "model", "local_review",
                                     {"code": "x", "requirements": "r"})

    def test_remote_failure_and_empty_retrieval(self):
        with patch.object(bridge.subprocess, "run", return_value=subprocess.CompletedProcess(
                [], 1, stdout="", stderr="Model missing")):
            with self.assertRaisesRegex(ValueError, "Model missing"):
                bridge.call_tool("den", "model", "den_review", {"code": "x", "requirements": "r"})
        with patch.object(bridge.client, "request", return_value={"evidence": []}):
            with self.assertRaisesRegex(ValueError, "No indexed evidence"):
                bridge.call_tool("den", "model", "den_retrieve", {"namespace": "den", "query": "x"})

    def test_unaccepted_den_reviewer_is_not_exposed_or_called(self):
        with patch.object(bridge, "call_tool") as call, contextlib.redirect_stderr(io.StringIO()):
            response = bridge.handle({
                "jsonrpc": "2.0", "id": 1, "method": "tools/call",
                "params": {"name": "den_review", "arguments": {"code": "x", "requirements": "r"}},
            }, "den", "model")
        call.assert_not_called()
        self.assertTrue(response["result"]["isError"])
        enabled = bridge.handle({"jsonrpc": "2.0", "id": 2, "method": "tools/list"},
                                "den", "model", enable_den_review=True)
        self.assertIn("den_review", [tool["name"] for tool in enabled["result"]["tools"]])

    def test_reuses_bounded_rag_client(self):
        evidence = [{"source": "repo:doc.md", "revision": "abc", "content": "x" * 10000}]
        with patch.object(bridge.client, "request", return_value={"evidence": evidence}) as request:
            result = bridge.call_tool("den", "model", "den_retrieve",
                                      {"namespace": "den-plus", "query": "backup"})
        self.assertEqual(request.call_args.args[:2], ("den", "/query"))
        self.assertLessEqual(len(result["evidence"]), 3500)
        self.assertFalse(result["current_working_tree"])

    def test_stdio_protocol(self):
        messages = [
            {"jsonrpc": "2.0", "id": 1, "method": "initialize",
             "params": {"protocolVersion": "2024-11-05", "capabilities": {}}},
            {"jsonrpc": "2.0", "method": "notifications/initialized"},
            {"jsonrpc": "2.0", "id": 2, "method": "tools/list"},
        ]
        result = subprocess.run(
            ["python3", str(ROOT / "tools/continue-den.py"), "--host", "den"],
            input="\n".join(map(json.dumps, messages)) + "\n", text=True,
            capture_output=True, check=True,
        )
        responses = list(map(json.loads, result.stdout.splitlines()))
        self.assertEqual([item["id"] for item in responses], [1, 2])
        self.assertEqual(len(responses[1]["result"]["tools"]), 2)

    def test_installer_preserves_unrelated_config_and_is_repeatable(self):
        import yaml

        with tempfile.TemporaryDirectory() as directory:
            home = Path(directory)
            config = home / ".continue/config.yaml"
            config.parent.mkdir()
            original = {
                "name": "Existing", "version": "1", "schema": "v1",
                "models": [{"name": "Q4", "model": "continue-qwen3.8-27b-q4:latest",
                            "provider": "ollama", "apiBase": "http://127.0.0.1:11434",
                            "defaultCompletionOptions": {"maxTokens": 4096},
                            "requestOptions": {"timeout": 1800}}],
                "rules": ["Preserve me"],
                "mcpServers": [{"name": "Existing", "command": "existing"}],
            }
            config.write_text(yaml.safe_dump(original))
            installer.install("den", "qwen2.5-coder:3b", home)
            first = yaml.safe_load(config.read_text())
            installer.install("den", "qwen2.5-coder:3b", home)
            second = yaml.safe_load(config.read_text())
            self.assertEqual(first, second)
            self.assertEqual(second["models"][0]["provider"], "openai")
            self.assertEqual(second["models"][0]["requestOptions"]["timeout"], 1800)
            self.assertEqual(second["models"][0]["defaultCompletionOptions"]["maxTokens"], 4096)
            self.assertEqual(second["mcpServers"][0], original["mcpServers"][0])
            self.assertEqual(second["rules"][0], "Preserve me")
            self.assertEqual(len(list(config.parent.glob("config.before-den-tools-*"))), 2)
            self.assertTrue((home / ".local/lib/continue-den/continue-den.py").is_file())


if __name__ == "__main__":
    unittest.main()
