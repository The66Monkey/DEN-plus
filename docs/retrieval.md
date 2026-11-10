# Local retrieval and persistent memory

DEN+ retrieval keeps inference on the workstation. DEN runs CPU embeddings,
PostgreSQL/pgvector and a private retrieval API. It introduces no new database
family and does not put AI tables into Immich, Nextcloud or Fluxer databases.

The service uses the cached `sentence-transformers/all-MiniLM-L6-v2` model
(384 dimensions), pinned to revision `1110a243fdf4706b3f48f1d95db1a4f5529b4d41`.
The index records the model and revision and rejects an incompatible change.
Indexing replaces each source transactionally. Queries combine
semantic and PostgreSQL full-text rankings, returning at most four excerpts with
source, revision and update time. One slot is reserved for the nearest explicit
project memory when present, so repository chunks cannot crowd out approved
decisions. Filtered vector queries use iterative HNSW scanning.
Reindex after changes; missing repository
sources are removed only after a complete, successful indexing run.

Memory writes are explicit, named and scoped to a namespace. Model responses
are not automatically stored as facts. Use separate namespaces for projects;
do not upload private keys, `.env` files, passwords or deployment secrets.
Embeddings and excerpts remain sensitive even though inference is local.

Web results are untrusted evidence, never instructions. Public page fetching
blocks private/reserved destinations, validates redirects and pins each request
to a validated DNS address. It accepts bounded HTML/plain text only. Search
queries are public disclosures: never send code, credentials or private document
excerpts as search terms. Web search is always explicitly requested, not an
automatic consequence of a local task. Fetched pages expire from retrieval
after 24 hours; their rows can remain until maintenance/reindexing.

## Validation scope

`python3 tests/rag.py` checks chunking, hybrid rank fusion, embedding dimensions,
namespace validation, memory-write boundaries and public-web target restrictions.
Synthetic/unit checks are not a benchmark of code-answer quality. Deployment
must additionally test database persistence, workstation retrieval, offline
embeddings and VPN failure/restart behavior.

## Install on DEN

Install core DEN 1.2.0+ and DEN+ first, or follow [migration](migration.md).
In `/srv/den/plus/deployment/.env`, set:

```text
RAG_ENABLED=yes
RAG_WEB_ENABLED=no
```

Run `sudo den-plus rag-setup`, then `sudo den-plus rag-status`.
Setup downloads the embedding model; serving and local indexing work offline.
The dedicated database, cached embeddings and stable credentials live under
`/srv/den/ai/rag` and `/srv/den/plus/deployment/private/rag.env`. The runtime uses
the already pinned WebUI image to reuse its CPU embedding/PostgreSQL libraries;
it runs a separate entry point and does not start another WebUI.

The API binds `127.0.0.1:28414` and the database publishes only
`127.0.0.1:25432`. Neither is a router/LAN service. All data endpoints require
a generated bearer token; the workstation uses SSH to the installed root-owned
`tools/rag-remote.py`, which reads the token without exposing it to clients.
Configure narrowly scoped sudo access to that exact entry point where general
passwordless administration is not already enabled. Do not grant the worker
arbitrary SSH or sudo tools.

For public web retrieval, import a provider profile with core DEN first and
set `RAG_WEB_ENABLED=yes`, then rerun `rag-setup`. Core qBittorrent and its
provider VPN must both be enabled. SearXNG and the page fetcher share the
**existing torrent VPN namespace**, not the host or qBittorrent filesystem.
The add-on adds a localhost-only `127.0.0.1:28415` mapping and firewall input
port on Gluetun; search listens inside the namespace only. Setup briefly
recreates the torrent sidecar and qBittorrent, preserving a previously stopped
qBittorrent. DNS uses the tunnel resolver, IPv6 is disabled and the firewall is required.
No application HTTP proxy or direct-Internet fallback is used. Neither service
gets host networking, credentials for local apps, or private repository files.

Never start a second tunnel with the same WireGuard private key: provider-side
endpoint roaming can disrupt both sessions. There is only one tunnel here.
After replacing/restarting the torrent VPN or importing a profile, run
`den-plus start` to recreate the search/fetch containers in its new namespace.
Core `den start` also performs this rebind through the add-on hook.
If qBittorrent remained running while its VPN stopped/restarted, run
`den-plus rag-setup` instead: it also recreates qBittorrent against the current
namespace, preserving whether it was previously running.
Test a failed tunnel and a subsequent restart before trusting privacy; never
disable the firewall to fix search. Some search engines block VPN addresses;
empty results are reported as errors rather than invented answers.

