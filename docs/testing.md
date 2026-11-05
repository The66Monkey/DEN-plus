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
and prior-state backup restoration. Tests never deploy to a live host.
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

**Those live checks predate the repository split.** The separated DEN+ installer,
project transition and recovery hooks require a spare-host integration test
before deployment. This split intentionally does not change the current server.

On a spare host, verify preserved old WebUI accounts/secret, LAN/VPN-only HTTPS,
workstation-online/offline selection, native unit recreation, reboot, pause/
restore during backup failure, core update overlays and restore into staging.
Never use a production database or publish raw credentials for disposable tests.
