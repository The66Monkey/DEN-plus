# Optional NAS media client

DEN+ uses Fedora's `cifs-utils` and systemd, not another storage platform or
database. It mounts one existing SMB share read-only at `/mnt/den-nas/media`.
Jellyfin receives the parent `/mnt/den-nas` at `/nas` with read-only `rslave`
propagation, so a late/recovered CIFS mount is visible without a container restart.
NAS storage is not core DEN's media/backup disk and is not included in snapshots.
No OpenMediaVault/TrueNAS server installation is needed for a client mount.

## Setup

1. Use `--prepare-only` for a new installation, or edit the existing private
   deployment settings:
   ```
   NAS_ENABLED=yes
   NAS_SERVER=192.168.50.25
   NAS_SHARE=media
   NAS_UID=1000
   NAS_GID=1000
   ```
   Use a canonical private LAN IPv4 address and a single alphanumeric/dash/
   underscore share name. The fixed mountpoint allows safe unit ownership.
2. Stage `/srv/den/plus/deployment/private/nas.credentials`, owned by root,
   mode 600, containing `username=...`, `password=...` and optionally `domain=...`
   on separate lines. Never put credentials in Git, CLI arguments or chat.
   The private deployment copy is backed up; setup restores the runtime copy at
   `/etc/den-plus/nas.credentials`.
3. Run `sudo den-plus nas-setup`. Apply the reviewed overlay with
   `sudo den start` if adding the Jellyfin bind for the first time.
4. Run `sudo den-plus nas-check` and `sudo den-plus nas-status`.
   Inspect `journalctl -u den-plus-nas-check.service`.

Authentication is fixed at SMB 3.1.1/NTLMSSP with SELinux container labeling,
`ro,nosuid,nodev,noexec`, file mode 0440 and directory mode 0550. No guest,
SMB1/security downgrade, credential regeneration, forced unmount or data deletion
is used to recover an outage.

## Existing mount migration

Setup refuses unowned fstab entries/units or existing CIFS mounts. Explicitly
migrate with console access: save a **private** copy of fstab, credentials, unit/
drop-ins and the Compose override first; pause media consumers, stop the old
automount/mount, and remove only the reviewed entry for `/mnt/den-nas/media`.
Reload systemd, verify the old mount is gone, then run `nas-setup`. Remove only
the obsolete NAS-specific core boot dependency, never GPU/backup dependencies.
An existing `/nas` bind can remain if identical; Compose merges by container
target. Verify the actual CIFS source, read-only options and Jellyfin visibility.
On failure restore the saved configuration; do not erase any share data.

## Retry, status and lifecycle

Automount setup never connects to SMB during core preparation/startup. A separate
timer checks two minutes after boot and every five minutes after each check.
Each check attempts at most three mounts/reads, with a 20-second mount timeout,
10-second directory-read timeout and five-second pauses. The service has a
150-second ceiling. A kernel task stuck in uninterruptible I/O can outlive a
userspace timeout; do not promise hard network recovery deadlines.

The probe verifies the actual CIFS source, read-only flag and directory readability,
not an empty local directory. An outage writes an explicit unavailable record to
`/srv/den/cache/addons/den-plus-nas-status.json` and fails the check unit, without
failing core health/homepage. `nas-status` shows the timestamped last probe, not a
continuous guarantee; use `nas-check` for current verification.
Manual stopping of DEN+ pauses probes without unmounting files in use. Backup
restores exactly the previous timer state and never starts a previously stopped
probe timer; the remote read-only share is not backed up.

To retire management, set `NAS_ENABLED=no` and run `sudo den-plus nas-setup`.
This disables the probe timer and future automount startup; it intentionally
leaves existing read-only mounts available until consumers are stopped and the
operator explicitly stops the mount/automount. Apply the changed Compose overlay
before removing host mountpaths. Secrets/ownership records are retained for
recovery; do not reuse the fixed mountpoint for another unmanaged share without
first explicitly retiring its units and ownership.
