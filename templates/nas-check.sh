#!/usr/bin/env bash
set -euo pipefail
source /etc/den-plus/nas.env
MOUNT='mnt-den\x2dnas-media.mount'
STATE=/srv/den/cache/addons/den-plus-nas-status.json

nas_probe() {
    systemctl start "$MOUNT" || return 1
    # Inspect the actual mounted filesystem, not an empty local mountpoint.
    findmnt -C -rn -t cifs -M /mnt/den-nas/media -o SOURCE,OPTIONS |
        awk -v source="//$NAS_SERVER/$NAS_SHARE" \
            '$1 == source && ("," $2 ",") ~ /,ro,/ {found=1} END {exit !found}' || return 1
    timeout --kill-after=2s 10s python3 -c \
        'import os; entries=os.scandir("/mnt/den-nas/media"); next(entries,None); entries.close()'
}

nas_verify() {
    local attempt candidate
    install -d -m 700 /srv/den/cache/addons || return 1
    for attempt in 1 2 3; do
        if nas_probe; then
            candidate="$(mktemp "${STATE}.XXXXXX")" || return 1
            jq -n --arg time "$(date -u +%FT%TZ)" '{status:"ok",checked_at:$time}' > "$candidate" ||
                { rm -f "$candidate"; return 1; }
            mv "$candidate" "$STATE" || return 1
            printf 'DEN+: optional NAS mounted read-only and readable.\n'
            return 0
        fi
        printf 'DEN+: NAS attempt %s/3 failed; core services remain available.\n' "$attempt" >&2
        if [[ "$attempt" != 3 ]]; then sleep 5; fi
    done
    candidate="$(mktemp "${STATE}.XXXXXX")" || return 1
    jq -n --arg time "$(date -u +%FT%TZ)" \
        '{status:"unavailable",checked_at:$time,error:"SMB mount/read failed; inspect den-plus-nas-check.service"}' > "$candidate" ||
        { rm -f "$candidate"; return 1; }
    mv "$candidate" "$STATE" || return 1
    printf 'DEN+: NAS unavailable; periodic retry remains enabled. Never disable SMB authentication to recover it.\n' >&2
    return 1
}

exec 8>/run/lock/den-plus-nas.lock
flock -n 8 || { echo 'DEN+: another NAS check is running.' >&2; exit 1; }
nas_verify
