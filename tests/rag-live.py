#!/usr/bin/env python3
"""Explicit live smoke test; creates and removes two named test memories."""
import argparse
import importlib.util
from pathlib import Path
import uuid

ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location("rag_client", ROOT / "tools/rag-client.py")
client = importlib.util.module_from_spec(spec)
spec.loader.exec_module(client)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--host", required=True)
    parser.add_argument("--web", action="store_true", help="Explicitly query public web search")
    args = parser.parse_args()
    namespace = "live-test-" + uuid.uuid4().hex[:12]
    key = "architecture"
    try:
        client.request(args.host, "/memory", {
            "namespace": namespace, "key": key,
            "content": "DEN stores embeddings in PostgreSQL. Inference stays on the workstation.",
        })
        result = client.request(args.host, "/query", {
            "namespace": namespace, "query": "Where are embeddings stored?",
        })
        assert result["evidence"][0]["source"] == "memory:architecture"
        assert "PostgreSQL" in result["evidence"][0]["content"]
        isolated = client.request(args.host, "/query", {
            "namespace": namespace + "-other", "query": "Where are embeddings stored?",
        })
        assert isolated["evidence"] == [], "Namespace isolation failed"
        print("PASS: persistent memory, semantic retrieval, source attribution and namespace isolation")
        for path, data in [
            ("/index", {"namespace": namespace, "source": "memory:forged",
                        "revision": "test", "content": "forbidden"}),
            ("/sync", {"namespace": namespace, "sources": []}),
        ]:
            try:
                client.request(args.host, path, data)
            except ValueError as error:
                assert "HTTP 400" in str(error), error
            else:
                raise AssertionError(f"Invalid request accepted: {path}")
        print("PASS: memory-write boundary and empty-manifest protection")
        if args.web:
            result = client.request(args.host, "/web/search", {
                "namespace": namespace, "query": "PostgreSQL pgvector official documentation",
            })
            assert result["results"]
            try:
                client.request(args.host, "/web/fetch", {
                    "namespace": namespace, "url": "http://127.0.0.1",
                })
            except ValueError as error:
                assert "HTTP 502" in str(error), error
            else:
                raise AssertionError("Private web target accepted")
            print("PASS: live web search and private-target blocking")
    finally:
        client.request(args.host, "/forget", {"namespace": namespace, "key": key})
    result = client.request(args.host, "/query", {
        "namespace": namespace, "query": "Where are embeddings stored?",
    })
    assert result["evidence"] == [], "Memory deletion failed"
    print("PASS: explicit memory deletion")


if __name__ == "__main__":
    main()
