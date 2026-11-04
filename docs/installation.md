# Install DEN+

This is a separately versioned add-on, not an enhanced copy of DEN.
Install core DEN **1.2.0+** first. Existing enhanced servers must follow
[migration](migration.md) before replacing their core deployment.

On a Fedora x86-64 server with access to your local Forgejo:

```bash
git clone https://git.scandinavianhacking.dedyn.io/The66Monkey/DEN-plus.git
cd DEN-plus
cp config/example.env /path/to/den-plus.env
chmod 600 /path/to/den-plus.env
```

Edit that private file, enabling only desired features. No core domain, email,
network, backup passwords or administrator passwords belong in it:

```text
AI_ENABLED=yes
AI_MODEL=llama3.2:3b
AI_REMOTE_OLLAMA_URL=
AUDIOBOOKS_ENABLED=yes
AUDIOBOOKS_USER=admin
AUDIOBOOKS_VOICE=af_heart
AUDIOBOOKS_LANG=en-us
AUDIOBOOKS_DEVICE=auto
NVIDIA_POWER_LIMIT_W=
NVIDIA_GPU_ID=0
```

Run `sudo bash install.sh /path/to/den-plus.env`. The settings/deployment land
under `/srv/den/plus/deployment`, root-private and covered by core backups.
The CLI symlink is `/usr/local/bin/den-plus`. Existing add-on integration files
are not overwritten without ownership; conflicting labs/listeners also stop
installation rather than creating new databases.

For migration, `sudo bash install.sh --prepare-only /path/to/den-plus.env`
stages the deployment without installing runtimes or starting services. Restore
the existing WebUI secret before `sudo den-plus setup`.

Setup downloads pinned Ollama/Kokoro software and verified assets. AI data stays
under `/srv/den/ai`; narration under `/srv/den/audiobooks` and media storage.
Native service names/runtime paths retain older names for migration compatibility,
but templates/settings and commands now belong to DEN+.

An optional NVIDIA cap is a board-wide limit: check the supported minimum,
maximum and existing setting with `nvidia-smi`. An empty setting leaves hardware
policy unchanged; removal never raises a previously applied cap. Never assume
125 W suits every card. The add-on does not install/replace NVIDIA drivers.

See [AI](ai.md) for WebUI account setup, private DNS and workstation tunnels,
and [audiobooks](audiobooks.md) for a Jellyfin library and narrator preview.
Verify `sudo den-plus check` and `sudo den check`, real generation and service
recreation. Installation may require several GB of disk and minutes of downloads.

Source is public on the local Forgejo by choice; deployment settings and data
are not. Use existing approved Git credentials for pushing. Do not grant broad
passwordless sudo, share private keys/passwords, or commit deployment secrets.
