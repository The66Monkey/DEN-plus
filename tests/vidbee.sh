#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$ROOT/lib/vidbee.sh"
TEMP="$(mktemp -d)"
trap 'rm -rf "$TEMP"' EXIT
PLUS_DIR="$TEMP/plus"
CORE_DIR="$TEMP/core"
mkdir -p "$PLUS_DIR/private" "$CORE_DIR/private"
CALLS="$TEMP/calls"
VIDBEE_ENABLED=yes
QBITTORRENT_VPN_ENABLED=no
RUNNING=$'vidbee-api\nvidbee-web'
PROFILE=no
HEALTH=yes
fail() { printf '%s\n' "$*" >&2; exit 1; }
log() { printf '%s\n' "$*"; }
torrent_vpn_profile_ready() { [[ "$PROFILE" == yes && "$DEPLOY_DIR" == "$CORE_DIR" ]]; }
core_compose() {
    printf 'core %s\n' "$*" >> "$CALLS"
    [[ "$HEALTH" == yes ]]
}
plus_compose() {
    printf 'plus %s vpn=%s\n' "$*" "$QBITTORRENT_VPN_ENABLED" >> "$CALLS"
    if [[ "$*" == 'ps --status running --services' ]]; then printf '%s\n' "$RUNNING"; fi
}

if (RAG_WEB_ENABLED=yes vidbee_vpn_before off) >/dev/null 2>&1; then
    fail 'Allowed the torrent VPN to be disabled while online retrieval requires it.'
fi
[[ ! -e "$CALLS" ]]
vidbee_vpn_before
grep -Fxq 'plus stop --timeout 120 vidbee-web vidbee-api vpn=no' "$CALLS"
QBITTORRENT_VPN_ENABLED=yes
vidbee_vpn_after
[[ -f "$PLUS_DIR/private/vidbee-vpn-resume" ]]
! grep -q '^plus up ' "$CALLS"
PROFILE=yes
HEALTH=no
if vidbee_vpn_after; then fail 'Started VidBee with an unhealthy VPN.'; fi
[[ -f "$PLUS_DIR/private/vidbee-vpn-resume" ]]
HEALTH=yes
vidbee_vpn_after
[[ ! -e "$PLUS_DIR/private/vidbee-vpn-resume" ]]
grep -Fxq 'plus up -d --no-deps --force-recreate --wait --wait-timeout 300 vidbee-api vpn=yes' "$CALLS"
grep -Fxq 'plus up -d --no-deps --force-recreate --wait --wait-timeout 300 vidbee-web vpn=yes' "$CALLS"

: > "$CALLS"
RUNNING=''
vidbee_vpn_before
QBITTORRENT_VPN_ENABLED=no
vidbee_vpn_after
! grep -q '^plus up ' "$CALLS"
[[ ! -e "$PLUS_DIR/private/vidbee-vpn-resume" ]]
: > "$CALLS"
QBITTORRENT_VPN_ENABLED=yes
PROFILE=no
vidbee_start
! grep -q '^plus up ' "$CALLS"
QBITTORRENT_VPN_ENABLED=no
vidbee_start
grep -Fxq 'plus up -d --no-deps --force-recreate --wait --wait-timeout 300 vidbee-api vpn=no' "$CALLS"
printf 'VidBee VPN transition and fail-closed checks passed.\n'
