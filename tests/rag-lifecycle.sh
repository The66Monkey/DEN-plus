#!/usr/bin/env bash
# shellcheck disable=SC2034
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$ROOT/lib/rag.sh"
CALLS="$(mktemp)"
TEMP="$(mktemp -d)"
trap 'rm -f "$CALLS"; rm -rf "$TEMP"' EXIT
DATA_DIR="$TEMP/data"
PLUS_DIR="$TEMP/plus"
mkdir -p "$PLUS_DIR/private"
fail() { printf '%s\n' "$*" >&2; exit 1; }
RAG_ENABLED=yes
RAG_WEB_ENABLED=no
rag_prepare
cp "$PLUS_DIR/private/rag.env" "$TEMP/original.env"
rag_prepare
cmp "$PLUS_DIR/private/rag.env" "$TEMP/original.env"
[[ "$(stat -c %a "$PLUS_DIR/private/rag.env")" == 600 ]]
! grep -q POSTGRES_PASSWORD "$PLUS_DIR/private/rag-web.env"
! grep -q RAG_API_TOKEN "$PLUS_DIR/private/rag-db.env"
plus_compose() { printf '%s\n' "$*" >> "$CALLS"; }
CORE_RUNNING=''
core_compose() {
    printf 'core:%s\n' "$*" >> "$CALLS"
    if [[ "$*" == 'ps --status running --services' ]]; then printf '%s\n' "$CORE_RUNNING"; fi
}
rag_start
[[ "$(wc -l < "$CALLS")" == 2 ]]
RAG_WEB_ENABLED=yes
: > "$CALLS"
rag_start
[[ "$(wc -l < "$CALLS")" == 4 ]]
[[ "$(sed -n '3p' "$CALLS")" == 'core:exec -T torrent-vpn /gluetun-entrypoint healthcheck' ]]
[[ "$(sed -n '4p' "$CALLS")" == 'up -d --no-deps --force-recreate --wait --wait-timeout 300 rag-search rag-web' ]]
CORE_RUNNING=qbittorrent
: > "$CALLS"
rag_configure_egress
grep -Fxq 'core:up -d --no-deps --force-recreate --wait --wait-timeout 300 qbittorrent' "$CALLS"
CORE_RUNNING=''
: > "$CALLS"
rag_configure_egress
grep -Fxq 'core:create --no-deps --force-recreate qbittorrent' "$CALLS"
! grep -Fq 'core:up -d --no-deps --force-recreate --wait --wait-timeout 300 qbittorrent' "$CALLS"
printf 'Retrieval starts independently and recreates VPN namespace dependents.\n'
