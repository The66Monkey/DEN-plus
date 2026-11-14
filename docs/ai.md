# Private AI through DEN+

Core DEN has no AI settings or AI commands. Enable AI in the separate
`/srv/den/plus/deployment/.env`:

```text
AI_ENABLED=yes
AI_MODEL=llama3.2:3b
AI_REMOTE_OLLAMA_URL=
```

Then run `sudo den-plus ai-setup`. Open WebUI is served at `https://ai.DOMAIN`,
with core DEN's exact LAN/VPN allowlist and TLS. Its container belongs to the
**den-plus** Compose project, not the base DEN project.

For workstation coding assistance, see [retrieval and persistent memory](retrieval.md).
This is a separate opt-in service: WebUI knowledge does not automatically become
available to local-light, and local-light memory does not alter WebUI chats.
For Continue's multi-step local agent and a DEN code-review helper, see the
[repeatable local coding setup](local-coding.md).

## Storage, accounts and networking

WebUI accounts/chats/uploads remain in `/srv/den/ai/webui`; local model weights
remain in `/srv/den/ai/ollama`. The pinned, SHA-256-verified Ollama runtime stays
under `/opt/den-ai`, running as `den-ai`, not root. Existing service names/data
paths are retained deliberately for migration compatibility.
Native Ollama's generated runtime environment is also installed under
`/etc/den-plus` for systemd; the private deployment copy remains in backups.

### Secondary-disk models and caches

On core DEN releases supporting `SECONDARY_CACHE_ENABLED=yes`, fresh
installations with `MEDIA_MOUNT` create persistent bind mounts for:

| Application path | Secondary-disk path |
| --- | --- |
| `/srv/den/ai/ollama/models` | `MEDIA_MOUNT/den/ai/ollama/models` |
| `/srv/den/ai/webui/cache` | `MEDIA_MOUNT/den/ai/webui/cache` |
| `/srv/den/ai/rag/embedding` | `MEDIA_MOUNT/den/ai/rag/embedding` |

The applications keep their original paths. WebUI accounts, chat history and
uploads outside its cache, and the RAG PostgreSQL database at
`/srv/den/ai/rag/database`, remain on the primary disk. AI models/caches remain
included in DEN snapshots; Jellyfin/Immich caches are excluded.

Existing deployments without the setting retain their placement. Changing the
setting or running `den-plus ai-setup` alone does not migrate data.
For a migration, stop `den-ai-ollama.service` and the `openwebui`/`rag` containers,
copy and checksum-verify these directories while preserving Linux ownership,
permissions, hard links, ACLs and SELinux labels, then install and activate
matching bind-mount units. Recreate or restart the affected containers only
after mounting; WebUI's parent directory is a container bind mount.

Native Ollama must require `/srv/den/ai/ollama/models` through its systemd
storage drop-in. Activate mounts before attaching dependencies to running
services. Do not replace databases, credentials or application paths.
Verify mounts, existing accounts/history and model availability before deleting
the old primary-disk copies:

```bash
findmnt /srv/den/ai/ollama/models
findmnt /srv/den/ai/webui/cache
findmnt /srv/den/ai/rag/embedding
df -h /srv/den /srv/den/ai/ollama/models
sudo den-plus ai-status
sudo den-plus check
sudo den check
```

For recovery, preserve the mount units and native Ollama's storage drop-in.
Keep the matching secondary-disk directories absent or empty before promoting
a verified restore. Restore the saved storage setting along with the deployment;
do not start Ollama or the containers before their mounts are available.

### Accounts and networking

The initial WebUI administrator uses core DEN's `EMAIL` and a random password
in `/srv/den/plus/deployment/private/ai-webui.env`. Retrieve it privately,
sign in and change the password. Generated credentials initialize only a new
database; they cannot reset an existing account. Preserve the WebUI secret and
database during updates/recovery. Signups, direct browser connections and
cloud/OpenAI inference are disabled.

WebUI uses host networking to reach localhost Ollama/tunnel endpoints, but
binds only to `172.30.44.1:28413`. Native Ollama binds `127.0.0.1:11435`. Do not
publish those ports, broaden the listener addresses, disable TLS verification
or forward them from the router. The add-on contributes an additive private
Traefik route and exact WireGuard DNS record; custom core routes are preserved.

For LAN devices without VPN, add an exact `ai.YOUR-DOMAIN -> DEN-LAN-IP` DNS
rewrite. DNS-challenge certificates need no public AI A/AAAA record; core DDNS
does not add one. Allow the DNS token to manage `_acme-challenge.ai` TXT records.
Certificate transparency still publishes the hostname. HTTP challenges need
a separately managed public AI DNS record pointing at the existing HTTP
validation endpoint; the actual app remains allowlisted.

## Model selection and GPU residency

