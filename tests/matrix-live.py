#!/usr/bin/env python3
import json
import os
import time
import urllib.request

base = "http://localhost:8008/_matrix/client/v3"


def request(method, path, body=None, token=None):
    headers = {"Content-Type": "application/json"}
    if token:
        headers["Authorization"] = f"Bearer {token}"
    data = None if body is None else json.dumps(body).encode()
    req = urllib.request.Request(base + path, data=data, headers=headers, method=method)
    with urllib.request.urlopen(req, timeout=30) as response:
        return json.load(response)


login = request("POST", "/login", {
    "type": "m.login.password",
    "identifier": {"type": "m.id.user", "user": "admin"},
    "password": os.environ["MATRIX_TEST_PASSWORD"],
})
token = login["access_token"]
room = request("POST", "/createRoom", {
    "preset": "trusted_private_chat",
    "invite": ["@emailbot:matrix.example.test"],
    "is_direct": True,
}, token)["room_id"]
for _ in range(30):
    members = request("GET", f"/rooms/{room}/joined_members", token=token)["joined"]
    if "@emailbot:matrix.example.test" in members:
        break
    time.sleep(1)
else:
    raise SystemExit("Matrimail did not join the test room.")
request("PUT", f"/rooms/{room}/send/m.room.message/test-ping", {
    "msgtype": "m.text", "body": "!matrimail ping",
}, token)
deadline = time.monotonic() + 30
since = ""
while time.monotonic() < deadline:
    suffix = f"&since={since}" if since else ""
    response = request("GET", f"/sync?timeout=3000{suffix}", token=token)
    since = response["next_batch"]
    events = response.get("rooms", {}).get("join", {}).get(room, {}).get("timeline", {}).get("events", [])
    if any("Pong!" in event.get("content", {}).get("body", "") for event in events):
        print("Synapse and Matrimail chat command passed.")
        break
else:
    raise SystemExit("Matrimail did not respond to the test command.")

if os.environ.get("MATRIX_TEST_QUICK_LOGIN") == "yes":
    def send(txn, body):
        return request("PUT", f"/rooms/{room}/send/m.room.message/{txn}", {
            "msgtype": "m.text", "body": body,
        }, token)["event_id"]

    def wait_for(text):
        global since
        deadline = time.monotonic() + 40
        while time.monotonic() < deadline:
            response = request("GET", f"/sync?timeout=3000&since={since}", token=token)
            since = response["next_batch"]
            events = response.get("rooms", {}).get("join", {}).get(room, {}).get("timeline", {}).get("events", [])
            if any(text in event.get("content", {}).get("body", "") for event in events):
                return
        raise SystemExit(f"Matrimail did not send {text!r}.")

    def assert_redacted(event_id):
        event = request("GET", f"/rooms/{room}/event/{event_id}", token=token)
        if "body" in event.get("content", {}) or "redacted_because" not in event.get("unsigned", {}):
            raise SystemExit("Matrimail did not redact the credential message.")

    invalid = send("invalid-login", "!matrimail login password:test-password")
    wait_for("email is required")
    assert_redacted(invalid)
    credential = send("quick-login", "!matrimail login email:pilot@example.test password:test-password")
    wait_for("Choose which folders")
    send("folder", "default")
    wait_for("Please confirm your selection")
    send("confirm", "yes")
    wait_for("Login complete")
    assert_redacted(credential)
    print("Quick login, folder selection, confirmation and redaction passed.")
