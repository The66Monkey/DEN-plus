#!/usr/bin/env python3
"""Root-owned SSH entry point; accepts one bounded request on stdin."""
import json
import os
from pathlib import Path
import sys
import urllib.error
import urllib.request


def main():
    if os.geteuid() != 0:
        raise ValueError("Run through sudo using the installed DEN+ entry point")
    secrets = Path("/srv/den/plus/deployment/private/rag.env")
    values = dict(line.split("=", 1) for line in secrets.read_text().splitlines() if "=" in line)
    raw = sys.stdin.buffer.read(2 * 1024 * 1024 + 1)
    if len(raw) > 2 * 1024 * 1024:
        raise ValueError("Request too large")
    request = json.loads(raw)
    path = request["path"]
    if path not in {"/query", "/index", "/sync", "/memory", "/forget", "/web/search", "/web/fetch"}:
        raise ValueError("Unsupported endpoint")
    payload = json.dumps(request["data"]).encode()
    req = urllib.request.Request(
        "http://127.0.0.1:28414" + path, data=payload,
        headers={"Content-Type": "application/json", "Authorization": "Bearer " + values["RAG_API_TOKEN"]},
    )
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
    try:
        with opener.open(req, timeout=180) as response:
            print(response.read().decode())
    except urllib.error.HTTPError as error:
        raise ValueError(f"Retrieval HTTP {error.code}: {error.read(4096).decode()}") from error


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, KeyError) as error:
        print(f"Retrieval failed: {error}", file=sys.stderr)
        sys.exit(1)