DEN+'s default is a modest 3B chat model: 4096-token context, one loaded model,
one simultaneous generation and a **two-minute idle unload**. Idle residency
is not constant inference. Opening/closing WebUI does not directly load/unload
a model. Inspect generation and GPU use; CPU fallback is not proof of GPU use.

```bash
sudo den-plus ai-status
sudo journalctl -u den-ai-ollama.service -n 50 --no-pager
OLLAMA_HOST=127.0.0.1:11435 /opt/den-ai/ollama-0.40.13/bin/ollama ps
OLLAMA_HOST=127.0.0.1:11435 /opt/den-ai/ollama-0.40.13/bin/ollama stop llama3.2:3b
```

Change `AI_MODEL` in DEN+'s settings, run `sudo den-plus ai-setup`, refresh WebUI
and select the new tag in its picker. The setting provisions a model; it does
not force existing chats to switch or delete older downloads.

Older NVIDIA cards require a compatible driver/CUDA backend. The pinned runtime
includes CUDA 12 and CUDA 13; do not replace a working legacy driver because
CUDA 13 skips an old GPU. A GTX 970 with a 580-series driver was previously
verified generating the 3B model on GPU. Other hosts require a real test.
Jellyfin and narration can contend for memory/compute.

With a configured or retained NVIDIA power policy, DEN+ installs an additive
`den.service` drop-in ordering startup after Fedora's `akmods.service`. The
power-policy unit waits for it too. Kernel/distribution upgrades can rebuild
the driver during boot; starting DEN before that finishes otherwise prevents
the core containers from starting. An unsuccessful build still requires repair:
inspect `journalctl -u akmods.service -b` and retry `systemctl start den.service`
after the GPU responds. No driver errors are bypassed and the power cap remains.

## Workstation Ollama

Keep workstation Ollama on localhost and set DEN+'s endpoint:

```text
AI_REMOTE_OLLAMA_URL=http://127.0.0.1:11434
```

From that workstation, establish a private reverse SSH listener:

```bash
ssh -NT -o BatchMode=yes -o StrictHostKeyChecking=yes \
  -o ExitOnForwardFailure=yes -o ServerAliveInterval=30 -o ServerAliveCountMax=3 \
  -R 127.0.0.1:11434:127.0.0.1:11434 YOUR-USER@DEN-LAN-IP
```

Rerun `sudo den-plus ai-setup`. WebUI aggregates both installed-model lists.
**Selection is manual:** it requests the exact selected model, not whichever
is already loaded. Select DEN's model if the workstation is offline; there is
no silent provider substitution. Browser location does not select the GPU.

On the workstation, use `ollama list`, `pull TAG`, `show TAG`, `run TAG`,
`ps`, `stop TAG` and `rm TAG`. Downloaded models use disk, not GPU memory;
`stop` unloads without deleting. Downloaded arbitrary GGUF folders must first
be imported through an Ollama Modelfile and `ollama create TAG -f Modelfile`.
Registered models appear in WebUI even unloaded; refresh after importing.
Do not import vision projectors as standalone chat models. Unsupported
architectures, split GGUFs, chat templates and tool capability need independent
verification. Do not claim tools/vision based on filenames alone.

The repeatable [GGUF importer](../tools/import-local-models.sh) belongs on the
workstation, not in a server timer:

```bash
bash tools/import-local-models.sh /mnt/Games/LocalModels
ollama run qwen3.8-27b-ud-q4_k_m:latest
```

It registers top-level GGUF files using lowercase filenames as tags and skips
vision projectors. Refresh WebUI after successful registration; testing with
`ollama run` is optional and actually loads the model. Rerunning the importer
replaces those model definitions, so keep custom templates/parsers in your own
Modelfile instead of applying this generic importer to customized tags.

For compatible Qwen3.5-family imports, the architecture's supported built-in
`RENDERER`/`PARSER` can be `qwen3.5` with `TEMPLATE """{{ .Prompt }}"""`; verify
both text generation and real tools. Vision projectors remain separate.

DEN+'s idle policy does not configure workstation Ollama. Background clients
such as Continue autocomplete can reload a stopped model; disable them while
gaming if needed. Workstation weights and SSH keys are not copied to DEN.
For reconnect, use a workstation systemd user service with `Restart=always`.
Before-login lingering needs separate approval. Keep SSH gateway forwarding
disabled; inspect/approve only the specific SELinux SSH port label if needed.

## Stopping and migration

`sudo den-plus stop/start` manages the add-on; integrated core `den stop/start`
also invokes its lifecycle hook. [Backups and recovery](operations.md) preserve
prior service state. A standalone lab is **never auto-adopted**: existing
listeners, databases and secrets must be backed up and explicitly migrated.
See [migration](migration.md). Do not create a fresh WebUI database over a lab
or delete volumes to resolve a listener conflict.
