#!/usr/bin/env python3
"""Private, CPU-only retrieval and explicit memory for DEN+."""
import hashlib
import hmac
import json
import logging
import math
import os
import re
import threading
import time
import urllib.error
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

DIMENSIONS = 384
MAX_BODY = 2 * 1024 * 1024
MODEL = "sentence-transformers/all-MiniLM-L6-v2"
MODEL_REVISION = "1110a243fdf4706b3f48f1d95db1a4f5529b4d41"
LOG = logging.getLogger("den-rag")


class InvalidRequest(ValueError):
    pass


def text_field(data, key, limit, pattern=None):
    value = data.get(key)
    if not isinstance(value, str) or not value.strip() or len(value) > limit:
        raise InvalidRequest(f"{key} must contain 1-{limit} characters")
    if pattern and not re.fullmatch(pattern, value):
        raise InvalidRequest(f"Invalid {key}")
    return value


def chunks(text, size=1200, overlap=160):
    text = text.replace("\x00", "").strip()
    return [text[start:start + size] for start in range(0, len(text), size - overlap)]


def vector(value):
    if len(value) != DIMENSIONS or not all(math.isfinite(float(x)) for x in value):
        raise ValueError("Invalid embedding")
    return "[" + ",".join(str(float(x)) for x in value) + "]"


def fuse(vector_ids, text_ids, limit):
    scores = {}
    for ranking in (vector_ids, text_ids):
        for rank, item in enumerate(ranking, 1):
            scores[item] = scores.get(item, 0) + 1 / (60 + rank)
    return sorted(scores, key=lambda item: (-scores[item], item))[:limit]


