#!/usr/bin/env python3
import http.client
import json
import logging
import os
import socket
import tempfile
import threading
import time
from contextlib import contextmanager
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlsplit


LOG = logging.getLogger("den-ai-router")
CONNECT_TIMEOUT = 5
READ_TIMEOUT = 1800
MODEL_CACHE_TTL = 30
MAX_REQUEST_BYTES = 64 * 1024 * 1024
SHARED_QWEN_MODEL = "qwen3.8-27b-ud-q4_k_m:latest"


class UpstreamFailure(Exception):
    pass


def endpoint(value, required=True):
    if not value and not required:
        return None
    parsed = urlsplit(value)
    if parsed.scheme != "http" or parsed.hostname != "127.0.0.1" or not parsed.port:
        raise ValueError("Ollama endpoints must use an explicit localhost HTTP port.")
    if parsed.path or parsed.query or parsed.fragment or parsed.username or parsed.password:
        raise ValueError("Ollama endpoints cannot include credentials or URL paths.")
    return value.rstrip("/")


def model_names(models):
    names = set()
    for model in models:
        if isinstance(model, dict):
            for key in ("name", "model"):
                name = model.get(key)
                if isinstance(name, str) and name:
                    names.add(name)
                    if ":" not in name:
                        names.add(name + ":latest")
    return names


class RouterState:
    def __init__(self, local_url, remote_url, fallback_model, cache_file):
        self.local_url = endpoint(local_url)
        self.remote_url = endpoint(remote_url, required=False)
        if not fallback_model:
            raise ValueError("A fallback model is required.")
        self.fallback_model = fallback_model
        self.cache_file = cache_file
        self.remote_models = self._read_cache()
        self.last_remote_refresh = 0
        self.refresh_lock = threading.Lock()
        self.busy_lock = threading.Lock()
        self.busy_models = {}

    @contextmanager
    def use_model(self, base_url, requested_model):
        with self.busy_lock:
            active_model, count = self.busy_models.get(base_url, (requested_model, 0))
            self.busy_models[base_url] = (active_model, count + 1)
        try:
            yield active_model
        finally:
            with self.busy_lock:
                active_model, count = self.busy_models[base_url]
                if count == 1:
                    del self.busy_models[base_url]
                else:
                    self.busy_models[base_url] = (active_model, count - 1)

    def _read_cache(self):
        try:
            with open(self.cache_file, encoding="utf-8") as cache:
                models = json.load(cache)
        except FileNotFoundError:
            return []
        except (OSError, ValueError):
            LOG.exception("Could not read the cached workstation model list.")
            return []
        if not isinstance(models, list) or not all(isinstance(item, dict) for item in models):
            LOG.error("Ignoring an invalid cached workstation model list.")
            return []
        return models

    def _write_cache(self, models):
        directory = os.path.dirname(self.cache_file)
        os.makedirs(directory, mode=0o750, exist_ok=True)
        descriptor, temporary = tempfile.mkstemp(prefix=".models-", dir=directory)
        try:
            with os.fdopen(descriptor, "w", encoding="utf-8") as cache:
                json.dump(models, cache)
                cache.flush()
                os.fsync(cache.fileno())
            os.chmod(temporary, 0o600)
            os.replace(temporary, self.cache_file)
        finally:
            if os.path.exists(temporary):
                os.unlink(temporary)

    @staticmethod
    def _connection(base_url, read_timeout=READ_TIMEOUT):
        parsed = urlsplit(base_url)
        connection = http.client.HTTPConnection(
            parsed.hostname, parsed.port, timeout=CONNECT_TIMEOUT
        )
        try:
            connection.connect()
        except (OSError, http.client.HTTPException) as error:
            connection.close()
            raise UpstreamFailure("connection failed") from error
        connection.sock.settimeout(read_timeout)
        return connection

    def _json_request(self, base_url, path, timeout=CONNECT_TIMEOUT):
        connection = self._connection(base_url, read_timeout=timeout)
        try:
            connection.request("GET", path)
            response = connection.getresponse()
            body = response.read(16 * 1024 * 1024 + 1)
            if response.status < 200 or response.status >= 300 or len(body) > 16 * 1024 * 1024:
                raise UpstreamFailure(f"HTTP {response.status}")
            try:
                value = json.loads(body)
            except (UnicodeDecodeError, json.JSONDecodeError) as error:
                raise UpstreamFailure("invalid JSON response") from error
            if not isinstance(value, dict):
                raise UpstreamFailure("invalid JSON response")
            return value
        except (OSError, http.client.HTTPException) as error:
            raise UpstreamFailure("request failed") from error
        finally:
            connection.close()

    def _refresh_remote_models(self, force=False):
        if not self.remote_url:
            return []
        if not force and time.monotonic() - self.last_remote_refresh < MODEL_CACHE_TTL:
            return self.remote_models
        with self.refresh_lock:
            if not force and time.monotonic() - self.last_remote_refresh < MODEL_CACHE_TTL:
                return self.remote_models
            try:
                response = self._json_request(self.remote_url, "/api/tags", timeout=CONNECT_TIMEOUT)
                models = response.get("models")
                if not isinstance(models, list) or not all(isinstance(item, dict) for item in models):
                    raise UpstreamFailure("invalid model list")
                self._write_cache(models)
                self.remote_models = models
            except (UpstreamFailure, OSError) as error:
                LOG.warning("Workstation model list unavailable; using its cached list (%s).", error)
            self.last_remote_refresh = time.monotonic()
            return self.remote_models

    def tags(self):
        local = self._json_request(self.local_url, "/api/tags")
        local_models = local.get("models")
        if not isinstance(local_models, list) or not all(isinstance(item, dict) for item in local_models):
            raise UpstreamFailure("DEN Ollama returned an invalid model list")
        remote_models = self._refresh_remote_models(force=True)
        merged = {item.get("name", item.get("model")): item for item in local_models}
        merged.update({item.get("name", item.get("model")): item for item in remote_models})
        return {"models": list(merged.values())}

    def _local_names(self):
        response = self._json_request(self.local_url, "/api/tags")
        models = response.get("models")
        if not isinstance(models, list):
            raise UpstreamFailure("DEN Ollama returned an invalid model list")
        return model_names(models)

    def should_use_remote(self, model):
        if not self.remote_url or model == self.fallback_model:
            return False
        remote = model_names(self._refresh_remote_models())
        if model in remote:
            return True
        return model not in self._local_names()


