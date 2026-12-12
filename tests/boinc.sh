#!/usr/bin/env bash
# shellcheck disable=SC2034
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$ROOT/lib/boinc.sh"
TEMP="$(mktemp -d)"
trap 'rm -rf "$TEMP"' EXIT
PLUS_DIR="$TEMP/plus"
CORE_DIR="$TEMP/core"
CALLS="$TEMP/calls"
mkdir -p "$PLUS_DIR/private" "$CORE_DIR/home/boinc"
fail() { printf '%s\n' "$*" >&2; exit 1; }
systemctl() { printf '%s\n' "$*" >> "$CALLS"; }

(
    exec 8>"$TEMP/den.lock"
    flock -x 8
    (
        exec 8>&-
        exec 9>"$TEMP/den.lock"
        touch "$TEMP/waiting"
        boinc_refresh_wait_for_lock
        touch "$TEMP/acquired"
    ) &
    waiter=$!
    for _ in {1..100}; do
        [[ ! -e "$TEMP/waiting" ]] || break
        sleep 0.01
    done
    sleep 0.05
    [[ -e "$TEMP/waiting" && ! -e "$TEMP/acquired" ]] ||
        fail 'BOINC refresh did not wait for the DEN lock.'
    flock -u 8
    wait "$waiter"
    [[ -e "$TEMP/acquired" ]] || fail 'BOINC refresh did not acquire the released lock.'
)
(
    flock() { return 75; }
    if (boinc_refresh_wait_for_lock) >"$TEMP/error" 2>&1; then
        fail 'BOINC refresh ignored a lock timeout.'
    fi
    grep -Fq 'Timed out waiting' "$TEMP/error"
    flock() { return 1; }
    if (boinc_refresh_wait_for_lock) >"$TEMP/error" 2>&1; then
        fail 'BOINC refresh ignored a lock error.'
    fi
    grep -Fq 'flock exit 1' "$TEMP/error"
)

(
    PLUS_DIR="$ROOT"
    unit_dir="$TEMP/systemd"
    mkdir -p "$unit_dir"
    restorecon() { :; }
    boinc_gpu_shutdown_prepare "$unit_dir"
    [[ ! -e "$unit_dir/den-boinc-gpu-power.service.d" ]]
    touch "$unit_dir/den-boinc-gpu-power.service"
    boinc_gpu_shutdown_prepare "$unit_dir"
    cmp "$ROOT/templates/systemd/den-boinc-gpu-shutdown.conf" \
        "$unit_dir/den-boinc-gpu-power.service.d/den-plus-shutdown.conf"
    rm "$unit_dir/den-boinc-gpu-power.service.d/den-plus-shutdown.conf"
    ln -s "$TEMP/other" "$unit_dir/den-boinc-gpu-power.service.d/den-plus-shutdown.conf"
    if (boinc_gpu_shutdown_prepare "$unit_dir") >"$TEMP/error" 2>&1; then
        fail 'Accepted symlinked BOINC GPU shutdown drop-in.'
    fi
)

BOINC_ENABLED=no
boinc_prepare
boinc_start
boinc_stop
[[ ! -e "$CALLS" ]] || fail 'Disabled unmanaged BOINC changed host services.'
BOINC_ENABLED=yes
if (boinc_start) >"$TEMP/error" 2>&1; then fail 'Started BOINC without explicit setup.'; fi
grep -Fq boinc-setup "$TEMP/error"
printf '%s\n' "$PLUS_DIR" > "$PLUS_DIR/private/boinc-owner"
boinc_start
grep -Fxq 'enable --now boinc-client.service den-plus-boinc-status.timer' "$CALLS"
boinc_stop
grep -Fxq 'stop den-plus-boinc-status.timer den-plus-boinc-status.service boinc-client.service' "$CALLS"
BOINC_ENABLED=no
printf 'generated status\n' > "$CORE_DIR/home/boinc/index.html"
boinc_prepare
grep -Fxq 'disable --now den-plus-boinc-status.timer boinc-client.service' "$CALLS"
[[ ! -e "$CORE_DIR/home/boinc/index.html" ]]
printf 'another deployment\n' > "$PLUS_DIR/private/boinc-owner"
if (boinc_stop) >"$TEMP/error" 2>&1; then fail 'Accepted another deployment ownership marker.'; fi
grep -Fq 'another deployment' "$TEMP/error"
(
    umask 077
    BOINC_ENABLED=yes
    DATA_DIR="$TEMP/fresh-data"
    CORE_DIR="$TEMP/fresh-core"
    mkdir -p "$CORE_DIR/home"
    python3() {
        local output page
        while [[ $# -gt 0 ]]; do
            case "$1" in
                --output) output="$2"; shift ;;
                --page) page="$2"; shift ;;
            esac
            shift
        done
        mkdir -p "$(dirname "$page")"
        printf 'status page\n' > "$page"
        chmod 644 "$page"
        printf '{"summary":"Running"}\n' > "$output"
    }
    write_homepage_integration() { printf 'home\n' > "$CORE_DIR/home/index.html"; }
    chcon() { :; }
    boinc_refresh
    [[ "$(stat -c %a "$CORE_DIR/home/boinc")" == 755 ]] ||
        fail 'Root-private umask made the status page inaccessible to the homepage container.'
    [[ "$(stat -c %a "$CORE_DIR/home/boinc/index.html")" == 644 ]]
    [[ "$(stat -c %a "$DATA_DIR/cache/addons")" == 700 ]]
)
printf 'BOINC explicit ownership, disabled no-op and service lifecycle checks passed.\n'
