# Local coding agent with DEN assistance

This setup reuses native VSCodium/Continue, workstation Ollama, DEN's existing
native Ollama, SSH, and PostgreSQL/pgvector retrieval. It does not create another
model server, database, VPN, listener, or Open WebUI instance. It aims for useful
medium-quality multi-step coding, not GitHub Copilot feature/quality parity.

## Roles and boundaries

| Component | Responsibility |
| --- | --- |
| Workstation Qwen3.8 27B Q4 | Main agent: inspect, implement, run tests, correct failures |
| Workstation Q4 fresh-context review | Bounded advisory review of supplied current code/requirements |
| DEN Qwen2.5-Coder 7B | Installed experimental candidate; not enabled as a reviewer |
| Existing DEN RAG | Committed code/docs and approved memory with source/revision |
| Continue local tools | File operations and approved terminal execution |
| Main-agent tests | Acceptance authority; model reviews cannot approve correctness |

Qwen2.5-Coder 3B and 7B were tried on DEN; both missed a clear threshold bug and
misstated the implementation. Neither passed reviewer acceptance. They remain
downloaded but `den_review` is excluded by default. DEN's GTX 970 has 4 GB VRAM;
the 7B model can offload to CPU. Do not enlarge context or run multiple reviewers
concurrently to hide model-quality failures.

Keep Q4 as the main model and use `local_review` for a separate Q4 context.
If any review errors or contradicts code/tests, report that and inspect the
code/tests; do not silently claim approval. No cloud fallback. Review never
executes supplied code. Fresh-context Q4 review is not an independent model.

Open WebUI remains unchanged and can manually select registered models. Its
chats/knowledge and local-light memory are separate. Continue's MCP tools call
the existing DEN services over SSH rather than proxying through WebUI.

## Repeatable setup

Prerequisites:

- Native VSCodium with Continue (tested with Continue 2.0.0), local Ollama
  0.40.13, installed Q4 weights, Python 3 and PyYAML for the installer.
- Existing Continue config containing `continue-qwen3.8-27b-q4:latest`.
- A trusted SSH alias/IP with a verified host key and BatchMode access to DEN.
- Existing DEN native Ollama at `127.0.0.1:11435` and deployed RAG remote client.
- For RAG only, existing narrowly scoped sudo authorization for `rag-remote.py`.
  Reviewer calls use the loopback Ollama API as the SSH user, not sudo.

Run from this checkout on the workstation:

```bash
# Use the existing Q4 weights with the architecture's native tool parser.
ollama create continue-qwen3.8-27b-q4:latest -f tools/Continue-Q4.Modelfile

# Optional experimental candidate download. No services restarted.
python3 tools/continue-den.py --host den --review-model qwen2.5-coder:7b --pull-review-model

# Back up config, install bridge and merge local provider/tools/checkpoint rule.
python3 tools/install-continue.py --host den --review-model qwen2.5-coder:7b
```

Substitute your trusted DEN host for `den`. Do not change `AI_MODEL` merely to
add the reviewer: the default WebUI chat model and health checks stay intact.
Initial model downloads and package/extension updates need Internet. Inference,
review and indexed retrieval subsequently need only workstation/DEN LAN access.
Public search/fetch still require Internet and explicit use of the existing
DEN client; these are not exposed as automatic MCP tools.

The installer preserves unrelated models, settings and MCP servers, replaces
only the named DEN bridge/checkpoint rule, and saves a timestamped config backup.
It installs the bridge and existing RAG client under `~/.local/lib/continue-den`.
Re-run it after relevant tool changes. Native VSCodium receives signed RPM
updates through the existing enabled repository (`sudo dnf upgrade codium`).
Do not patch the extension's bundled JavaScript; updates must not erase the fix.

Reload the editor, select the local Q4 agent, and check the rules/tool toolbar:

