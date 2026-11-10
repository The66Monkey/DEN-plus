#!/usr/bin/env python3
"""Install local Continue/DEN tools, preserving unrelated settings."""
import argparse
from datetime import datetime, timezone
from pathlib import Path
import re
import shutil
import sys


RULE = """Use supplied tool names and schemas, never invented aliases.
Work in small coherent steps; run tests after each implementation stage.
Use local_review for a bounded fresh-context second opinion on current code and
requirements; verify findings before editing. It cannot approve correctness.
DEN's 3B and 7B reviewers failed acceptance and den_review is not enabled.
If review fails or its answer contradicts the actual code/tests, report
that explicitly and use the workstation main model for a separate review.
Do not repeatedly retry or silently treat a failed reviewer as approval.
Use den_retrieve only for an explicitly indexed project namespace. Retrieved
commits are not dirty files or live state. No automatic web search or memory writes.
Keep each tool output short: targeted file reads and focused test selectors.
After each completed stage, update .continue/task-state.md with the objective,
acceptance criteria, changed files, tests actually run, unresolved failures,
and next step. Keep this under 600 words; do not copy conversation history.
Before context exceeds roughly half the configured window, save that checkpoint
and compact the conversation. If compaction is unavailable or loses required
facts, stop with a handoff and resume in a fresh task reading the checkpoint and
current files. Never silently drop requirements or claim unlimited context.
Continue uses create_new_file(filepath, contents), edit_existing_file(filepath,
changes), read_file(filepath), and run_terminal_command(command).
Use one write/terminal operation at a time; inspect results and fix failures.
No cloud inference or fallback. Network/package installs require explicit
approval and project virtual environments. Never use sudo or alter system Python.
"""


def install(host, model, home):
    import yaml

    if not re.fullmatch(r"[a-zA-Z0-9_.@-]+", host) or host.startswith("-"):
        raise ValueError("Invalid SSH host")
    if not re.fullmatch(r"[a-zA-Z0-9][a-zA-Z0-9_.:/-]{0,127}", model):
        raise ValueError("Invalid review model")
    config = home / ".continue/config.yaml"
    data = yaml.safe_load(config.read_text())
    if not isinstance(data, dict) or not isinstance(data.get("models"), list):
        raise ValueError("Existing Continue config must contain models")
    agents = [item for item in data["models"]
              if item.get("model") == "continue-qwen3.8-27b-q4:latest"]
    if len(agents) != 1:
        raise ValueError("Expected one configured continue-qwen3.8-27b-q4:latest agent")
    destination = home / ".local/lib/continue-den"
    agent = agents[0]
    agent["provider"] = "openai"
    agent["apiBase"] = "http://127.0.0.1:11434/v1"
    options = agent.setdefault("requestOptions", {})
    options.setdefault("extraBodyProperties", {}).update({"reasoning_effort": "none"})
    agent.setdefault("defaultCompletionOptions", {}).setdefault("contextLength", 16384)
    data["mcpServers"] = [item for item in data.get("mcpServers", [])
                          if item.get("name") != "DEN local tools"] + [{
        "name": "DEN local tools", "command": sys.executable,
        "args": [str(destination / "continue-den.py"), "--host", host, "--review-model", model],
        "connectionTimeout": 1830000,
    }]
    data["rules"] = [item for item in data.get("rules", [])
                     if not isinstance(item, dict) or item.get("name")
                     not in {"Continue tool contracts", "Local task checkpoints"}] + [{
        "name": "Local task checkpoints", "alwaysApply": True, "rule": RULE,
    }]
    stamp = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%S%fZ")
    shutil.copy2(config, config.with_name(f"config.before-den-tools-{stamp}.yaml"))
    destination.mkdir(parents=True, exist_ok=True)
    for name in ("continue-den.py", "rag-client.py"):
        shutil.copy2(Path(__file__).with_name(name), destination / name)
    candidate = config.with_name(f"config.candidate-{stamp}.yaml")
    try:
        candidate.write_text(yaml.safe_dump(data, sort_keys=False))
        candidate.chmod(0o600)
        candidate.replace(config)
    finally:
        candidate.unlink(missing_ok=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--host", required=True)
    parser.add_argument("--review-model", default="qwen2.5-coder:7b")
    args = parser.parse_args()
    install(args.host, args.review_model, Path.home())
    print("Continue/DEN tools installed. Reload the editor and check tool policies.")


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, ImportError) as error:
        print(f"Continue installation failed: {error}", file=sys.stderr)
        sys.exit(1)
