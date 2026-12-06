#!/usr/bin/env bash
# shellcheck disable=SC2034
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$ROOT/lib/integration.sh"
TEMP="$(mktemp -d)"
trap 'rm -rf "$TEMP"' EXIT
DATA_DIR="$TEMP/data"
CALLS="$TEMP/calls"
STATE="$DATA_DIR/cache/addons/den-plus-backup-state"
AI_ENABLED=yes
AUDIOBOOKS_ENABLED=yes
fail() { printf '%s\n' "$*" >&2; exit 1; }
WORKER=inactive
OLLAMA=active
WEBUI=openwebui
FAIL_STOP=no
FAIL_RESUME=no
BOINC_STATE=active
BOINC_TIMER_STATE=active
systemctl() {
    printf 'systemctl:%s\n' "$*" >> "$CALLS"
    case "$*" in
        'is-active den-audiobooks.timer') echo active ;;
        'is-active den-plus-nas-check.timer') echo active ;;
        'is-active boinc-client.service') echo "$BOINC_STATE"; [[ "$BOINC_STATE" == active ]] ;;
        'is-active den-plus-boinc-status.timer') echo "$BOINC_TIMER_STATE"; [[ "$BOINC_TIMER_STATE" == active ]] ;;
        'is-active den-audiobooks.service') echo "$WORKER"; [[ "$WORKER" == active ]] ;;
        'is-active den-ai-ollama.service') echo "$OLLAMA"; [[ "$OLLAMA" == active ]] ;;
        'is-active den-ai-router.service') echo "$OLLAMA"; [[ "$OLLAMA" == active ]] ;;
        'start den-ai-ollama.service') [[ "$FAIL_RESUME" == no ]] ;;
        'start den-ai-router.service') [[ "$FAIL_RESUME" == no ]] ;;
        *) return 0 ;;
    esac
}
plus_compose() {
    printf 'compose:%s\n' "$*" >> "$CALLS"
    case "$*" in 'ps --status running --services') printf '%s\n' "$WEBUI" ;; esac
}
plus_stop() { printf 'stop\n' >> "$CALLS"; [[ "$FAIL_STOP" == no ]]; }
before_backup
[[ -f "$STATE" ]]
grep -Fxq den-ai-ollama.service "$STATE"
grep -Fxq den-ai-router.service "$STATE"
! grep -Fxq den-audiobooks.service "$STATE"
if (before_backup) >/dev/null 2>&1; then fail 'Accepted unresolved backup state.'; fi
after_backup
[[ ! -e "$STATE" ]]
grep -Fxq 'compose:start --wait --wait-timeout 900 openwebui' "$CALLS"
! grep -Fxq 'systemctl:start --no-block den-audiobooks.service' "$CALLS"
OLLAMA=inactive
WEBUI=''
WORKER=active
: > "$CALLS"
FAIL_STOP=yes
if before_backup; then fail 'Pause failure returned success.'; fi
after_backup
grep -Fxq 'systemctl:start --no-block den-audiobooks.service' "$CALLS"
! grep -Fxq 'systemctl:start den-ai-ollama.service' "$CALLS"
! grep -Fxq 'systemctl:start den-ai-router.service' "$CALLS"
! grep -Fq 'compose:start' "$CALLS"
FAIL_STOP=no
OLLAMA=active
before_backup
FAIL_RESUME=yes
if after_backup; then fail 'Resume failure returned success.'; fi
[[ -f "$STATE" ]]
FAIL_RESUME=no
after_backup
RAG_ENABLED=yes
WEBUI=$'rag-db\nrag\nrag-web\nrag-search'
before_backup
after_backup
for service in rag-db rag; do
    grep -Fxq "compose:start --wait --wait-timeout 900 $service" "$CALLS"
done
for service in rag-search rag-web; do
    grep -Fxq "compose:up -d --no-deps --force-recreate --wait --wait-timeout 300 $service" "$CALLS"
done
VIDBEE_ENABLED=yes
WEBUI=$'vidbee-api\nvidbee-web'
: > "$CALLS"
before_backup
after_backup
for service in vidbee-api vidbee-web; do
    grep -Fxq "compose:up -d --no-deps --force-recreate --wait --wait-timeout 300 $service" "$CALLS"
done
NAS_ENABLED=yes
WORKER=inactive
: > "$CALLS"
before_backup
grep -Fxq den-plus-nas-check.timer "$STATE"
after_backup
grep -Fxq 'systemctl:start den-plus-nas-check.timer' "$CALLS"
[[ ! -e "$STATE" ]]
BOINC_ENABLED=yes
before_backup
grep -Fxq boinc-client.service "$STATE"
grep -Fxq den-plus-boinc-status.timer "$STATE"
after_backup
grep -Fxq 'systemctl:start boinc-client.service' "$CALLS"
grep -Fxq 'systemctl:start den-plus-boinc-status.timer' "$CALLS"
[[ ! -e "$STATE" ]]
BOINC_STATE=inactive
BOINC_TIMER_STATE=inactive
: > "$CALLS"
before_backup
after_backup
! grep -Fxq 'systemctl:start boinc-client.service' "$CALLS"
! grep -Fxq 'systemctl:start den-plus-boinc-status.timer' "$CALLS"
printf 'DEN+ prior-state restoration, failed pause/resume and stale-state checks passed.\n'