class OllamaRouterHandler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    @property
    def state(self):
        return self.server.router_state

    def log_message(self, message, *args):
        LOG.info("%s - %s", self.address_string(), message % args)

    def _json(self, status, value):
        body = json.dumps(value, separators=(",", ":")).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Connection", "close")
        self.end_headers()
        self.wfile.write(body)
        self.close_connection = True

    def _request_body(self):
        try:
            length = int(self.headers.get("Content-Length", "0"))
        except ValueError:
            self._json(400, {"error": "Invalid request length."})
            return None
        if length < 0 or length > MAX_REQUEST_BYTES:
            self._json(413, {"error": "Request is too large."})
            return None
        if self.headers.get("Transfer-Encoding"):
            self._json(411, {"error": "A content length is required."})
            return None
        body = self.rfile.read(length)
        try:
            value = json.loads(body)
        except (UnicodeDecodeError, json.JSONDecodeError):
            self._json(400, {"error": "Invalid JSON request."})
            return None
        if not isinstance(value, dict):
            self._json(400, {"error": "A JSON object is required."})
            return None
        return value

    def _body_bytes(self, value):
        return json.dumps(value, separators=(",", ":")).encode()

    def _open(self, base_url, method, body=None, timeout=READ_TIMEOUT):
        connection = self.state._connection(base_url, read_timeout=timeout)
        try:
            headers = {"Content-Type": "application/json"} if body is not None else {}
            connection.request(method, self.path, body=body, headers=headers)
            return connection, connection.getresponse()
        except (OSError, http.client.HTTPException):
            connection.close()
            raise

    def _copy_response(self, connection, response):
        self.send_response(response.status)
        content_type = response.getheader("Content-Type")
        if content_type:
            self.send_header("Content-Type", content_type)
        content_length = response.getheader("Content-Length")
        if content_length:
            self.send_header("Content-Length", content_length)
        self.send_header("Connection", "close")
        self.end_headers()
        try:
            while True:
                chunk = response.read(64 * 1024)
                if not chunk:
                    break
                self.wfile.write(chunk)
                self.wfile.flush()
        except (BrokenPipeError, ConnectionResetError):
            LOG.info("Client disconnected while receiving an Ollama response.")
        finally:
            connection.close()
            self.close_connection = True

    def _get_json(self, base_url, path):
        connection = self.state._connection(base_url, read_timeout=CONNECT_TIMEOUT)
        try:
            connection.request("GET", path)
            response = connection.getresponse()
            body = response.read(16 * 1024 * 1024 + 1)
            if response.status < 200 or response.status >= 300:
                raise UpstreamFailure(f"HTTP {response.status}")
            value = json.loads(body)
            if not isinstance(value, dict):
                raise UpstreamFailure("invalid JSON response")
            return value
        except (OSError, http.client.HTTPException, UnicodeDecodeError, json.JSONDecodeError) as error:
            raise UpstreamFailure("request failed") from error
        finally:
            connection.close()

    def do_GET(self):
        path = urlsplit(self.path).path
        if path == "/health":
            self._json(200, {"status": "ok"})
            return
        if path == "/api/tags":
            try:
                self._json(200, self.state.tags())
            except UpstreamFailure as error:
                LOG.error("Could not read DEN Ollama's model list (%s).", error)
                self._json(502, {"error": "DEN's local model service is unavailable."})
            return
        if path == "/api/ps":
            try:
                local = self.state._json_request(self.state.local_url, self.path)
                self.state._refresh_remote_models()
                remote_ps = []
                if self.state.remote_url:
                    try:
                        remote_ps = self._get_json(self.state.remote_url, self.path).get("models", [])
                    except UpstreamFailure:
                        pass
                models = {item.get("name", item.get("model")): item for item in local.get("models", [])}
                models.update({item.get("name", item.get("model")): item for item in remote_ps})
                self._json(200, {"models": list(models.values())})
            except UpstreamFailure:
                self._json(502, {"error": "DEN's local model service is unavailable."})
            return
        base_url = self.state.local_url
        if path == "/api/version":
            self._proxy_get(base_url)
            return
        self._json(404, {"error": "Not found."})

    def _proxy_get(self, base_url):
        try:
            connection, response = self._open(base_url, "GET")
        except (UpstreamFailure, OSError, http.client.HTTPException):
            self._json(502, {"error": "The selected model service is unavailable."})
            return
        self._copy_response(connection, response)

    def do_POST(self):
        request = self._request_body()
        if request is None:
            return
        path = urlsplit(self.path).path
        model = request.get("model")
        if not isinstance(model, str) and path in ("/api/chat", "/api/generate"):
            self._json(400, {"error": "A model is required."})
            return
        try:
            use_remote = self.state.should_use_remote(model) if isinstance(model, str) else False
        except UpstreamFailure as error:
            LOG.error("Could not identify the selected model's provider (%s).", error)
            use_remote = bool(self.state.remote_url and model != self.state.fallback_model)
        if path in ("/api/chat", "/api/generate") and use_remote:
            self._inference_with_fallback(request, model)
            return
        if path == "/api/show" and use_remote:
            self._show_with_fallback(request)
            return
        base_url = self.state.remote_url if use_remote else self.state.local_url
        if not base_url:
            self._json(502, {"error": "The selected model service is unavailable."})
            return
        if path in ("/api/chat", "/api/generate"):
            if not self._inference(request, model, base_url, allow_fallback=False):
                self._json(502, {"error": "The selected model service is unavailable."})
        else:
            self._proxy_post(request, base_url)

    def _proxy_post(self, request, base_url):
        try:
            connection, response = self._open(base_url, "POST", self._body_bytes(request))
        except (UpstreamFailure, OSError, http.client.HTTPException):
            self._json(502, {"error": "The selected model service is unavailable."})
            return
        self._copy_response(connection, response)

    def _show_with_fallback(self, request):
        try:
            connection, response = self._open(
                self.state.remote_url, "POST", self._body_bytes(request)
            )
            body = response.read(16 * 1024 * 1024 + 1)
            connection.close()
            value = json.loads(body)
            if 200 <= response.status < 300 and isinstance(value, dict) and not value.get("error"):
                self._json(response.status, value)
                return
        except socket.timeout:
            self._json(504, {"error": "The model is taking longer than expected."})
            return
        except (UpstreamFailure, OSError, http.client.HTTPException, UnicodeDecodeError, json.JSONDecodeError):
            pass
        fallback = dict(request)
        fallback["model"] = self.state.fallback_model
        LOG.info("Using DEN model metadata for unavailable workstation model %s.", request["model"])
        try:
            connection, response = self._open(
                self.state.local_url, "POST", self._body_bytes(fallback)
            )
        except (UpstreamFailure, OSError, http.client.HTTPException):
            self._json(502, {"error": "The selected model service is unavailable."})
            return
        self._copy_response(connection, response)

    def _inference_with_fallback(self, request, selected_model):
        if self._inference(request, selected_model, self.state.remote_url, allow_fallback=True):
            return
        fallback = dict(request)
        fallback["model"] = self.state.fallback_model
        LOG.warning(
            "Workstation request for %s failed before output; retrying with DEN model %s.",
            selected_model,
            self.state.fallback_model,
        )
        if not self._inference(fallback, selected_model, self.state.local_url, allow_fallback=False):
            self._json(502, {"error": "The selected model and DEN's fallback model are unavailable."})

    def _inference(self, request, response_model, base_url, allow_fallback):
        with self.state.use_model(base_url, request["model"]) as active_model:
            if active_model != request["model"]:
                LOG.info(
                    "Using busy model %s instead of %s on %s.",
                    active_model, request["model"], base_url,
                )
                request = {**request, "model": active_model}
            if base_url == self.state.remote_url and active_model == SHARED_QWEN_MODEL:
                request = dict(request)
                request.setdefault("keep_alive", "10m")
                if request.get("think") is not False:
                    options = request.get("options")
                    if options is not None and not isinstance(options, dict):
                        self._json(400, {"error": "Model options must be a JSON object."})
                        return True
                    options = dict(options or {})
                    for name, value in {
                        "temperature": 1.0,
                        "top_p": 0.95,
                        "top_k": 20,
                        "min_p": 0.0,
                        "presence_penalty": 0.0,
                        "repeat_penalty": 1.0,
                    }.items():
                        options.setdefault(name, value)
                    request["options"] = options
            return self._run_inference(request, response_model, base_url, allow_fallback)

    def _run_inference(self, request, response_model, base_url, allow_fallback):
        body = self._body_bytes(request)
        stream = request.get("stream", True) is not False
        try:
            connection, response = self._open(base_url, "POST", body)
        except socket.timeout:
            self._json(504, {"error": "The model is taking longer than expected."})
            return True
        except (UpstreamFailure, OSError, http.client.HTTPException) as error:
            if allow_fallback:
                return False
            LOG.error("Local model request failed (%s).", type(error).__name__)
            return False
        if response.status < 200 or response.status >= 300:
            connection.close()
            return False if allow_fallback else self._upstream_error(response.status)
        if stream:
            return self._stream_inference(connection, response, response_model, allow_fallback)
        try:
            payload = response.read(16 * 1024 * 1024 + 1)
            value = json.loads(payload)
        except socket.timeout:
            connection.close()
            self._json(504, {"error": "The model is taking longer than expected."})
            return True
        except (OSError, http.client.HTTPException, UnicodeDecodeError, json.JSONDecodeError):
            connection.close()
            if allow_fallback:
                return False
            self._json(502, {"error": "The model returned an invalid response."})
            return True
        connection.close()
        if not isinstance(value, dict) or value.get("error"):
            if allow_fallback:
                return False
            self._json(502, {"error": "The model could not complete the request."})
            return True
        value["model"] = response_model
        self._json(200, value)
        return True

    def _stream_inference(self, connection, response, response_model, allow_fallback):
        buffered = []
        output_started = False
        try:
            while True:
                line = response.readline()
                if not line:
                    break
                try:
                    value = json.loads(line)
                except (UnicodeDecodeError, json.JSONDecodeError):
                    if not output_started:
                        connection.close()
                        if allow_fallback:
                            return False
                        self._json(502, {"error": "The model returned an invalid response."})
                        return True
                    value = None
                if isinstance(value, dict) and value.get("error") and not output_started:
                    connection.close()
                    if allow_fallback:
                        return False
                    self._json(502, {"error": "The model could not complete the request."})
                    return True
                if isinstance(value, dict):
                    value["model"] = response_model
                    line = json.dumps(value, separators=(",", ":")).encode() + b"\n"
                    message = value.get("message", {})
                    output_started = output_started or bool(
                        value.get("response")
                        or value.get("done")
                        or (isinstance(message, dict) and (
                            message.get("content") or message.get("thinking") or message.get("tool_calls")
                        ))
                    )
                if not output_started:
                    buffered.append(line)
                    continue
                if self.wfile.closed:
                    break
                if not getattr(self, "_headers_sent", False):
                    self.send_response(200)
                    self.send_header("Content-Type", response.getheader("Content-Type", "application/x-ndjson"))
                    self.send_header("Cache-Control", "no-cache")
                    self.send_header("Connection", "close")
                    self.end_headers()
                    self._headers_sent = True
                    for prior in buffered:
                        self.wfile.write(prior)
                    buffered.clear()
                self.wfile.write(line)
                self.wfile.flush()
            if not output_started:
                connection.close()
                if allow_fallback:
                    return False
                self._json(502, {"error": "The model returned no response."})
                return True
            connection.close()
            self.close_connection = True
            return True
        except (BrokenPipeError, ConnectionResetError):
            LOG.info("Client disconnected while receiving a model response.")
            connection.close()
            self.close_connection = True
            return True
        except socket.timeout:
            connection.close()
            if not output_started:
                self._json(504, {"error": "The model is taking longer than expected."})
                return True
            self.close_connection = True
            return True
        except (OSError, http.client.HTTPException) as error:
            connection.close()
            if not output_started and allow_fallback:
                return False
            LOG.error("Model stream ended unexpectedly (%s).", type(error).__name__)
            if output_started:
                try:
                    self.wfile.write(b'{"error":"The model response ended unexpectedly."}\n')
                    self.wfile.flush()
                except (BrokenPipeError, ConnectionResetError):
                    pass
                self.close_connection = True
                return True
            self._json(502, {"error": "The model service is unavailable."})
            return True

    def _upstream_error(self, status):
        self._json(502, {"error": f"The model service returned HTTP {status}."})
        return True


class OllamaRouterServer(ThreadingHTTPServer):
    daemon_threads = True
    allow_reuse_address = True

    def __init__(self, address, router_state):
        super().__init__(address, OllamaRouterHandler)
        self.router_state = router_state


def main():
    logging.basicConfig(
        level=logging.INFO,
        format="%(asctime)s %(levelname)s %(name)s: %(message)s",
    )
    state = RouterState(
        os.environ["LOCAL_OLLAMA_URL"],
        os.environ.get("REMOTE_OLLAMA_URL", ""),
        os.environ["FALLBACK_MODEL"],
        os.environ["MODEL_CACHE_FILE"],
    )
    server = OllamaRouterServer(("127.0.0.1", 11436), state)
    LOG.info("Ollama router listening on 127.0.0.1:11436.")
    server.serve_forever()


if __name__ == "__main__":
    main()
