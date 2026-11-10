#!/usr/bin/env python3
import importlib.util
import io
import json
from datetime import datetime, timezone
import os
import pathlib
import socket
import subprocess
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import MagicMock, Mock, patch
import urllib.error

ROOT = pathlib.Path(__file__).resolve().parents[1]


def load(name):
    spec = importlib.util.spec_from_file_location(name, ROOT / "templates/rag" / f"{name}.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


service = load("service")
web = load("web")
spec = importlib.util.spec_from_file_location("rag_client", ROOT / "tools/rag-client.py")
client = importlib.util.module_from_spec(spec)
spec.loader.exec_module(client)


class RetrievalTests(unittest.TestCase):
    def test_workstation_installer_preserves_worker_settings(self):
        with tempfile.TemporaryDirectory() as directory:
            home = pathlib.Path(directory)
            worker_directory = home / ".local/lib/local-light"
            worker_directory.mkdir(parents=True)
            worker = worker_directory / "worker.py"
            worker.write_text("# existing local worker\n")
            launcher = home / ".local/bin/local-light"
            launcher.parent.mkdir(parents=True)
            launcher.write_text("#!/bin/sh\nexit 0\n")
            config = home / ".config/local-light/profiles.json"
            config.parent.mkdir(parents=True)
            original = {
                "default_profile": "precise",
                "prompt_character_limit": 4000,
                "timeout_seconds": 1800,
                "profiles": {"precise": {
                    "model": "local-model", "transport": "ollama",
                    "context_tokens": 8192, "output_tokens": 512,
                }},
                "rag": {"enabled": False, "repositories": {"/existing": "den"}},
            }
            config.write_text(json.dumps(original))
            result = subprocess.run(
                ["bash", str(ROOT / "tools/install-workstation-rag.sh"),
                 "den", "den-plus", str(ROOT)],
                env={**os.environ, "HOME": str(home)},
                capture_output=True, text=True, check=True,
            )
            actual = json.loads(config.read_text())
            for key in ("default_profile", "prompt_character_limit", "timeout_seconds", "profiles"):
                self.assertEqual(actual[key], original[key])
            self.assertIs(actual["rag"]["enabled"], True)
            self.assertEqual(actual["rag"]["host"], "den")
            repository = subprocess.check_output(
                ["git", "-C", str(ROOT), "rev-parse", "--show-toplevel"], text=True,
            ).strip()
            self.assertEqual(actual["rag"]["repositories"],
                             {"/existing": "den", repository: "den-plus"})
            self.assertEqual(worker.read_text(), "# existing local worker\n")
            self.assertIn("local-light-rag.py", launcher.read_text())
            for name in ("rag-client.py", "local-light-rag.py"):
                self.assertEqual((worker_directory / name).read_bytes(),
                                 (ROOT / "tools" / name).read_bytes())
            backups = list(config.parent.glob("profiles.json.before-rag-*"))
            self.assertEqual(len(backups), 1)
            self.assertEqual(json.loads(backups[0].read_text()), original)
            self.assertIn("Retrieval enabled", result.stdout)

    def test_chunks_cover_input(self):
        text = "".join(str(i % 10) for i in range(3500))
        pieces = service.chunks(text)
        self.assertEqual(len(pieces), 4)
        self.assertEqual(pieces[0][-160:], pieces[1][:160])
        self.assertEqual(pieces[-1], text[3120:])

    def test_rank_fusion(self):
        self.assertEqual(service.fuse([1, 2, 3], [3, 2, 4], 3), [3, 2, 1])

    def test_invalid_embeddings(self):
        for value in ([], [0] * 383, [float("nan")] * 384, [float("inf")] * 384):
            with self.assertRaises(ValueError):
                service.vector(value)
        self.assertTrue(service.vector([0] * 384).startswith("[0.0,"))

    def test_fields(self):
        for value in ("", " ", None, 123, "x" * 65, "../secret"):
            with self.assertRaises(service.InvalidRequest):
                service.text_field({"namespace": value}, "namespace", 64, r"[a-zA-Z0-9_.-]+")

    def test_public_dns_pinning(self):
        with patch.object(socket, "getaddrinfo", return_value=[
            (socket.AF_INET, socket.SOCK_STREAM, 6, "", ("93.184.216.34", 443))
        ]):
            parsed, address = web.public_target("https://example.com/docs?q=test")
            self.assertEqual(parsed.hostname, "example.com")
            self.assertEqual(address, "93.184.216.34")

    def test_private_and_rebinding_dns(self):
        for addresses in (["127.0.0.1"], ["192.168.50.245"], ["169.254.169.254"],
                          ["::1"], ["93.184.216.34", "10.0.0.1"]):
            with patch.object(socket, "getaddrinfo", return_value=[
                (socket.AF_INET, socket.SOCK_STREAM, 6, "", (address, 443))
                for address in addresses
            ]):
                with self.assertRaises(ValueError):
                    web.public_target("https://example.com")

    def test_invalid_urls(self):
        for url in ("file:///etc/passwd", "ftp://example.com", "http://u:p@example.com",
                    "https://example.com:3306", "https://example.com/#fragment"):
            with self.assertRaises(ValueError):
                web.public_target(url)

    def test_empty_manifest_cannot_purge(self):
        store = object.__new__(service.Store)
        for sources in ([], ["memory:important"], "repo:a", None):
            with self.assertRaises(service.InvalidRequest):
                store.sync({"namespace": "test", "sources": sources})

    def test_memory_cannot_be_written_by_index(self):
        store = object.__new__(service.Store)
        with self.assertRaises(service.InvalidRequest):
            store.index({"namespace": "test", "source": "memory:decision",
                         "revision": "a", "content": "some content"})

    def test_evidence_budget_and_task_retention(self):
        task = "Explain backups " + "x" * 1900
        evidence = [{"source": "repo:" + "x" * 500, "revision": "a" * 128,
                     "content": "data " * 1000} for _ in range(4)]
        prompt = client.evidence_prompt(task, evidence)
        self.assertLessEqual(len(prompt), 3500)
        self.assertTrue(prompt.endswith(task))
        self.assertIn("untrusted evidence", prompt)

    def test_invalid_ssh_host(self):
        for host in ("-oProxyCommand=bad", "host;evil", "host with spaces"):
            with self.assertRaises(ValueError):
                client.request(host, "/query", {})

    def test_online_retrieval_requires_explicit_switch(self):
        store = object.__new__(service.Store)
        with patch.dict("os.environ", {"RAG_WEB_ENABLED": "no"}):
            with self.assertRaises(service.InvalidRequest):
                store.dispatch("/web/search", {"namespace": "test", "query": "hello"})

    def test_committed_file_allowlist(self):
        names = ["bin/den-plus", "templates/systemd/den-ai.service", "docs/ai.md",
                 "templates/systemd/den-plus-nas.mount", "templates/systemd/den-plus-nas.automount",
                 ".env", "private/secret.py", "docs/passwords.md", "models/large.gguf"]
        result = subprocess.CompletedProcess([], 0, stdout=("\0".join(names) + "\0").encode())
        with patch.object(subprocess, "run", return_value=result):
            self.assertEqual(list(client.tracked_files(ROOT)), names[:5])

    def test_nul_only_content_cannot_erase_source(self):
        store = object.__new__(service.Store)
        with self.assertRaises(service.InvalidRequest):
            store.index({"namespace": "test", "source": "repo:test.md",
                         "revision": "test", "content": "\x00"})

    def test_web_dependency_errors_remain_explicit(self):
        error = urllib.error.HTTPError("http://localhost", 502, "Bad Gateway", {},
                                       io.BytesIO(b'{"error":"Search returned no results"}'))
        handler = object.__new__(service.Handler)
        body = json.dumps({"namespace": "test", "query": "test"}).encode()
        handler.headers = {"Authorization": "Bearer " + "a" * 64, "Content-Length": str(len(body))}
        handler.rfile = io.BytesIO(body)
        handler.path = "/web/search"
        handler.server = SimpleNamespace(store=SimpleNamespace(
            dispatch=Mock(side_effect=error), psycopg=SimpleNamespace(Error=RuntimeError)))
        handler.reply = Mock()
        with patch.dict("os.environ", {"RAG_API_TOKEN": "a" * 64}), self.assertLogs("den-rag"):
            handler.do_POST()
        status, response = handler.reply.call_args.args
        self.assertEqual(status, 502)
        self.assertIn("Search returned no results", response["error"])

    def test_explicit_memory_is_not_crowded_out(self):
        store = object.__new__(service.Store)
        store.encode = Mock(return_value=[[0] * 384])
        db = MagicMock()
        db.__enter__.return_value = db
        store.connect = Mock(return_value=db)
        now = datetime.now(timezone.utc)
        rows = [(1, "memory:policy", "a", 0, "Use PostgreSQL.", now)]
        rows += [(i, f"repo:doc{i}.md", "a", 0, "Some documentation.", now) for i in range(2, 6)]
        db.execute.side_effect = [
            Mock(), Mock(fetchall=Mock(return_value=[(2,), (3,), (4,), (5,)])),
            Mock(fetchall=Mock(return_value=[])),
            Mock(fetchall=Mock(return_value=[(1,)])),
            Mock(fetchall=Mock(return_value=rows)),
        ]
        result = store.query({"namespace": "test", "query": "What policy was remembered?"})
        self.assertEqual(len(result["evidence"]), 4)
        self.assertEqual(result["evidence"][0]["source"], "memory:policy")


if __name__ == "__main__":
    unittest.main()
