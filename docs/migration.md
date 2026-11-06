# Migration from enhanced DEN or a standalone lab

**No server is migrated by the repository split.** Existing AI/audiobook services,
settings and commands remain as deployed until an administrator approves and
performs this migration. Do not run the new installer over a lab database.

## Preparation

1. Back up the current server using its current working DEN commands. Export
   a recovery kit and save a separate private copy of `/opt/den`, native unit
   files, `/etc/den` power/narration policy and any standalone lab settings.
2. Record container projects, listeners, native users/units, model paths,
   Nextcloud mount IDs, Jellyfin library paths, WebUI data and stable secret.
   Do not paste secrets into issues or commit them.
3. Obtain reviewed checkouts of both new core DEN and DEN+. Keep the live
   services unchanged while preparing those checkouts/settings.

## Configuration split

Copy only `AI_*`, `AUDIOBOOKS_*`, `NVIDIA_POWER_LIMIT_W` and `NVIDIA_GPU_ID` from
the old private `/opt/den/.env` into a new private `den-plus.env` matching
`config/example.env`. Remove those keys from the candidate **core** settings;
keep core `DOMAIN`, `EMAIL`, networking and all generated secrets unchanged.
Core's new parser rejects old extra keys with migration guidance. Do not
regenerate credentials to make validation pass.

DEN+'s canonical settings are `/srv/den/plus/deployment/.env`. Runtime exports
move to `/etc/den-plus` and its own `private` directory. Native data stays at
`/srv/den/ai`, `/srv/den/audiobooks`, and the existing ebook/audio media paths.

## Explicit service transition

During an approved maintenance window:

1. Stop the old narration timer/worker and local Ollama/WebUI using their actual
   old names. Preserve databases, uploads and models. A workstation's Ollama
   and SSH keys stay on that workstation.
2. Install the new core release with its sanitized settings. Restore/review
   routes-custom and Compose overrides: remove only obsolete AI routes/mounts
   that would conflict with DEN+'s owned integration files. Do not drop other
   custom routes, DNS or Fluxer infrastructure settings.
3. Stage DEN+ with `sudo bash install.sh --prepare-only /path/to/den-plus.env`.
   No add-on services start during staging. Setup will **refuse** unowned existing
   `addon-hook`, `compose-addon.yml`, `routes-addon.json`, `dns-addon.conf` or
   `backup-excludes`; merge/relocate conflicting customizations explicitly.
4. For an existing WebUI database, restore its matching secret into DEN+'s
   `private/ai-webui.env` **before first WebUI startup**. The required file shape
   includes `WEBUI_SECRET_KEY`, `WEBUI_ADMIN_EMAIL` and `WEBUI_ADMIN_PASSWORD`.
   Never generate a new WebUI secret over existing accounts. Then run
   `sudo den-plus setup`.
5. Move only the management of native unit files/runtime exports to the new
   templates. `den-ai-ollama`, `den-audiobooks` and `den-nvidia-power` names are
   retained; do not run old/new workers concurrently.
6. Transition WebUI from its old Compose project to **den-plus**, pointing at
   the preserved data. Remove the old container only after stopping it and
   confirming the new service works; never delete volumes/data to resolve ports.

The default install is designed for a fresh add-on deployment. Existing databases
need `--prepare-only` and manual staging of their secret/data before first setup.
There is deliberately no automatic import of standalone labs.

For a standalone lab, its listeners may use the same ports but different data
paths/users. Back up/copy its data explicitly to the canonical directories,
preserve ownership/session secrets and stop conflicting listeners first.
Do not infer adoption from a working port or clone an empty database over it.
After verification, disable the old native Ollama unit and the old container's
restart policy so a reboot cannot start competing deployments. Preserve the
old data and private configuration for rollback.

## Verification before retiring old management

- Sign in with existing WebUI accounts and inspect old chats/uploads.
- Generate locally and from the workstation; verify GPU and manual selection.
- Upload a DRM-free test book through Nextcloud and play completed audio in
  the existing Jellyfin library.
- Confirm `den-plus check`, `den check`, exact LAN/VPN DNS, HTTPS allowlists,
  timer state, GPU headroom and idle unloading.
- Back up and test restore/staging with the new add-on hook. The add-on's
  restored deployment must exist before the core recovery hook starts it.
- Retire only obsolete templates/configuration after the new backup and recovery
  path are verified. Retain the old board power cap until its replacement is
  verified; disabling a timer does not reset hardware state.

Until approved migration, keep the running server on its current release.
Repository commits/pushes alone do not deploy or alter it.