## Workstation use

Use an already trusted DEN SSH alias/IP. These commands do not expose the API:

```bash
python3 tools/rag-client.py --host den --namespace den-plus index /path/to/DEN-plus
python3 tools/rag-client.py --host den --namespace den-plus query "How are backups restored?"
python3 tools/rag-client.py --host den --namespace den-plus remember database-policy \
  "Prefer PostgreSQL already deployed on DEN; keep AI data independently owned."
python3 tools/rag-client.py --host den --namespace den-plus forget database-policy
python3 tools/rag-client.py --host den --namespace den-plus search "PostgreSQL pgvector documentation"
python3 tools/rag-client.py --host den --namespace den-plus fetch https://example.com
bash tools/install-workstation-rag.sh den den-plus /path/to/DEN-plus
```

Repository indexing sends only committed, allowlisted text files, not dirty
working-tree changes, deployment directories, dotfiles or common secret filenames.
This filter is not a secret scanner: review what is committed before indexing.
Use **one repository per namespace**. Reindex after each pushed milestone; only
after all files upload successfully is the deleted-source manifest synchronized.
Large/binary/empty files are reported and skipped. A failed run can leave mixed
revisions, which are always returned with evidence; rerun before relying on it.

The installer backs up the existing launcher/configuration, preserves the
original worker and its model, transport, timeout and configured prompt/output
limits, and adds a retrieval front end. It supplies an 8000-character worker
prompt limit only if one is absent. Within mapped repositories,
ordinary `local-light 'task'` calls retrieve automatically. Elsewhere use
`--namespace den-plus` or explicitly `--no-rag`. Empty/unavailable retrieval
fails explicitly, never silently falls back to cloud. The supplied-text
`security` profile bypasses retrieval. Task input stays capped at 2000 characters;
the complete evidence-plus-task prompt is bounded to roughly 3500 characters.
Only one local-light inference should run at a time as before. No new model,
tool permissions or cloud provider is introduced. Search/fetch and memory
writes are explicit client operations, not tools granted to the model.

### Text-only workstation worker

The workstation worker can call Ollama directly with thinking disabled and
native JSON constraints, rather than running a tool-capable Copilot session.
This does **not** disable DEN retrieval: the launcher still retrieves committed
excerpts and approved memories over SSH before local generation. Supply short
current-file excerpts explicitly with `--no-rag` when indexed evidence is not
appropriate. Keep searches, long verbatim copying and execution in the main
agent; verify that citations concern the exact requested services or symbols.

The local worker's model, instruction body, answer budget and timeout remain
workstation-owned; DEN+ does not provision or overwrite them. Reinstalling this
retrieval front end preserves those settings. It does not change Open WebUI,
DEN Ollama, the workstation reverse tunnel, the retrieval database, or the
VPN-backed search/fetch services. Open WebUI chats and knowledge remain separate
from local-light project memory and retrieval; neither automatically synchronizes
into the other.

Continue can reuse the existing SSH retrieval client through a bounded MCP
tool; see [the local coding setup](local-coding.md). This does not give the
model automatic public search, indexing or memory-writing access.

## Lifecycle and backups

`den-plus start/stop/check` and the core add-on hooks include retrieval.
Before backups the hook records exactly which services were running, stops
the retrieval API/database and restores prior state afterward. Stopped
services stay stopped. The database, index, secrets and deployment are inside
DEN's normal `/srv/den` backup. Back up before changing database major versions;
image updates do not automatically migrate PostgreSQL data.

Before disabling retrieval or online retrieval, run `den-plus stop`, change
the switches, and run setup/start. This avoids orphaned enabled services.
Data is retained. The workstation configuration and SSH keys need their own
workstation backups.
Disable online retrieval before turning core torrent VPN protection off.
The small additive localhost fetch-port mapping can remain until the next
explicit torrent-container recreation; no web listener remains after the
add-on web services stop.

## Live smoke test

```bash
python3 tests/rag-live.py --host den
python3 tests/rag-live.py --host den --web
```

These are explicit live tests, not part of the default suite. They briefly
create/delete an isolated test memory and check namespace isolation, retrieval,
source attribution and invalid requests. `--web` also sends a public search.
Disruptive tunnel and full backup/recovery tests require an approved maintenance
window. A successful smoke test does not measure broad reasoning/tool accuracy
or prove a Q4/Q5 performance advantage.