- `local_review` and `den_retrieve` should be available from **DEN local tools**.
- `local_review` accepts at most 10,000 code/diff characters and 1,000 requirement
  characters; review a coherent small stage, not the whole repository.
- `den_retrieve` requires an indexed namespace and returns bounded evidence.
  A new Snake workspace is not automatically indexed. Read its current files
  directly; index committed allowlisted text explicitly if retrieval is useful.
- `den_review` is deliberately excluded after failed acceptance. The bridge's
  `--enable-den-review` flag is an experimental manual opt-in, not set by the
  installer. Require representative review accuracy before enabling it.
- Use **Ask First** for terminal/writes by default. **Automatic** grants normal
  user command execution, not a sandbox. Never provide sudo credentials.

## Tool handoff and model configuration

The main model uses `provider: openai` with
`apiBase: http://127.0.0.1:11434/v1`. This is **local Ollama's OpenAI-compatible
protocol**, not an OpenAI cloud connection or account.

Continue 2.0.0's Ollama path omits tool schemas when the final message is a tool
result; its OpenAI path supplies tools independently of that message role.
Switching transports avoids that omission without modifying Continue itself.
The native `qwen3.5` renderer/parser handles the Q4 weights' `qwen35` architecture.
The base import and local-light profile are not changed.

The alias has 16K context; Continue reserves up to 4K for each output and uses
`reasoning_effort: none`. A single long conversation still has finite capacity.
The OpenAI transport uses Ollama's server-side residency policy; Continue's
Ollama-specific `keepAlive` field does not configure that endpoint.

The installed extension maps MCP `connectionTimeout` directly to its request
timeout in **milliseconds**. The bridge uses 1,830,000 ms for slow CPU-offloaded
reviews; remote inference is bounded to 1,800 seconds. Failures, truncation,
empty results and unavailable evidence are explicit errors, never approval.

## Finite context and resumable tasks

There is no infinite-token configuration. Increasing model context alone adds
memory cost and does not establish reliable long-task reasoning.

Work in stages:

1. Record the objective and measurable acceptance criteria.
2. Inspect only relevant files; implement one coherent stage.
3. Run focused tests and request bounded fresh-context review where useful.
4. Verify every review finding against current code and tests.
5. Save `.continue/task-state.md` under 600 words: objective, criteria, changed
   files, tests actually run, unresolved failures, next step.
6. Before roughly half the context window is consumed, use Continue's
   **Compact conversation** control below the response. Re-check the checkpoint
   and current files after summarizing.
7. If compaction is unavailable or unreliable, start a fresh task reading that
   checkpoint and current code. Do not import the entire previous conversation.

The installed rule requests checkpointing; it is guidance, not an enforced
token monitor or automatic session rollover. Continue's compact control exists
in the tested extension, but fully unattended overnight completion is **not**
validated. Stop loops or unsupported-tool errors rather than spending unlimited
time. Saved source, tests and explicit checkpoints—not memory summaries alone—
are the durable task state.

## Verification

```bash
python3 -B tests/continue.py
python3 -B tests/rag.py
python3 -B tests/continue-live.py
```

The live Q4 test uses a temporary workspace and fixed local tool handlers:
streamed read, file creation, real boundary tests, final answer, and a fresh
context checkpoint. It is not an end-to-end VSCodium UI test or proof that Snake
will complete unattended. The temporary files are removed.

To smoke-test bridge wiring without model generation:

```bash
printf '%s\n' \
  '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2024-11-05","capabilities":{}}}' \
  '{"jsonrpc":"2.0","method":"notifications/initialized"}' \
  '{"jsonrpc":"2.0","id":2,"method":"tools/list"}' \
  | python3 tools/continue-den.py --host den
```

For real acceptance, resume the Snake workspace in a fresh Agent task. Require
saved implementation, nonempty passing tests, verified review findings and
manual GUI checks. An empty test suite or an affirmative model review cannot
satisfy acceptance.
