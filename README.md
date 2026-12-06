# DEN+

A **standalone add-on** for [core DEN](https://github.com/The66Monkey/DEN),
hosted on [Forgejo](https://git.scandinavianhacking.dedyn.io/The66Monkey/DEN-plus)
and mirrored on [GitHub](https://github.com/The66Monkey/DEN-plus).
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
software/model assets; narration runs without external networking.

## Start here

1. Install a current core DEN with add-on homepage and ingress support.
   VidBee also requires the add-on VPN change hook.
2. Read [installation](docs/installation.md).
3. For an existing enhanced DEN or standalone installation, read
   [migration](docs/migration.md) **before updating the live core**.

```bash
sudo bash install.sh /path/to/den-plus.env
sudo den start
sudo den-plus check
sudo den check
```

The installer enables the LAMP website and Inbuxa mail by default; AI,
audiobooks and GPU power policy remain opt-in. It uses a separate CLI and
settings under `/srv/den/plus/deployment`, included in DEN backups. It does not
fork or duplicate DEN's base application stack.

## Guides

- [AI, GPU memory and workstation model selection](docs/ai.md)
- [Local retrieval, persistent memory and VPN web search](docs/retrieval.md)
- [Local coding with Continue](docs/local-coding.md)
- [Offline audiobooks and narrator previews](docs/audiobooks.md)
- [Optional NAS media management](docs/nas.md)
- [Optional BOINC](docs/boinc.md)
- [Inbuxa mail](docs/mail.md)
- [Matrix email pilot](docs/matrix.md)
- [VidBee downloads](docs/vidbee.md)
- [Private LAMP site](docs/lamp.md)
- [Backup, recovery and separate updates](docs/operations.md)
- [Validation and test limits](docs/testing.md)

Software: [MIT](LICENSE). Documentation: [CC BY 4.0](LICENSE-docs).
