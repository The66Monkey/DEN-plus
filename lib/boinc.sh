#!/usr/bin/env bash

boinc_owned() {
    local marker="$PLUS_DIR/private/boinc-owner"
    [[ -e "$marker" || -L "$marker" ]] || return 1
    [[ -f "$marker" && ! -L "$marker" && "$(cat "$marker")" == "$PLUS_DIR" ]] ||
        fail 'BOINC management belongs to another deployment or has an invalid ownership marker.'
}

boinc_refresh_wait_for_lock() {
    local result=0
    flock -w 21600 -E 75 9 || result=$?
    case "$result" in
        0) ;;
        75) fail 'Timed out waiting for another DEN/DEN+ operation.' ;;
        *) fail "Could not acquire the DEN/DEN+ lock (flock exit $result)." ;;
    esac
}

boinc_gpu_shutdown_prepare() {
    local unit_dir="${1:-/etc/systemd/system}" dropin
    [[ -f "$unit_dir/den-boinc-gpu-power.service" && ! -L "$unit_dir/den-boinc-gpu-power.service" ]] || return 0
    dropin="$unit_dir/den-boinc-gpu-power.service.d"
    [[ ! -L "$dropin" && ! -L "$dropin/den-plus-shutdown.conf" ]] ||
        fail 'BOINC GPU shutdown drop-in cannot be a symlink.'
    install -d -m 755 "$dropin" || return 1
    install -m 644 "$PLUS_DIR/templates/systemd/den-boinc-gpu-shutdown.conf" \
        "$dropin/den-plus-shutdown.conf" || return 1
    restorecon "$dropin/den-plus-shutdown.conf"
}

boinc_prepare() {
    if [[ "${BOINC_ENABLED:-no}" != yes ]]; then
        if boinc_owned; then
            systemctl disable --now den-plus-boinc-status.timer boinc-client.service || return 1
            systemctl stop den-plus-boinc-status.service || return 1
            [[ ! -L "$CORE_DIR/home/boinc" ]] || fail 'BOINC homepage directory cannot be a symlink.'
            rm -f -- "$CORE_DIR/home/boinc/index.html" || return 1
        fi
        return 0
    fi
    local file
    if ! boinc_owned; then
        for file in /etc/systemd/system/den-plus-boinc-status.{service,timer}; do
            [[ ! -e "$file" && ! -L "$file" ]] || fail 'Existing BOINC status units need explicit adoption.'
        done
    fi
    if ! rpm -q boinc-client >/dev/null 2>&1; then
        dnf install -y boinc-client || return 1
    fi
    install -d -m 755 /etc/systemd/system/boinc-client.service.d || return 1
    file=/etc/systemd/system/boinc-client.service.d/den-plus.conf
    [[ ! -L "$file" ]] || fail 'BOINC drop-in cannot be a symlink.'
    if ! boinc_owned; then
        [[ ! -e "$file" ]] || fail 'Existing DEN+ BOINC drop-in needs explicit adoption.'
    fi
    {
        printf '[Service]\nSupplementaryGroups=render video\n'
        if [[ -n "${BOINC_RUSTICL_ENABLE:-}" ]]; then
            printf 'Environment=RUSTICL_ENABLE=%s\n' "$BOINC_RUSTICL_ENABLE"
        fi
    } > "$file" || return 1
    chmod 644 "$file" || return 1
    install -m 644 "$PLUS_DIR/templates/systemd/den-plus-boinc-status."{service,timer} \
        /etc/systemd/system/ || return 1
    boinc_gpu_shutdown_prepare || return 1
    printf '%s\n' "$PLUS_DIR" > "$PLUS_DIR/private/boinc-owner" || return 1
    restorecon "$file" /etc/systemd/system/den-plus-boinc-status.{service,timer} || return 1
    restorecon "$PLUS_DIR/bin/den-plus" "$PLUS_DIR/lib/boinc.sh" \
        "$PLUS_DIR/templates/boinc-status."{py,html} || return 1
    systemctl daemon-reload
}

boinc_start() {
    [[ "${BOINC_ENABLED:-no}" == yes ]] || return 0
    boinc_owned || fail 'Run sudo den-plus boinc-setup before starting BOINC.'
    systemctl enable --now boinc-client.service den-plus-boinc-status.timer
}

boinc_stop() {
    boinc_owned || return 0
    systemctl stop den-plus-boinc-status.timer den-plus-boinc-status.service boinc-client.service
}

boinc_refresh() {
    [[ "${BOINC_ENABLED:-no}" == yes ]] || fail 'BOINC management is disabled.'
    local result=0
    install -d -m 700 "$DATA_DIR/cache/addons" || return 1
    [[ ! -L "$CORE_DIR/home/boinc" ]] || fail 'BOINC homepage directory cannot be a symlink.'
    install -d -m 755 "$CORE_DIR/home/boinc" || return 1
    python3 "$PLUS_DIR/templates/boinc-status.py" \
        --output "$DATA_DIR/cache/addons/den-plus-boinc-status.json" \
        --page "$CORE_DIR/home/boinc/index.html" || result=$?
    write_homepage_integration || return 1
    chcon --reference="$CORE_DIR/home" "$CORE_DIR/home/boinc" || return 1
    chcon --reference="$CORE_DIR/home/index.html" "$CORE_DIR/home/boinc/index.html" || return 1
    return "$result"
}

boinc_setup() {
    boinc_prepare || return 1
    if [[ "${BOINC_ENABLED:-no}" == yes ]]; then
        boinc_start || return 1
        log 'BOINC enabled. Existing projects, computing preferences and GPU power policy are unchanged.'
        log 'The homepage status timer will collect its first snapshot shortly.'
    fi
    write_homepage_integration
}
