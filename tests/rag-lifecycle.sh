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
rag_start
[[ "$(wc -l < "$CALLS")" == 1 ]]
RAG_WEB_ENABLED=yes
: > "$CALLS"
rag_start
[[ "$(wc -l < "$CALLS")" == 3 ]]
[[ "$(sed -n '2p' "$CALLS")" == 'up -d --wait --wait-timeout 300 rag-vpn' ]]
[[ "$(sed -n '3p' "$CALLS")" == 'up -d --no-deps --force-recreate --wait --wait-timeout 300 rag-search rag-web' ]]
printf 'Retrieval starts independently and recreates VPN namespace dependents.\n'
