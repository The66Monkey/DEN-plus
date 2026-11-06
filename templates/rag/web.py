#!/usr/bin/env python3
"""Public-web-only fetcher, deployed exclusively inside a VPN namespace."""
import hmac
import http.client
import ipaddress
import json
import logging
import os
import socket
import ssl
import urllib.parse
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

LOG = logging.getLogger("den-rag-web")
MAX_BYTES = 2 * 1024 * 1024


def public_target(url):
    parsed = urllib.parse.urlsplit(url)
    if (parsed.scheme not in {"http", "https"} or not parsed.hostname
            or parsed.username or parsed.password or parsed.fragment
            or parsed.port not in {None, 80, 443}):
        raise ValueError("Only public HTTP(S) URLs without credentials/fragments are allowed")
    answers = socket.getaddrinfo(parsed.hostname, parsed.port or (
        443 if parsed.scheme == "https" else 80), type=socket.SOCK_STREAM)
    addresses = [answer[4][0] for answer in answers]
    if not addresses or any(not ipaddress.ip_address(a).is_global for a in addresses):
        raise ValueError("Private, reserved and mixed public/private DNS targets are blocked")
    return parsed, next((a for a in addresses if ":" not in a), addresses[0])


def fetch(url, redirects=4):
    from bs4 import BeautifulSoup

    for attempt in range(redirects + 1):
        parsed, address = public_target(url)
        port = parsed.port or (443 if parsed.scheme == "https" else 80)
        connection = http.client.HTTPConnection(parsed.hostname, port, timeout=15)
        sock = socket.create_connection((address, port), timeout=15)
        if parsed.scheme == "https":
            try:
                sock = ssl.create_default_context().wrap_socket(sock, server_hostname=parsed.hostname)
            except (OSError, ssl.SSLError):
                sock.close()
                raise
        connection.sock = sock
        try:
            path = urllib.parse.urlunsplit(("", "", parsed.path or "/", parsed.query, ""))
            connection.request("GET", path, headers={"User-Agent": "DEN-plus-RAG/1.0",
                                                     "Accept-Encoding": "identity"})
            response = connection.getresponse()
            if response.status in {301, 302, 303, 307, 308}:
                location = response.getheader("Location")
                if not location or attempt == redirects:
                    raise ValueError("Missing or excessive redirects")
                url = urllib.parse.urljoin(url, location)
                continue
            if response.status != 200:
                raise ValueError(f"Web server returned HTTP {response.status}")
            kind = response.getheader("Content-Type", "").split(";")[0].strip().lower()
            if kind not in {"text/html", "text/plain", "application/xhtml+xml"}:
                raise ValueError("Only HTML and plain text pages are supported")
            body = response.read(MAX_BYTES + 1)
            if len(body) > MAX_BYTES:
                raise ValueError("Page exceeds the 2 MiB limit")
            if kind == "text/plain":
                content = body.decode("utf-8", errors="replace")
            else:
                soup = BeautifulSoup(body, "html.parser")
                for tag in soup(["script", "style", "nav", "footer", "header"]):
                    tag.decompose()
                content = soup.get_text(" ", strip=True)
            content = content[:24000].strip()
            if not content:
                raise ValueError("Page contains no usable text")
            return {"url": url, "content": content, "untrusted": True}
        finally:
            connection.close()
    raise ValueError("Too many redirects")


def search(query):
    if not isinstance(query, str) or not 1 <= len(query) <= 500:
        raise ValueError("Search query must contain 1-500 characters")
    url = "http://127.0.0.1:8080/search?" + urllib.parse.urlencode({"q": query, "format": "json"})
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
    with opener.open(url, timeout=40) as response:
        body = response.read(MAX_BYTES + 1)
    if len(body) > MAX_BYTES:
        raise ValueError("Search response too large")
    data = json.loads(body)
    results = [{"url": item["url"], "title": item.get("title", ""),
                "snippet": item.get("content", "")[:1000]}
               for item in data.get("results", [])[:5]]
    if not results:
        raise ValueError("Search returned no results; inspect SearXNG engine errors")
    return {"results": results, "untrusted": True}


class Handler(BaseHTTPRequestHandler):
    def log_message(self, fmt, *args):
        LOG.info("%s %s", self.command, self.path)

    def do_GET(self):
        body = b'{"status":"ok"}'
        self.send_response(200 if self.path == "/health" else 404)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_POST(self):
        status = 200
        if not hmac.compare_digest(self.headers.get("Authorization", ""),
                                   "Bearer " + os.environ["RAG_API_TOKEN"]):
            status, result = 401, {"error": "Unauthorized"}
        else:
            try:
                size = int(self.headers.get("Content-Length", "0"))
                if not 0 < size < 4096:
                    raise ValueError("Invalid request size")
                data = json.loads(self.rfile.read(size))
                if not isinstance(data, dict):
                    raise ValueError("Expected an object")
                if self.path == "/web/fetch":
                    url = data.get("url")
                    if not isinstance(url, str) or not 1 <= len(url) <= 2048:
                        raise ValueError("Invalid URL")
                    result = fetch(url)
                elif self.path == "/web/search":
                    result = search(data.get("query"))
                else:
                    raise ValueError("Unknown endpoint")
            except (ValueError, OSError, http.client.HTTPException) as error:
                LOG.warning("Web retrieval failed: %s", error)
                status, result = 502, {"error": str(error)}
        body = json.dumps(result).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def setup(self):
        super().setup()
        self.connection.settimeout(60)


if __name__ == "__main__":
    logging.basicConfig(level=logging.INFO)
    ThreadingHTTPServer(("0.0.0.0", 28415), Handler).serve_forever()
