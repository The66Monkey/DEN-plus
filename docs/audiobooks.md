# Offline audiobooks through DEN+

**Nextcloud Audiobook Inbox -> Kokoro narration -> Jellyfin Books library**

[Kokoro TTS](https://github.com/nazdridoy/kokoro-tts) is a CLI, not a web-based
"Studio." No Calibre, Audiobookshelf, subscriptions or cloud inference are
required. Install packages/models once; the worker has no external networking.

## Enable and upload

In `/srv/den/plus/deployment/.env`, set:

```text
AUDIOBOOKS_ENABLED=yes
AUDIOBOOKS_USER=admin
AUDIOBOOKS_VOICE=af_heart
AUDIOBOOKS_LANG=en-us
AUDIOBOOKS_DEVICE=auto
```

Run `sudo den-plus audiobooks-setup`. The installer adds an override to core
DEN for Nextcloud and its cron container, briefly recreating only those two.
It enables Nextcloud External storage and grants **Audiobook Inbox** only to
the selected existing account. No account password is needed, and conflicting
mounts fail explicitly.

The inbox is backed by `/srv/den/media/ebook-inbox`. The converter never accesses
Nextcloud's internal user-data directory. It receives traversal-only ACL access
to the media root, not permission to list or modify unrelated media directories.

In Jellyfin, add a **Books** library named **Audiobooks**, pointing at
`/media/audiobooks`. Enable real-time monitoring or scheduled scans. This is
a one-time administrator UI action; the add-on does not change Jellyfin accounts.

Upload complete DRM-free books directly into the inbox:

- **EPUB:** readable chapters from Kokoro's EPUB extractor.
- **TXT:** UTF-8 text, one MP3 track.
- **PDF:** extractable text, one MP3 track per readable page. Layout, columns
  and headers may sound less polished than EPUB. Empty pages are logged.
- **Scanned PDFs:** reported as requiring OCR (optical character recognition:
  converting page images into readable text). No OCR stage is installed.
- Encrypted/DRM-protected books are unsupported. Other formats, symlinks,
  hidden files and nested directories are ignored.

The timer checks every minute; files must be at least two minutes old. Sources
are copied and hashed, rejecting changes during copying. One book runs at a
time. Originals remain untouched; completed tracks publish atomically under
`/srv/den/media/audiobooks`. Incomplete work stays in a separate hidden work
directory outside the Jellyfin library.

Inputs are deduplicated by content/voice/language. Reuploading identical content
does not regenerate it; changed content/settings produce a new audiobook.
Old audio is never automatically deleted.

Narration revisions also produce a new audiobook on the next queue run, even
when the input and voice are unchanged. Updating this worker can therefore
regenerate books still present in the inbox; budget time and output space.

```bash
sudo den-plus audiobooks-status
sudo den-plus audiobooks-run
sudo journalctl -u den-audiobooks.service -n 100 --no-pager
sudo den-plus audiobooks-retry
```

Failures persist with explicit errors and are skipped until retry or changed
content/settings; other books can proceed. Retry retains completed output.
Shutdown interrupts a running book, which restarts from the beginning.

The worker reuses one eSpeak backend per book. Creating a backend for every
sentence accumulates shared-library copies in temporary storage and can exhaust
the service's 3 GiB memory limit on long books, preventing publication. This fix
preserves narration settings and existing output identities; missing output is
regenerated automatically.

## Narrator preview and GPU policy

Default: **af_heart / en-us**, a US-English female voice. For UK-English female,
try **bf_emma / en-gb**. Edit both relevant settings, rerun setup and listen to
`voice-preview.mp3` in Jellyfin before processing long books.

### Phrasing and pauses

The worker phonemizes complete sentences rather than arbitrary 160-character
text slices. It recognizes common English abbreviations, initials, decimals
and dialogue punctuation, then prefers clause punctuation when splitting
phonemes to a 96-character inference limit. Very long clauses still
need word-boundary splits; this improves pacing without promising human
narrator-level expression.
Punctuation takes priority even for a short opening clause: the worker does
not skip an early comma just to fill more of the inference window.
The former 80-character limit is extended slightly to fit more complete clauses;
the 1536 MiB ONNX arena limit and GPU headroom checks remain unchanged.

Kokoro trims generated edge silence. The worker adds 120 ms at split commas,
200 ms at split colons/semicolons/dashes, 300 ms between sentences, and 600 ms
at paragraph ends. Word-only continuation splits have no added pause.
Voice and speaking speed remain unchanged.

For TXT and extracted EPUB prose, each nonempty line is treated as a paragraph.
Use paragraph-per-line TXT rather than hard-wrapped lines; otherwise every
wrapped line receives a paragraph pause. PDF single line breaks are joined
as layout wrapping; blank lines remain paragraph boundaries. Extraction quality
still matters, especially for PDF.

Python 3.12, Kokoro and optional CUDA 12/cuDNN 9 libraries are isolated under
`/opt/den-tts`; system Python and the NVIDIA driver are unchanged. Model assets
are SHA-256 verified. `auto` verifies actual generation and ONNX kernel
profiling, with explicitly reported/tested CPU fallback if GPU support fails.
`cuda` requires successful GPU generation; `cpu` intentionally avoids it.
Effective settings are saved in `/etc/den-plus/audiobooks.env`.

The previously integrated worker was verified on GTX 970 / driver 580.196.07
with real EPUB/TXT/PDF CUDA generation. It bounds the ONNX arena to 1536 MiB,
uses small phoneme chunks and shrinks the arena between runs. This is not a cap
on every driver/process allocation. Work waits for 2560 MiB free before starting
and defers below 512 MiB headroom between chunks.

**Jellyfin, local Ollama and workstation Ollama stay running.** No model is
forcibly unloaded. A memory check cannot guarantee contention-free playback;
another process can allocate afterward. CUDA runtime errors remain failures,
not silent CPU success. Choose `cpu` and rerun setup/retry if necessary.
The narration model unloads when its book subprocess exits.

## Lifecycle and data

Integrated `sudo den stop/start` calls DEN+'s hook; `sudo den-plus stop/start`
manages only extras. Backup pauses the worker/timer, excludes staging and
restores prior state. Inbox, audio, model weights, records and add-on deployment
are inside DEN's backup tree. Follow [operations/recovery](operations.md).

Before disabling, stop the timer/worker and remove the Nextcloud external mount
through its administrator UI, then set `AUDIOBOOKS_ENABLED=no` and run
`sudo den-plus setup`. Existing inputs/output remain. Inspect and remove only
specific stale `book-*` job directories under `/srv/den/media/.audiobooks-work`
while conversion is stopped.
