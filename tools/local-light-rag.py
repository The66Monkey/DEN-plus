#!/usr/bin/env python3
"""Optional retrieval front end for the existing local-only worker."""
import argparse
import importlib.util
import json
from pathlib import Path
import subprocess
import sys
import time


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--profile")
    parser.add_argument("--json", action="store_true")
    parser.add_argument("--namespace", help="Explicit DEN+ project namespace")
    parser.add_argument("--no-rag", action="store_true", help="Explicitly run without retrieval")
    parser.add_argument("prompt", nargs="?")
    args = parser.parse_args()
    prompt = args.prompt if args.prompt is not None else sys.stdin.read()
    if not prompt.strip() or len(prompt) > 2000:
        raise ValueError("Task must contain 1-2000 characters")
    directory = Path(__file__).resolve().parent
    config = json.loads((Path.home() / ".config/local-light/profiles.json").read_text())
    settings = config.get("rag", {})
    namespace = args.namespace
    if namespace is None:
        result = subprocess.run(["git", "rev-parse", "--show-toplevel"],
                                capture_output=True, text=True, check=False)
        if result.returncode == 0:
            namespace = settings.get("repositories", {}).get(result.stdout.strip())
    if settings.get("enabled") and not args.no_rag and args.profile != "security":
        if namespace is None:
            raise ValueError("No retrieval namespace for this directory; use --namespace or explicit --no-rag")
        spec = importlib.util.spec_from_file_location("rag_client", directory / "rag-client.py")
        client = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(client)
        started = time.monotonic()
        result = client.request(settings["host"], "/query", {"namespace": namespace, "query": prompt})
        evidence = result["evidence"]
        if not evidence:
            raise ValueError("Retrieval returned no evidence; index the project or explicitly use --no-rag")
        prompt = client.evidence_prompt(prompt, evidence)
        print(f"DEN+ retrieval: {len(evidence)} excerpts, {time.monotonic()-started:.2f}s", file=sys.stderr)
    command = [sys.executable, str(directory / "worker.py")]
    if args.profile:
        command.extend(["--profile", args.profile])
    if args.json:
        command.append("--json")
    result = subprocess.run(command, input=prompt, text=True, check=False)
    return result.returncode


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (OSError, ValueError, KeyError, subprocess.SubprocessError) as error:
        print(f"Local retrieval failed: {error}. No cloud fallback attempted.", file=sys.stderr)
        sys.exit(1)
