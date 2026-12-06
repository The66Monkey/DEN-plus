# DEN+ (temporary name: DEN-plus)

A **standalone add-on** for [core DEN](https://github.com/The66Monkey/DEN),
hosted on [local Forgejo](https://git.scandinavianhacking.dedyn.io/The66Monkey/DEN-plus).
Core DEN stays focused on files, photos, media, Git and private networking.
This repository owns optional services and workflows:

- Private **Open WebUI + local Ollama**, with optional workstation Ollama through
  an SSH reverse tunnel.
- Optional **PostgreSQL/pgvector retrieval and explicit memory** for local-light,
  with CPU embeddings and VPN-isolated web search/fetch.
- Offline **Kokoro ebook narration**: Nextcloud Audiobook Inbox -> MP3 tracks ->
  Jellyfin Books library.
- **Inbuxa mail** with SMTP, IMAPS, submission, webmail and administration.
- Optional private **Matrix and Matrimail** for email conversations in Element.
- Optional **VidBee** web downloads using the shared completed-downloads folder.
- A private **PHP/Apache LAMP website** behind DEN's HTTPS edge.
- Optional persistent NVIDIA board power limits.
- Optional read-only **SMB NAS media**, with systemd automount and independent
  bounded retry checks; NAS outages do not block core DEN.

No cloud AI inference or subscription is enabled. Setup downloads
software/model assets; narration runs without external networking. The source
repository is public by choice; deployment secrets stay private, as do
LAN/VPN-only services.

## Start here

1. Install **core DEN 1.2.0 or newer** with generic add-on integration.
2. Read [installation](docs/installation.md). Use a private settings file;
   never put secrets or deployment data in this Git repository.
3. For an existing enhanced DEN or standalone lab, read
   [migration](docs/migration.md) **before updating the live core**.

```bash
sudo bash install.sh /path/to/den-plus.env
sudo den-plus ai-status
sudo den-plus audiobooks-status
```

The installer enables the LAMP website and Stalwart mail by default; AI,
audiobooks and GPU power policy remain opt-in. It uses a separate CLI and
settings under `/srv/den/plus/deployment`, included in DEN backups. It does not
fork or duplicate DEN's base application stack.

## Guides

- [AI, GPU memory and workstation model selection](docs/ai.md)
- [Local retrieval, persistent memory and VPN web search](docs/retrieval.md)
- [Offline audiobooks and narrator previews](docs/audiobooks.md)
- [Optional NAS media management](docs/nas.md)
- [Inbuxa mail](docs/mail.md)
- [Matrix email pilot](docs/matrix.md)
- [VidBee downloads](docs/vidbee.md)
- [Private LAMP site](docs/lamp.md)
- [Backup, recovery and separate updates](docs/operations.md)
- [Validation and test limits](docs/testing.md)

**Repository split status:** software/documentation are separated. An explicitly
approved Fedora deployment has now migrated its existing WebUI accounts/chats
and native services to DEN+. Retrieval, shared-VPN egress, encrypted backup and
prior-state restoration have live coverage; reboot and destructive full restore
remain untested. See [validation and limits](docs/testing.md).

Software: [MIT](LICENSE). Documentation: [CC BY 4.0](LICENSE-docs).