class Store:
    def __init__(self):
        import psycopg
        import torch
        from sentence_transformers import SentenceTransformer

        self.psycopg = psycopg
        torch.set_num_threads(2)
        self.model = SentenceTransformer(
            MODEL, revision=MODEL_REVISION, device="cpu", local_files_only=True,
            cache_folder="/app/backend/data/cache/embedding/models",
        )
        self.lock = threading.Lock()
        with self.connect() as db:
            db.execute("CREATE EXTENSION IF NOT EXISTS vector")
            db.execute("""
                CREATE TABLE IF NOT EXISTS rag_chunks (
                    id bigserial PRIMARY KEY,
                    namespace text NOT NULL,
                    source text NOT NULL,
                    revision text NOT NULL,
                    ordinal integer NOT NULL,
                    content text NOT NULL,
                    embedding vector(384) NOT NULL,
                    expires_at timestamptz,
                    updated_at timestamptz NOT NULL DEFAULT now(),
                    UNIQUE(namespace, source, ordinal)
                )
            """)
            db.execute("CREATE INDEX IF NOT EXISTS rag_vectors ON rag_chunks "
                       "USING hnsw (embedding vector_cosine_ops)")
            db.execute("CREATE INDEX IF NOT EXISTS rag_words ON rag_chunks "
                       "USING gin (to_tsvector('english',content))")
            db.execute("""
                CREATE TABLE IF NOT EXISTS rag_metadata (
                    key text PRIMARY KEY, value text NOT NULL
                )
            """)
            db.execute("INSERT INTO rag_metadata VALUES ('embedding_model', %s) "
                       "ON CONFLICT DO NOTHING", (MODEL,))
            actual = db.execute("SELECT value FROM rag_metadata WHERE key='embedding_model'").fetchone()[0]
            if actual != MODEL:
                raise ValueError("Embedding model changed; rebuild the index explicitly")
            db.execute("INSERT INTO rag_metadata VALUES ('embedding_revision', %s) "
                       "ON CONFLICT DO NOTHING", (MODEL_REVISION,))
            revision = db.execute("SELECT value FROM rag_metadata WHERE key='embedding_revision'").fetchone()[0]
            if revision != MODEL_REVISION:
                raise ValueError("Embedding revision changed; rebuild the index explicitly")

    def connect(self):
        return self.psycopg.connect(
            host="127.0.0.1", port=25432, dbname="den_rag", user="den_rag",
            password=os.environ["POSTGRES_PASSWORD"], connect_timeout=5,
            options="-c statement_timeout=15000 -c lock_timeout=5000",
        )

    def encode(self, texts):
        with self.lock:
            return self.model.encode(texts, normalize_embeddings=True).tolist()

    def namespace(self, data):
        return text_field(data, "namespace", 64, r"[a-zA-Z0-9][a-zA-Z0-9_.-]*")

    def index(self, data):
        namespace = self.namespace(data)
        source = text_field(data, "source", 512)
        revision = text_field(data, "revision", 128)
        content = text_field(data, "content", 128000)
        if source.startswith("memory:") and not data.get("_memory"):
            raise InvalidRequest("Use the explicit memory endpoint for memories")
        pieces = chunks(content)
        if not pieces:
            raise InvalidRequest("content must contain non-NUL text")
        embeddings = self.encode(pieces)
        expires = data.get("_expires")
        with self.connect() as db:
            db.execute("SELECT pg_advisory_xact_lock(hashtext(%s))", (namespace + "/" + source,))
            db.execute("DELETE FROM rag_chunks WHERE namespace=%s AND source=%s", (namespace, source))
            for ordinal, (piece, embedding) in enumerate(zip(pieces, embeddings)):
                db.execute(
                    "INSERT INTO rag_chunks "
                    "(namespace,source,revision,ordinal,content,embedding,expires_at) "
                    "VALUES (%s,%s,%s,%s,%s,%s::vector,to_timestamp(%s))",
                    (namespace, source, revision, ordinal, piece, vector(embedding), expires),
                )
        return {"source": source, "chunks": len(pieces), "revision": revision}

    def query(self, data):
        namespace = self.namespace(data)
        query = text_field(data, "query", 2000)
        embedding = vector(self.encode([query])[0])
        with self.connect() as db:
            db.execute("SET LOCAL hnsw.iterative_scan = strict_order")
            semantic = db.execute(
                "SELECT id FROM rag_chunks WHERE namespace=%s "
                "AND (expires_at IS NULL OR expires_at>now()) "
                "ORDER BY embedding <=> %s::vector LIMIT 16", (namespace, embedding),
            ).fetchall()
            lexical = db.execute(
                "SELECT id FROM rag_chunks WHERE namespace=%s "
                "AND (expires_at IS NULL OR expires_at>now()) "
                "AND to_tsvector('english',content) @@ plainto_tsquery('english',%s) "
                "ORDER BY ts_rank_cd(to_tsvector('english',content), "
                "plainto_tsquery('english',%s)) DESC,id LIMIT 16",
                (namespace, query, query),
            ).fetchall()
            ids = fuse([row[0] for row in semantic], [row[0] for row in lexical], 4)
            memory = db.execute(
                "SELECT id FROM rag_chunks WHERE namespace=%s AND source LIKE 'memory:%%' "
                "ORDER BY embedding <=> %s::vector LIMIT 1", (namespace, embedding),
            ).fetchall()
            if memory:
                remembered = memory[0][0]
                ids = [remembered] + [item for item in ids if item != remembered][:3]
            rows = db.execute(
                "SELECT id,source,revision,ordinal,content,updated_at FROM rag_chunks "
                "WHERE namespace=%s AND id=ANY(%s)", (namespace, ids),
            ).fetchall()
        by_id = {row[0]: {
            "source": row[1], "revision": row[2], "chunk": row[3],
            "content": row[4], "updated_at": row[5].isoformat(),
        } for row in rows}
        return {"namespace": namespace, "evidence": [by_id[item] for item in ids]}

    def sync(self, data):
        namespace = self.namespace(data)
        sources = data.get("sources")
        if not isinstance(sources, list) or not sources or len(sources) > 20000:
            raise InvalidRequest("sources must be a non-empty manifest; refusing an empty purge")
        if not all(isinstance(s, str) and s.startswith("repo:") and len(s) <= 512 for s in sources):
            raise InvalidRequest("Only repository sources belong in a sync manifest")
        with self.connect() as db:
            result = db.execute(
                "DELETE FROM rag_chunks WHERE namespace=%s AND source LIKE 'repo:%%' "
                "AND NOT (source=ANY(%s))", (namespace, sources),
            )
        return {"removed_chunks": result.rowcount}

    def dispatch(self, path, data):
        if path == "/query":
            return self.query(data)
        if path == "/index":
            return self.index(data)
        if path == "/sync":
            return self.sync(data)
        if path == "/memory":
            key = text_field(data, "key", 80, r"[a-zA-Z0-9][a-zA-Z0-9_.-]*")
            content = text_field(data, "content", 4000)
            return self.index({
                "namespace": self.namespace(data), "source": "memory:" + key,
                "revision": hashlib.sha256(content.encode()).hexdigest(),
                "content": content, "_memory": True,
            })
        if path == "/forget":
            key = text_field(data, "key", 80, r"[a-zA-Z0-9][a-zA-Z0-9_.-]*")
            with self.connect() as db:
                result = db.execute("DELETE FROM rag_chunks WHERE namespace=%s AND source=%s",
                                    (self.namespace(data), "memory:" + key))
            return {"removed_chunks": result.rowcount}
        if path in {"/web/search", "/web/fetch"}:
            if os.environ.get("RAG_WEB_ENABLED") != "yes":
                raise InvalidRequest("Online retrieval is disabled")
            self.namespace(data)
            key, limit = ("query", 500) if path.endswith("search") else ("url", 2048)
            value = text_field(data, key, limit)
            request = urllib.request.Request(
                "http://127.0.0.1:28415" + path,
                data=json.dumps({key: value}).encode(),
                headers={"Content-Type": "application/json",
                         "Authorization": "Bearer " + os.environ["RAG_API_TOKEN"]},
            )
            opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
            with opener.open(request, timeout=60) as response:
                result = json.load(response)
            if path.endswith("fetch"):
                result["index"] = self.index({
                    "namespace": data["namespace"], "source": result["url"],
                    "revision": hashlib.sha256(result["content"].encode()).hexdigest(),
                    "content": result["content"], "_expires": time.time() + 86400,
                })
            return result
        raise InvalidRequest("Unknown endpoint")


