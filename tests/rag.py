#!/usr/bin/env python3
import importlib.util
import pathlib
import socket
import subprocess
import unittest
from unittest.mock import patch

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
                 ".env", "private/secret.py", "docs/passwords.md", "models/large.gguf"]
        result = subprocess.CompletedProcess([], 0, stdout=("\0".join(names) + "\0").encode())
        with patch.object(subprocess, "run", return_value=result):
            self.assertEqual(list(client.tracked_files(ROOT)), names[:3])


if __name__ == "__main__":
    unittest.main()
