#!/usr/bin/env bash
# shellcheck disable=SC2034,SC1090
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TEMP="$(mktemp -d)"
trap 'rm -rf "$TEMP"' EXIT
CALLS="$TEMP/calls"
STATE="$TEMP/status.json"
NAS_SERVER=192.168.50.25
NAS_SHARE=media
MOUNT='mnt-den\x2dnas-media.mount'
FAIL_MOUNT=no
FAIL_READ=no
ACTUAL_SOURCE=//192.168.50.25/media
OPTIONS=ro,nosuid,nodev,noexec
source <(sed -n '/^nas_probe()/,/^}$/p' "$ROOT/templates/nas-check.sh")
source <(sed -n '/^nas_verify()/,/^}$/p' "$ROOT/templates/nas-check.sh")
systemctl() { printf 'systemctl %s\n' "$*" >> "$CALLS"; [[ "$FAIL_MOUNT" == no ]]; }
findmnt() { printf '%s %s\n' "$ACTUAL_SOURCE" "$OPTIONS"; }
timeout() { printf 'read\n' >> "$CALLS"; [[ "$FAIL_READ" == no ]]; }
install() { :; }
sleep() { printf 'sleep %s\n' "$*" >> "$CALLS"; }
nas_verify >/dev/null
jq -e '.status == "ok"' "$STATE" >/dev/null
[[ "$(stat -c %a "$STATE")" == 600 ]]
FAIL_MOUNT=yes
: > "$CALLS"
if nas_verify >/dev/null 2>&1; then exit 1; fi
[[ "$(grep -c '^systemctl start' "$CALLS")" == 3 ]]
[[ "$(grep -c '^sleep 5$' "$CALLS")" == 2 ]]
jq -e '.status == "unavailable"' "$STATE" >/dev/null
FAIL_MOUNT=no
FAIL_READ=yes
if nas_verify >/dev/null 2>&1; then exit 1; fi
FAIL_READ=no
ACTUAL_SOURCE=//192.168.50.25/wrong
if nas_verify >/dev/null 2>&1; then exit 1; fi
ACTUAL_SOURCE=//192.168.50.25/media
OPTIONS=rw,nosuid
if nas_verify >/dev/null 2>&1; then exit 1; fi
source "$ROOT/lib/nas.sh"
fail() { printf '%s\n' "$*" >&2; exit 1; }
NAS_ENABLED=no
nas_prepare
nas_start
nas_stop
NAS_ENABLED=yes
: > "$CALLS"
nas_start
nas_stop
! grep -E '(restart|stop .*\.mount|umount)' "$CALLS"
grep -Fxq 'systemctl stop den-plus-nas-check.timer den-plus-nas-check.service' "$CALLS"
PLUS_DIR="$TEMP/plus"
mkdir -p "$PLUS_DIR/private"
printf 'username=test\npassword=test\n' > "$PLUS_DIR/private/nas.credentials"
chmod 644 "$PLUS_DIR/private/nas.credentials"
if (nas_prepare) >"$TEMP/error" 2>&1; then exit 1; fi
grep -Eq 'must be (owned by root|private)' "$TEMP/error"
! grep -q password "$TEMP/error"
chmod 600 "$PLUS_DIR/private/nas.credentials"
stat() {
    if [[ "$*" == "-c %u $PLUS_DIR/private/nas.credentials" ]]; then
        printf '0\n'
    else
        command stat "$@"
    fi
}
awk() { return 0; }
if (nas_prepare) >"$TEMP/error" 2>&1; then exit 1; fi
grep -Fq 'requires explicit migration' "$TEMP/error"
[[ ! -f "$PLUS_DIR/private/nas-owner" ]]
unset -f awk stat
grep -Fq 'vers=3.1.1,sec=ntlmssp,ro' "$ROOT/templates/systemd/den-plus-nas.mount"
grep -Fq 'nosuid,nodev,noexec' "$ROOT/templates/systemd/den-plus-nas.mount"
grep -Fxq 'TimeoutSec=20' "$ROOT/templates/systemd/den-plus-nas.mount"
! sed -n '/^nas_prepare()/,/^}$/p' "$ROOT/lib/nas.sh" | grep -q 'systemctl stop'
grep -Fq 'findmnt -C -rn' "$ROOT/lib/nas.sh"
printf 'NAS bounded retry, actual source/readonly/readability, private credentials and non-unmount checks passed.\n'
