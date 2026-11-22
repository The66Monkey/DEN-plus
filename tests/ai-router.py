#!/usr/bin/env python3
import importlib.util
import json
import sys
import threading
import time
import unittest
import urllib.error
import urllib.request
from concurrent.futures import ThreadPoolExecutor
from unittest.mock import patch
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from tempfile import TemporaryDirectory


ROOT = Path(__file__).resolve().parents[1]
SPEC = importlib.util.spec_from_file_location("ollama_router", ROOT / "templates/ollama-router.py")
router = importlib.util.module_from_spec(SPEC)
sys.modules[SPEC.name] = router
SPEC.loader.exec_module(router)


class FakeOllamaHandler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, message, *args):
        pass

    def _reply(self, value, content_type="application/json"):
        body = json.dumps(value, separators=(",", ":")).encode()
        self.send_response(200)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        if self.path == "/api/tags":
            self._reply({"models": self.server.models})
            return
        if self.path == "/api/ps":
            self._reply({"models": []})
            return
        self._reply({"version": "test"})

    def do_POST(self):
        length = int(self.headers.get("Content-Length", "0"))
        request = json.loads(self.rfile.read(length))
        self.server.requests.append(request)
        if self.server.block_first and len(self.server.requests) == 1:
            self.server.request_started.set()
            if not self.server.release_request.wait(timeout=5):
                self.send_error(500, "Test request was not released.")
                return
        if self.server.mode == "error":
            if request.get("stream", True):
                self._reply({"error": "model load failed"}, "application/x-ndjson")
            else:
                self._reply({"error": "model load failed"})
            return
        if self.server.mode == "partial-error":
            first = b'{"model":"qwen:latest","message":{"role":"assistant","content":"partial"},"done":false}\n'
            second = b'{"error":"connection ended"}\n'
            self.send_response(200)
            self.send_header("Content-Type", "application/x-ndjson")
            self.send_header("Connection", "close")
            self.end_headers()
            self.wfile.write(first + second)
            return
        if self.server.mode == "slow":
            result = {
                "model": "qwen:latest",
                "message": {"role": "assistant", "content": "late"},
                "done": True,
            }
            if request.get("stream", True):
                body = (json.dumps(result, separators=(",", ":")) + "\n").encode()
                content_type = "application/x-ndjson"
            else:
                body = json.dumps(result).encode()
                content_type = "application/json"
            self.send_response(200)
            self.send_header("Content-Type", content_type)
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.flush()
            time.sleep(0.5)
            try:
                self.wfile.write(body)
            except BrokenPipeError:
                pass
            return
        model = request["model"]
        response_model = model if self.server.remote else "llama3.2:3b"
        content = "remote" if self.server.remote else "local"
        result = {
            "model": response_model,
            "message": {"role": "assistant", "content": content},
            "done": True,
        }
        if request.get("stream", True):
            self._reply(result, "application/x-ndjson")
        else:
            self._reply(result)