class Handler(BaseHTTPRequestHandler):
    def log_message(self, fmt, *args):
        LOG.info("%s %s", self.command, self.path)

    def reply(self, status, data):
        body = json.dumps(data).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        if self.path != "/health":
            self.reply(404, {"error": "Not found"})
            return
        try:
            with self.server.store.connect() as db:
                db.execute("SELECT 1")
            self.reply(200, {"status": "ok", "embedding_model": MODEL})
        except self.server.store.psycopg.Error:
            LOG.exception("Database health check failed")
            self.reply(503, {"error": "Database unavailable"})

    def do_POST(self):
        expected = "Bearer " + os.environ["RAG_API_TOKEN"]
        if not hmac.compare_digest(self.headers.get("Authorization", ""), expected):
            self.reply(401, {"error": "Unauthorized"})
            return
        try:
            length = int(self.headers.get("Content-Length", "0"))
            if not 0 < length <= MAX_BODY:
                raise InvalidRequest("Invalid request size")
            data = json.loads(self.rfile.read(length))
            if not isinstance(data, dict):
                raise InvalidRequest("Expected a JSON object")
            if any(key.startswith("_") for key in data):
                raise InvalidRequest("Internal fields are forbidden")
            self.reply(200, self.server.store.dispatch(self.path, data))
        except (ValueError, KeyError) as error:
            LOG.warning("Rejected request: %s", error)
            self.reply(400, {"error": str(error)})
        except urllib.error.HTTPError as error:
            detail = error.read(4096).decode("utf-8", errors="replace")
            LOG.warning("Web dependency returned HTTP %s: %s", error.code, detail)
            self.reply(502, {"error": f"Web retrieval HTTP {error.code}: {detail}"})
        except (self.server.store.psycopg.Error, OSError, urllib.error.URLError):
            LOG.exception("Retrieval dependency failed")
            self.reply(502, {"error": "Retrieval dependency failed; check den-plus rag logs"})

    def setup(self):
        super().setup()
        self.connection.settimeout(120)


def main():
    logging.basicConfig(level=logging.INFO)
    token = os.environ.get("RAG_API_TOKEN", "")
    if not re.fullmatch(r"[a-f0-9]{64}", token):
        raise ValueError("RAG_API_TOKEN must be a 64-character hexadecimal secret")
    server = ThreadingHTTPServer(("127.0.0.1", 28414), Handler)
    server.store = Store()
    LOG.info("DEN+ retrieval ready on localhost:28414")
    server.serve_forever()


if __name__ == "__main__":
    main()
