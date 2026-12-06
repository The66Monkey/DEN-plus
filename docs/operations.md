# Operations, updates and recovery

Edit `/srv/den/plus/deployment/.env`, then run the appropriate `den-plus` setup
command. Core `/opt/den/.env` contains no extra AI/narration/power settings.

```bash
sudo den-plus setup
sudo den-plus start
sudo den-plus stop
sudo den-plus check
sudo den-plus ai-status
sudo den-plus audiobooks-status
sudo den-plus nas-status
```

Integrated core start/stop/check dispatches to DEN+'s trusted private hook.
The hook runs while DEN holds its lock and never calls `den` recursively.
WebUI belongs to the separate den-plus Compose project. Stalwart and LAMP run
in DEN's core Compose project so Traefik can route mail TLS and the private
website. Narration only contributes Nextcloud inbox mounts; Jellyfin remains
core-owned.

The core homepage shows a separate **DEN+ functions** section, refreshed by
setup/integration and core start preparation. Only enabled features have links;
a small expandable "Other features (not enabled)" list shows the rest without
dead links. Retrieval and GPU power policy link to their guides/CLI instructions
because they have no dedicated web interface. NAS and narration link to their
existing Jellyfin/Nextcloud interfaces. This never enables a disabled feature.

[Optional NAS media](nas.md) uses CIFS/systemd automounts and independent bounded
retry checks. NAS outages never fail core health; no additional database/platform
is installed.

[Optional BOINC](boinc.md) is disabled by default. Explicit setup installs the
client and adds a timestamped homepage summary with a read-only detail page.
Existing projects, computing preferences and GPU power policies are preserved.

[Optional VidBee](vidbee.md) uses the completed downloads folder and follows
the core torrent VPN setting.

## Backups

See [secondary-disk model/cache storage](ai.md#secondary-disk-models-and-caches)
for placement, mount dependencies and migration/recovery requirements.

Use `sudo den backup`. Its `before-backup` hook records the currently running
WebUI, native Ollama, narration timer/worker and optional NAS probe timer before stopping them; `after-backup`
restores that exact state even after snapshot failure. DEN then stops its core
Compose project, including enabled Stalwart and LAMP services, while snapshotting.
A stopped model server is not automatically started. Runtime profiles/work
staging are excluded; ebooks, finished audio, records, models, mail, website
files, secrets and add-on deployment remain inside `/srv/den` snapshots.

If a backup was interrupted, inspect `/srv/den/cache/addons/den-plus-backup-state`
and the journal,
then run `sudo den-plus resume-backup`. A stale record blocks a new backup
instead of silently guessing prior state.

## Separate updates

Core DEN updates preserve the generic hook/overlays but **never update DEN+ code**.
No automatic add-on repository updater is installed. For a reviewed DEN+ release:

1. Back up first with current commands and save private settings/units.
2. Stop DEN+; copy only the reviewed release's `bin`, `lib`, `templates`, `tools`, `docs`,
   `config`, `VERSION`, README and licenses into its deployment. Preserve `.env`
   and `private` secrets/state. Do not copy `.git`, test media or credentials.
   Restore executable mode with `sudo chmod 755 /srv/den/plus/deployment/bin/den-plus`
   after copying from a checkout/archive that stores scripts without execute bits.
3. Run `sudo den-plus setup`, then verify both health commands, old accounts,
   native GPU generation and an audiobook. Do not blindly downgrade model/data
   schemas after a failed update; restore from a verified pre-update snapshot.

## Recovery

Follow core DEN's staged, verified recovery guide. Its `/srv/den` restore includes
DEN+'s deployment and private settings/secret. The restored generic hook executes
that deployment; `prepare` reinstalls missing native runtimes/units before core
containers start, and `start` starts enabled add-on services afterward.

Recreate `/usr/local/bin/den-plus` pointing at
`/srv/den/plus/deployment/bin/den-plus` if absent. Keep old WebUI secrets paired
with old databases. Workstation models and SSH keys are outside DEN backups.
Recovery has local/mocked coverage, not a full destructive live-server drill.

## Disable

Stop core DEN with `sudo den stop` before setting a Compose feature to `no`,
then run `den-plus setup`. Remove Nextcloud's inbox mount before disabling its
Compose mount. Inputs, audio,
models, mail and website files are never automatically deleted. Run
`sudo den start` to apply changed Compose services and mounts. Setup disables
the disabled feature's native units so it cannot restart on boot. An empty
NVIDIA cap leaves the previously applied policy in place; explicitly retire
its unit/timer only after reviewing the resulting hardware state.
