# Validation

```bash
# Install ShellCheck, jq, OpenSSL, Python 3 and Docker Compose first.
# Clone core DEN alongside this repository, or set DEN_CORE_CHECKOUT.
bash tests/run.sh
```

Tests cover separate config validation/defaults, persistent secrets, pinned
runtime download failure propagation, route/DNS/Compose exports including the
optional LAMP and Stalwart services, core delegation,
serial queue behavior, upload settling/hash checks, exact phoneme/GPU-memory
bounds, failed-input persistence/retry, private Nextcloud mount response shapes
and prior-state backup restoration. The default suite never deploys to a live host.
Retrieval checks also cover namespace/field validation, chunking, hybrid rank
fusion, embedding dimensions, context budgets, committed-file filtering,
secret separation, memory-write boundaries and VPN namespace lifecycle.
Explicit live retrieval tests are documented in [retrieval](retrieval.md).
The workstation importer also has mocked registration/skip/failure checks.
Narration checks cover sentence/dialogue boundaries, abbreviations and decimals,
punctuation-preferred phoneme splits, exact silence-frame counts, source order,
and narration-version cache invalidation.
Regression coverage includes short opening commas that must not be skipped
and the reported "compared to the upgrade" phrase staying in one inference
chunk. The punctuation-first revision was also exercised on the live GTX 970
using an isolated manuscript excerpt: CUDA kernels executed, the largest chunk
was 95 characters (96-character limit), and the MP3 decoded successfully.
This sample check did not replace the installed worker or validate listening
quality.

The workflow in `.github/workflows/test.yml` is ready for GitHub Actions if
mirrored there. The local Forgejo host needs its own explicitly configured
runner; publication does not enable or install one.

The GPU/narration worker was previously verified on Fedora / GTX 970 4 GB /
driver 580.196.07 with actual CUDA kernel profiling, EPUB chapters, TXT,
text-based PDF, OCR-needed scanned-PDF errors, a 200-second audio generation
under the restricted service, Jellyfin indexing and post-job GPU-memory release.
AI generation was previously verified with the pinned local Ollama runtime.

## DEN+ live transition and retrieval

The approved Fedora deployment was migrated using the staged installer on
2026-11-06/07. Its existing WebUI account and four chats retained their IDs and
stable secret. Local Ollama, the workstation connection, native GPU narration
preview, core/add-on checks and Nextcloud mount verification passed.

The dedicated PostgreSQL/pgvector database and CPU embedding service were
tested with real embeddings, committed repository chunks, explicit persistent
memory, namespace isolation and deletion. Workstation `local-light` successfully
retrieved evidence over SSH and answered using local Q5 inference with zero
premium requests. Retrieval measured 0.31 seconds in one end-to-end run; model
generation took 334.58 seconds with the initial larger context. The evidence
budget was subsequently reduced. These samples are not a latency or accuracy
benchmark, and Q4 was not substituted. A later bounded-memory call retrieved
evidence in 0.87 seconds and completed local generation in 147.94 seconds with
zero premium requests; it correctly cited the approved architecture memory.

Web search and page fetching use the existing torrent VPN namespace, not a
second WireGuard session. Live tests checked matching fetch/torrent egress,
unauthenticated request rejection, private-target blocking, failed web/direct
egress with the VPN stopped, continued local retrieval and recovery after
namespace recreation. Initial testing exposed duplicate-identity tunnel risks
and stale namespace clients; the current deployment uses one tunnel and explicit
client recreation. Search engines may still reject or time out VPN requests;
errors are surfaced without direct-Internet fallback.

Encrypted DEN backup and prior-state restoration were exercised after migration,
including the dedicated retrieval database. Existing standalone data/private
configuration remain available for administrator-controlled rollback.
**A reboot and destructive full restore have not been tested.** Earlier
pre-split GPU checks remain historical evidence, not proof of every new setup.

On a spare host, verify preserved old WebUI accounts/secret, LAN/VPN-only HTTPS,
workstation-online/offline selection, native unit recreation, reboot, pause/
restore during backup failure, core update overlays and restore into staging.
Never use a production database or publish raw credentials for disposable tests.
