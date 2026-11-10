#!/usr/bin/env python3
"""Explicit local Q4 read/write/test trace; not an end-to-end editor test."""
import argparse
import ast
import json
from pathlib import Path
import subprocess
import tempfile
import urllib.request

TOOLS = [
    {"type": "function", "function": {
        "name": "read_file", "description": "Read a workspace file.",
        "parameters": {"type": "object", "properties": {"filepath": {"type": "string"}},
                       "required": ["filepath"]},
    }},
    {"type": "function", "function": {
        "name": "create_new_file", "description": "Create band.py with the complete pure function.",
        "parameters": {"type": "object", "properties": {
            "filepath": {"type": "string"}, "contents": {"type": "string"}},
            "required": ["filepath", "contents"]},
    }},
    {"type": "function", "function": {
        "name": "run_terminal_command", "description": "Run python3 -m unittest -v and wait for results.",
        "parameters": {"type": "object", "properties": {"command": {"type": "string"}},
                       "required": ["command"]},
    }},
]
TESTS = """import unittest
from band import band
class BandTests(unittest.TestCase):
    def test_boundaries(self):
        for value, expected in [(0,"short"),(59,"short"),(60,"medium"),
                                (599,"medium"),(600,"long"),(1800,"long")]:
            self.assertEqual(band(value), expected)
        with self.assertRaises(ValueError): band(-1)
"""


def validate_draft(source):
    tree = ast.parse(source)
    if len(tree.body) != 1 or not isinstance(tree.body[0], ast.FunctionDef):
        raise ValueError("Acceptance fixture permits only one pure function")
    function = tree.body[0]
    if function.name != "band" or function.decorator_list or function.args.defaults:
        raise ValueError("Unexpected function definition")
    allowed = (ast.Module, ast.FunctionDef, ast.arguments, ast.arg, ast.If, ast.Compare,
               ast.Name, ast.Load, ast.Constant, ast.Return, ast.Raise, ast.Call,
               ast.Lt, ast.LtE, ast.Gt, ast.GtE, ast.Eq, ast.NotEq, ast.Expr,
               ast.UnaryOp, ast.USub, ast.And, ast.Or, ast.BoolOp)
    for node in ast.walk(tree):
        if not isinstance(node, allowed):
            raise ValueError(f"Unsupported draft node: {type(node).__name__}")
        if isinstance(node, ast.Call) and (
                not isinstance(node.func, ast.Name) or node.func.id != "ValueError"):
            raise ValueError("Only ValueError construction is permitted in fixture")
    return tree


def chat(messages, model):
    payload = {
        "model": model, "messages": messages, "tools": TOOLS,
        "stream": True, "max_tokens": 2048, "temperature": 0.2,
        "reasoning_effort": "none",
    }
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
    request = urllib.request.Request(
        "http://127.0.0.1:11434/v1/chat/completions",
        data=json.dumps(payload).encode(), headers={"Content-Type": "application/json"},
    )
    content = ""
    calls = {}
    finish = None
    with opener.open(request, timeout=1800) as response:
        for line in response:
            if not line.startswith(b"data: "):
                continue
            text = line[6:].strip()
            if text == b"[DONE]":
                break
            event = json.loads(text)
            if "error" in event:
                raise ValueError(event["error"])
            for choice in event.get("choices", []):
                delta = choice.get("delta", {})
                content += delta.get("content") or ""
                for call in delta.get("tool_calls", []):
                    item = calls.setdefault(call["index"], {
                        "id": "", "type": "function", "function": {"name": "", "arguments": ""},
                    })
                    item["id"] += call.get("id") or ""
                    function = call.get("function", {})
                    item["function"]["name"] += function.get("name") or ""
                    item["function"]["arguments"] += function.get("arguments") or ""
                finish = choice.get("finish_reason") or finish
    if finish not in ("stop", "tool_calls"):
        raise ValueError(f"Incomplete local generation: {finish}")
    message = {"role": "assistant", "content": content}
    if calls:
        message["tool_calls"] = [calls[key] for key in sorted(calls)]
    return message


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--model", default="continue-qwen3.8-27b-q4:latest")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory() as directory:
        root = Path(directory)
        (root / "TASK.txt").write_text(
            "Create band.py with def band(seconds). Negative inputs raise ValueError. "
            "Return 'short' for 0 <= seconds < 60, 'medium' for 60 <= seconds < 600, "
            "and 'long' otherwise. Run python3 -m unittest -v and fix failures."
        )
        (root / "test_band.py").write_text(TESTS)
        messages = [
            {"role": "system", "content": "Complete the task using the advertised tools. "
             "Read TASK.txt first. Use exactly supported tool names. Perform one operation "
             "per turn. Run tests after creating the file; do not claim success without "
             "passing test output. Use no imports in the pure function."},
            {"role": "user", "content": "Read TASK.txt and implement it."},
        ]
        operations = []
        passed = False
        for _ in range(12):
            message = chat(messages, args.model)
            messages.append(message)
            calls = message.get("tool_calls", [])
            if not calls:
                if passed and all(name in operations for name in
                                  ("read_file", "create_new_file", "run_terminal_command")):
                    print("PASS: streamed read/create/test/final trace with tools on every turn.")
                    print(message["content"])
                    # Resume with a bounded checkpoint, not the complete history.
                    resumed = chat([
                        messages[0],
                        {"role": "user", "content": "Checkpoint: band.py implemented and all "
                         "boundary tests passed. Work is complete. State which boundaries "
                         "remain important to preserve: 60 is medium; 600 is long. "
                         "Do not call tools or implement anything further."},
                    ], args.model)
                    if resumed.get("tool_calls") or "60" not in resumed["content"] or "600" not in resumed["content"]:
                        raise ValueError("Fresh-context checkpoint did not preserve boundaries")
                    print("PASS: fresh-context checkpoint retains acceptance boundaries.")
                    return
                raise ValueError("Agent stopped before saved implementation and passing tests")
            for call in calls:
                name = call["function"]["name"]
                arguments = json.loads(call["function"]["arguments"])
                operations.append(name)
                if name == "read_file" and arguments.get("filepath") in ("TASK.txt", "band.py", "test_band.py"):
                    output = (root / arguments["filepath"]).read_text()
                elif name == "create_new_file" and arguments.get("filepath") == "band.py":
                    source = arguments["contents"]
                    validate_draft(source)
                    (root / "band.py").write_text(source)
                    passed = False
                    output = "band.py saved. Run tests next."
                elif name == "run_terminal_command" and arguments.get("command") == "python3 -m unittest -v":
                    result = subprocess.run(["python3", "-B", "-m", "unittest", "-v"],
                                            cwd=root, capture_output=True, text=True, timeout=20)
                    passed = result.returncode == 0
                    output = f"exit={result.returncode}\n{result.stdout}\n{result.stderr}"
                else:
                    raise ValueError(f"Unsupported tool or fixture arguments: {name}: {arguments}")
                print(f"{name}: {output[:180]}", flush=True)
                messages.append({"role": "tool", "tool_call_id": call["id"], "content": output})
        raise ValueError("Agent exceeded the bounded 12-turn acceptance budget")


if __name__ == "__main__":
    main()
