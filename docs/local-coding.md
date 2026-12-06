# Local coding agent with DEN assistance

This setup reuses native VSCodium/Continue, workstation Ollama, DEN's existing
native Ollama, SSH, and PostgreSQL/pgvector retrieval. It does not create another
model server, database, VPN, listener, or Open WebUI instance.

## Roles and boundaries

| Component | Responsibility |
| --- | --- |
| Workstation Qwen3.8 27B Q4 | Main agent: inspect, implement, run tests, correct failures |
| Workstation Q4 fresh-context review | Bounded advisory review of supplied code/requirements |
| DEN reviewer | Experimental; not enabled by default |
| Existing DEN RAG | Committed code/docs and approved memory with source/revision |
| Continue local tools | File operations and approved terminal execution |
| Main-agent tests | Acceptance authority; model reviews cannot approve correctness |

`local_review` uses a separate context with the workstation model; it does not
execute supplied code or provide an independent model review. `den_review` is
an experimental opt-in. Neither review replaces tests or code inspection.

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

Substitute your DEN host for `den`. The reviewer does not require changing
`AI_MODEL`. Model downloads require Internet; inference and indexed retrieval
use the workstation/DEN connection. Public search/fetch require Internet and
explicit use of the DEN client; they are not automatic MCP tools.

The installer preserves unrelated models, settings and MCP servers, replaces
only the named DEN bridge/checkpoint rule, and saves a timestamped config backup.
It installs the bridge and existing RAG client under `~/.local/lib/continue-den`.
Re-run it after relevant tool changes.

Reload the editor, select the local Q4 agent, and check the rules/tool toolbar:

- `local_review` and `den_retrieve` should be available from **DEN local tools**.
- `local_review` accepts at most 10,000 code/diff characters and 1,000 requirement
  characters; review a coherent small stage, not the whole repository.
- `den_retrieve` requires an indexed namespace and returns bounded evidence.
- The bridge's `--enable-den-review` flag is an experimental manual opt-in;
  the installer does not enable it.
- **Automatic** terminal/write approval grants normal user command execution;
  it is not a sandbox.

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

The installed rule requests a checkpoint in `.continue/task-state.md`. It does
not monitor token use or automatically roll over sessions. Continue's compact
control can summarize the conversation; verify the checkpoint and current files
when resuming a task.

## Verification

```bash
python3 -B tests/continue.py
python3 -B tests/rag.py
python3 -B tests/continue-live.py
```

The live Q4 test uses a temporary workspace and fixed local tool handlers:
streamed read, file creation, real boundary tests, final answer, and a fresh
context checkpoint. It is not an end-to-end VSCodium UI test.

To smoke-test bridge wiring without model generation:

```bash
printf '%s\n' \
  '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2024-11-05","capabilities":{}}}' \
  '{"jsonrpc":"2.0","method":"notifications/initialized"}' \
  '{"jsonrpc":"2.0","id":2,"method":"tools/list"}' \
  | python3 tools/continue-den.py --host den
```
