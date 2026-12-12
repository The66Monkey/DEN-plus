# Optional BOINC

BOINC is disabled by default. DEN+ can install Fedora's `boinc-client`, manage
its service and add a read-only status card to the DEN homepage. No project,
account or computing preference is configured automatically.

## Install

Set these in `/srv/den/plus/deployment/.env`:

```text
BOINC_ENABLED=yes
BOINC_RUSTICL_ENABLE=
```

For an AMD GPU using Mesa Rusticl, set `BOINC_RUSTICL_ENABLE=radeonsi`.
Existing OpenCL drivers, BOINC accounts, tasks, preferences and GPU power
policies are preserved. Setup grants the service the `render` and `video`
supplementary groups; an already-running client picks up the drop-in at its
next restart.

```bash
sudo den-plus boinc-setup
sudo den-plus boinc-status
```

Attach projects using BOINC's tools and the project's account settings. BOINC
GPU applications still use host CPU and RAM. Setup does not choose a GPU power
limit.

## Homepage

The enabled BOINC card shows status, project, task progress and available GPU
utilization, temperature and power measurements, including the configured cap.
Reload the homepage for the latest card summary. Open the card for task
resources, elapsed/estimated remaining time, VRAM, host credits and pause
reasons. The detail page reloads every 30 seconds; each snapshot is timestamped.

The collector uses read-only local BOINC RPCs and GPU counters. It never reads
account keys or the GUI RPC password. No additional HTTP service, port or
remote BOINC control is enabled. The page uses DEN's existing private homepage
and is absent from the disabled-feature list.
The timer waits up to six hours for an active DEN operation before reporting a
lock timeout; the snapshot timestamp shows when it was last refreshed.

```bash
sudo den-plus boinc-refresh
sudo systemctl status boinc-client.service den-plus-boinc-status.timer
sudo journalctl -u den-plus-boinc-status.service -n 40 --no-pager
```

A stopped client is shown as stopped. Failed RPC/telemetry checks are displayed
explicitly rather than retaining a successful snapshot. Unsupported counters
show `Not reported`; a runtime-suspended AMD GPU reports its sleep state.
Only AMD sysfs and installed `nvidia-smi` telemetry are collected.

## Lifecycle and data

If `/etc/systemd/system/den-boinc-gpu-power.service` exists, setup installs a
10-second stop timeout and disables abort/core-dump waits for that helper.
The helper still attempts to restore its saved GPU settings on stop, but a
timeout can interrupt restoration. A kernel-blocked process can outlive the
timeout and may still delay shutdown.

`den-plus start`/`stop` manage BOINC after it has been explicitly enabled.
Backup hooks preserve the previous running state of the client and status
timer. BOINC project/account/task data remain in `/var/lib/boinc`, outside DEN's
`/srv/den` snapshots.

To disable management, set `BOINC_ENABLED=no`, then run:

```bash
sudo den-plus boinc-setup
```

This stops and disables the managed client and status timer and removes the
homepage card. BOINC data, computing preferences and existing GPU power
policies are not deleted.
