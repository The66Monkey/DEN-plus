#!/usr/bin/env bash

nas_prepare() {
    [[ "${NAS_ENABLED:-no}" == yes ]] || return 0
    local secrets="$PLUS_DIR/private/nas.credentials" marker="$PLUS_DIR/private/nas-owner"
    local directory mount='mnt-den\x2dnas-media' candidate file actual_source
    [[ -f "$secrets" && ! -L "$secrets" ]] || fail 'Stage private/nas.credentials before NAS setup.'
    [[ "$(stat -c %u "$secrets")" == 0 ]] || fail 'NAS credentials must be owned by root.'
    (( (8#$(stat -c %a "$secrets") & 077) == 0 )) || fail 'NAS credentials must be private (mode 600).'
    [[ "$(stat -c %s "$secrets")" -le 4096 ]] || fail 'NAS credentials file is too large.'
    grep -Eq '^username=.+$' "$secrets" && grep -Eq '^password=.+$' "$secrets" ||
        fail 'NAS credentials require username and password lines.'
    [[ ! -L "$marker" ]] || fail 'NAS ownership marker cannot be a symlink.'
    if [[ ! -e "$marker" ]]; then
        if awk '$1 !~ /^#/ && $2 == "/mnt/den-nas/media" {found=1} END {exit !found}' /etc/fstab; then
            fail 'Existing NAS fstab entry requires explicit migration; DEN+ will not overwrite it.'
        fi
        for file in "/etc/systemd/system/$mount.mount" "/etc/systemd/system/$mount.automount"; do
            [[ ! -e "$file" && ! -L "$file" ]] || fail 'Existing NAS units require explicit migration.'
        done
        if findmnt -C -rn -t cifs -M /mnt/den-nas/media >/dev/null; then
            fail 'Existing NAS mount requires explicit adoption; stop its old management first.'
        fi
        printf '%s\n' "$PLUS_DIR" > "$marker" || return 1
    fi
    [[ "$(cat "$marker")" == "$PLUS_DIR" ]] || fail 'NAS management belongs to another deployment.'
    actual_source="$(findmnt -C -rn -t cifs -M /mnt/den-nas/media -o SOURCE)" ||
        [[ -z "$actual_source" ]] || return 1
    [[ -z "$actual_source" || "$actual_source" == "//$NAS_SERVER/$NAS_SHARE" ]] ||
        fail 'NAS source changed while mounted; pause consumers and explicitly stop the old mount first.'
    if ! command -v mount.cifs >/dev/null; then dnf install -y cifs-utils || return 1; fi
    for directory in /mnt/den-nas /etc/den-plus; do
        [[ ! -L "$directory" ]] || fail 'NAS paths cannot be symlinks.'
        install -d -m 755 "$directory" || return 1
    done
    if ! findmnt -C -rn -M /mnt/den-nas/media >/dev/null; then
        [[ ! -L /mnt/den-nas/media ]] || fail 'NAS mountpoint cannot be a symlink.'
        install -d -m 755 /mnt/den-nas/media || return 1
    fi
    install -C -m 600 "$secrets" /etc/den-plus/nas.credentials || return 1
    restorecon /etc/den-plus/nas.credentials || return 1
    candidate="$(mktemp)" || return 1
    sed -e "s/@NAS_SERVER@/$NAS_SERVER/g" -e "s/@NAS_SHARE@/$NAS_SHARE/g" \
        -e "s/@NAS_UID@/$NAS_UID/g" -e "s/@NAS_GID@/$NAS_GID/g" \
        "$PLUS_DIR/templates/systemd/den-plus-nas.mount" > "$candidate" ||
        { rm -f "$candidate"; return 1; }
    install -m 644 "$candidate" "/etc/systemd/system/$mount.mount" ||
        { rm -f "$candidate"; return 1; }
    rm -f "$candidate"
    install -m 644 "$PLUS_DIR/templates/systemd/den-plus-nas.automount" \
        "/etc/systemd/system/$mount.automount" || return 1
    install -m 644 "$PLUS_DIR/templates/systemd/den-plus-nas-check."{service,timer} /etc/systemd/system/ || return 1
    install -d -m 755 /usr/local/libexec || return 1
    install -C -m 755 "$PLUS_DIR/templates/nas-check.sh" /usr/local/libexec/den-plus-nas-check || return 1
    restorecon /usr/local/libexec/den-plus-nas-check || return 1
    candidate="$(mktemp)" || return 1
    printf 'NAS_SERVER=%s\nNAS_SHARE=%s\n' "$NAS_SERVER" "$NAS_SHARE" > "$candidate" ||
        { rm -f "$candidate"; return 1; }
    install -C -m 600 "$candidate" /etc/den-plus/nas.env ||
        { rm -f "$candidate"; return 1; }
    rm -f "$candidate"
    restorecon /etc/den-plus/nas.env || return 1
    systemctl daemon-reload
}

nas_start() {
    [[ "${NAS_ENABLED:-no}" == yes ]] || return 0
    systemctl enable --now 'mnt-den\x2dnas-media.automount' den-plus-nas-check.timer
}

nas_stop() {
    [[ "${NAS_ENABLED:-no}" == yes ]] || return 0
    # Consumers may still use the read-only mount; stop probes, never force-unmount.
    systemctl stop den-plus-nas-check.timer den-plus-nas-check.service
}

nas_status() {
    [[ "${NAS_ENABLED:-no}" == yes ]] || fail 'NAS management is disabled.'
    systemctl status 'mnt-den\x2dnas-media.automount' --no-pager || return 1
    if [[ -f "$DATA_DIR/cache/addons/den-plus-nas-status.json" ]]; then
        jq . "$DATA_DIR/cache/addons/den-plus-nas-status.json" || return 1
        jq -e '.status == "ok"' "$DATA_DIR/cache/addons/den-plus-nas-status.json" >/dev/null ||
            fail 'NAS is unavailable; inspect den-plus-nas-check.service.'
    else
        fail 'NAS has not been checked yet; run sudo den-plus nas-check.'
    fi
}

nas_setup() {
    if [[ "${NAS_ENABLED:-no}" == yes ]]; then
        if [[ -f /etc/systemd/system/den-plus-nas-check.service ]]; then
            systemctl stop den-plus-nas-check.timer den-plus-nas-check.service || return 1
        fi
        nas_prepare || return 1
        nas_start
    elif [[ -f "$PLUS_DIR/private/nas-owner" ]]; then
        [[ ! -L "$PLUS_DIR/private/nas-owner" && "$(cat "$PLUS_DIR/private/nas-owner")" == "$PLUS_DIR" ]] ||
            fail 'NAS management belongs to another deployment.'
        systemctl disable --now den-plus-nas-check.timer || return 1
        systemctl stop den-plus-nas-check.service || return 1
        systemctl disable 'mnt-den\x2dnas-media.automount' || return 1
        log 'NAS probes/boot management disabled. Existing read-only mounts stay available until explicitly stopped.'
    fi
}