class OllamaRouterTests(unittest.TestCase):
    def setUp(self):
        self.temp = TemporaryDirectory()
        self.servers = []
        self.threads = []
        self.local = self._fake_server(remote=False)
        self.remote = self._fake_server(remote=True)
        self.state = router.RouterState(
            self._url(self.local),
            self._url(self.remote),
            "llama3.2:3b",
            str(Path(self.temp.name) / "cache" / "models.json"),
        )
        self.proxy = router.OllamaRouterServer(("127.0.0.1", 0), self.state)
        self._start(self.proxy)
        self.url = self._url(self.proxy)

    def tearDown(self):
        for server in reversed(self.servers):
            server.shutdown()
            server.server_close()
        for thread in self.threads:
            thread.join(timeout=2)
        self.temp.cleanup()

    def _fake_server(self, remote):
        server = ThreadingHTTPServer(("127.0.0.1", 0), FakeOllamaHandler)
        server.remote = remote
        model = "qwen:latest" if remote else "llama3.2:3b"
        server.models = [{"name": model, "model": model}]
        server.mode = "ok"
        server.requests = []
        server.block_first = False
        server.request_started = threading.Event()
        server.release_request = threading.Event()
        self._start(server)
        return server

    def _start(self, server):
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        self.servers.append(server)
        self.threads.append(thread)

    @staticmethod
    def _url(server):
        return f"http://127.0.0.1:{server.server_address[1]}"

    def _get(self, path):
        with urllib.request.urlopen(self.url + path, timeout=5) as response:
            return json.loads(response.read())

    def _post(self, payload, path="/api/chat"):
        request = urllib.request.Request(
            self.url + path,
            data=json.dumps(payload).encode(),
            headers={"Content-Type": "application/json"},
            method="POST",
        )
        try:
            with urllib.request.urlopen(request, timeout=5) as response:
                return response.status, response.read()
        except urllib.error.HTTPError as error:
            status, body = error.code, error.read()
            error.close()
            return status, body

    def test_model_catalog_merges_local_and_cached_workstation_models(self):
        tags = self._get("/api/tags")
        self.assertEqual({item["name"] for item in tags["models"]}, {"llama3.2:3b", "qwen:latest"})
        self.assertTrue(Path(self.state.cache_file).is_file())

    def test_catalog_refresh_replaces_deleted_models_without_waiting_for_ttl(self):
        self._get("/api/tags")
        for models in (
            [{"name": "replacement:latest", "model": "replacement:latest"}],
            [],
        ):
            with self.subTest(models=models):
                self.remote.models = models
                tags = self._get("/api/tags")
                expected = {"llama3.2:3b"} | {item["name"] for item in models}
                self.assertEqual({item["name"] for item in tags["models"]}, expected)
                with open(self.state.cache_file, encoding="utf-8") as cache:
                    self.assertEqual(json.load(cache), models)

    def test_remote_request_succeeds_without_fallback(self):
        status, body = self._post({"model": "qwen:latest"})
        self.assertEqual(status, 200)
        chunks = [json.loads(line) for line in body.splitlines()]
        self.assertEqual(chunks[-1]["message"]["content"], "remote")
        self.assertEqual(chunks[-1]["model"], "qwen:latest")
        self.assertEqual(self.local.requests, [])

    def test_remote_load_error_retries_with_local_model_and_hides_substitution(self):
        self.remote.mode = "error"
        status, body = self._post({"model": "qwen:latest"})
        self.assertEqual(status, 200)
        chunks = [json.loads(line) for line in body.splitlines()]
        self.assertEqual(chunks[-1]["message"]["content"], "local")
        self.assertEqual(chunks[-1]["model"], "qwen:latest")
        self.assertEqual(self.local.requests[-1]["model"], "llama3.2:3b")

    def test_unavailable_remote_model_metadata_uses_local_fallback_metadata(self):
        self.remote.mode = "error"
        status, _ = self._post({"model": "qwen:latest"}, path="/api/show")
        self.assertEqual(status, 200)
        self.assertEqual(self.local.requests[-1]["model"], "llama3.2:3b")

    def test_non_streaming_remote_error_also_retries(self):
        self.remote.mode = "error"
        status, body = self._post({"model": "qwen:latest", "stream": False})
        self.assertEqual(status, 200)
        result = json.loads(body)
        self.assertEqual(result["message"]["content"], "local")
        self.assertEqual(result["model"], "qwen:latest")

    def test_remote_failure_after_output_does_not_mix_in_fallback(self):
        self.remote.mode = "partial-error"
        status, body = self._post({"model": "qwen:latest"})
        self.assertEqual(status, 200)
        chunks = [json.loads(line) for line in body.splitlines()]
        self.assertEqual(chunks[0]["message"]["content"], "partial")
        self.assertIn("error", chunks[1])
        self.assertEqual(self.local.requests, [])

    def test_slow_remote_response_does_not_trigger_fallback(self):
        self.remote.mode = "slow"
        original_open = router.OllamaRouterHandler._open

        def short_read_timeout(handler, base_url, method, body=None, timeout=router.READ_TIMEOUT):
            connection, response = original_open(handler, base_url, method, body, timeout)
            if base_url == self.state.remote_url:
                connection.sock.settimeout(0.1)
            return connection, response

        with patch.object(router.OllamaRouterHandler, "_open", short_read_timeout):
            for stream in (True, False):
                status, body = self._post({"model": "qwen:latest", "stream": stream})
                self.assertEqual(status, 504)
                self.assertIn("longer than expected", json.loads(body)["error"])
        self.assertEqual(self.local.requests, [])

    def test_offline_workstation_uses_cached_model_and_falls_back(self):
        self._get("/api/tags")
        self.remote.shutdown()
        self.remote.server_close()
        self.servers.remove(self.remote)
        self.state = router.RouterState(
            self._url(self.local),
            self._url(self.remote),
            "llama3.2:3b",
            self.state.cache_file,
        )
        self.proxy.router_state = self.state
        tags = self._get("/api/tags")
        self.assertEqual(
            {item["name"] for item in tags["models"]}, {"llama3.2:3b", "qwen:latest"}
        )
        status, body = self._post({"model": "qwen:latest"})
        self.assertEqual(status, 200)
        chunks = [json.loads(line) for line in body.splitlines()]
        self.assertEqual(chunks[-1]["message"]["content"], "local")
        self.assertEqual(self.local.requests[-1]["model"], "llama3.2:3b")

    def test_failure_of_both_models_returns_an_error(self):
        self.remote.mode = "error"
        self.local.mode = "error"
        status, body = self._post({"model": "qwen:latest"})
        self.assertEqual(status, 502)
        self.assertIn("could not complete", json.loads(body)["error"])

    def test_busy_model_is_shared_per_machine_then_released(self):
        for server, first_model, next_model, other_model in (
            (self.remote, "qwen:latest", "other-qwen:latest", "llama3.2:3b"),
            (self.local, "llama3.2:3b", "other-llama:latest", "qwen:latest"),
        ):
            with self.subTest(machine="workstation" if server.remote else "DEN"):
                server.models.append({"name": next_model, "model": next_model})
                self._get("/api/tags")
                server.requests.clear()
                server.block_first = True
                with ThreadPoolExecutor(max_workers=1) as pool:
                    first = pool.submit(self._post, {"model": first_model})
                    try:
                        self.assertTrue(server.request_started.wait(timeout=3))
                        status, body = self._post({"model": next_model, "stream": False})
                        self.assertEqual(status, 200)
                        self.assertEqual(json.loads(body)["model"], next_model)
                        self.assertEqual(server.requests[-1]["model"], first_model)
                        status, _ = self._post({"model": other_model})
                        self.assertEqual(status, 200)
                        other = self.local if server.remote else self.remote
                        self.assertEqual(other.requests[-1]["model"], other_model)
                    finally:
                        server.release_request.set()
                    self.assertEqual(first.result(timeout=3)[0], 200)
                server.block_first = False
                status, _ = self._post({"model": next_model})
                self.assertEqual(status, 200)
                self.assertEqual(server.requests[-1]["model"], next_model)

    def test_model_lock_is_released_when_inference_raises(self):
        with patch.object(router.OllamaRouterHandler, "_run_inference", side_effect=RuntimeError):
            handler = object.__new__(router.OllamaRouterHandler)
            handler.server = self.proxy
            with self.assertRaises(RuntimeError):
                handler._inference(
                    {"model": "qwen:latest"}, "qwen:latest", self.state.remote_url, True
                )
        self.assertEqual(self.state.busy_models, {})

    def test_shared_qwen_keep_alive_preserves_thinking_and_explicit_overrides(self):
        for extra, expected in (
            ({}, "10m"),
            ({"keep_alive": 0, "think": True}, 0),
        ):
            with self.subTest(extra=extra):
                payload = {"model": router.SHARED_QWEN_MODEL, **extra}
                status, _ = self._post(payload)
                self.assertEqual(status, 200)
                forwarded = self.remote.requests[-1]
                self.assertEqual(forwarded["keep_alive"], expected)
                self.assertEqual("think" in forwarded, "think" in payload)
                if "think" in payload:
                    self.assertEqual(forwarded["think"], payload["think"])

    def test_shared_qwen_keep_alive_does_not_extend_den_fallback_residency(self):
        self.remote.mode = "error"
        status, _ = self._post({"model": router.SHARED_QWEN_MODEL})
        self.assertEqual(status, 200)
        self.assertEqual(self.remote.requests[-1]["keep_alive"], "10m")
        self.assertNotIn("keep_alive", self.local.requests[-1])
        self.assertNotIn("options", self.local.requests[-1])

    def test_shared_qwen_thinking_sampling_defaults_and_overrides(self):
        defaults = {
            "temperature": 1.0, "top_p": 0.95, "top_k": 20,
            "min_p": 0.0, "presence_penalty": 0.0, "repeat_penalty": 1.0,
        }
        for options in ({}, {"temperature": 0, "repeat_penalty": 1.2, "num_ctx": 8192}):
            with self.subTest(options=options):
                status, _ = self._post({
                    "model": router.SHARED_QWEN_MODEL, "options": options,
                })
                self.assertEqual(status, 200)
                self.assertEqual(self.remote.requests[-1]["options"], {**defaults, **options})

    def test_sampling_defaults_do_not_change_non_thinking_or_other_models(self):
        for model, extra in (
            (router.SHARED_QWEN_MODEL, {"think": False}),
            ("qwen:latest", {}),
            ("llama3.2:3b", {}),
        ):
            with self.subTest(model=model):
                status, _ = self._post({"model": model, "options": {"top_k": 12}, **extra})
                self.assertEqual(status, 200)
                server = self.local if model == "llama3.2:3b" else self.remote
                self.assertEqual(server.requests[-1]["options"], {"top_k": 12})

    def test_invalid_shared_qwen_options_return_error_and_release_lock(self):
        status, body = self._post({"model": router.SHARED_QWEN_MODEL, "options": []})
        self.assertEqual(status, 400)
        self.assertIn("options", json.loads(body)["error"])
        self.assertEqual(self.remote.requests, [])
        self.assertEqual(self.state.busy_models, {})


if __name__ == "__main__":
    unittest.main()
