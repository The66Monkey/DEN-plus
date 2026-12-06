# Install DEN+

This is a separately versioned add-on, not an enhanced copy of DEN.
Install current core DEN first. DEN+ requires its add-on lifecycle and homepage
integration; default Inbuxa also requires add-on ingress support. VidBee
requires the add-on VPN change hook. These capabilities were added at different
revisions, including revisions with the same DEN version number. The installer
checks the selected features rather than relying on the version number.
Existing enhanced servers must follow
[migration](migration.md) before replacing their core deployment.

On a Fedora x86-64 server:

```bash
git clone https://github.com/The66Monkey/DEN-plus.git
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
MATRIX_ENABLED=no
VIDBEE_ENABLED=no
LAMP_ENABLED=yes
INBUXA_ENABLED=yes
SMTP_BIND_ADDRESS=0.0.0.0
SMTP_PORT=25
MAILBOX_BIND_ADDRESS=0.0.0.0
MAILBOX_SUBMISSION_PORT=465
MAILBOX_IMAPS_PORT=993
INBUXA_SETUP_PORT=18082
INBUXA_PROXY_SUBNET=172.31.254.0/29
NVIDIA_POWER_LIMIT_W=
NVIDIA_GPU_ID=0
```

LAMP and Inbuxa are enabled by default. Set either setting to `no` to disable
that service. Inbuxa's first-run setup listener is always bound to loopback;
the configured `INBUXA_SETUP_PORT` is its host-side tunnel port. SMTP and
mailbox ports bind to the configured IPv4 addresses. Read the [LAMP](lamp.md)
and [mail](mail.md)
guides before enabling them.
For the optional Matrix and Matrimail pilot, see [Matrix email](matrix.md).
For optional video downloads, see [VidBee](vidbee.md).

Run:

```bash
sudo bash install.sh /path/to/den-plus.env
sudo den start
sudo den-plus check
sudo den check
```

`den start` applies the LAMP, Inbuxa and other core Compose overlays on the
first installation. The settings and deployment are stored under
`/srv/den/plus/deployment`, root-private and covered by core backups.
The CLI symlink is `/usr/local/bin/den-plus`. Existing add-on integration files
are not overwritten without ownership; conflicting data or listeners also stop
installation rather than creating new databases.
If setup fails after staging, resolve the reported error and run
`sudo den-plus setup` to retry; do not rerun the installer or delete saved data.
When changing enabled Compose services or port bindings later, run
`sudo den-plus setup` and `sudo den start` to apply the overlay. Stop core DEN
before disabling a running service so its old container is removed cleanly.

For migration, `sudo bash install.sh --prepare-only /path/to/den-plus.env`
stages the deployment without installing runtimes or starting services. Restore
the existing WebUI secret before `sudo den-plus setup`.

Setup downloads pinned Ollama/Kokoro software and verified assets. AI data stays
under `/srv/den/ai`; narration under `/srv/den/audiobooks` and media storage.
Native service names/runtime paths retain older names for migration compatibility,
but templates/settings and commands now belong to DEN+.

An optional NVIDIA cap is a board-wide limit: check the supported range and
current setting with `nvidia-smi`. An empty setting leaves hardware policy
unchanged; removal does not raise a previously applied cap. The add-on does not
install or replace NVIDIA drivers.

See [AI](ai.md) for WebUI account setup, private DNS and workstation tunnels,
[audiobooks](audiobooks.md) for a Jellyfin library and narrator preview, and
[operations](operations.md) for applying settings and backups. Test generation
and service recreation when enabling AI or audiobooks. Installation may require
several GB of disk and minutes of downloads.
