#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [[ "${1:-}" == --help ]]; then
    echo 'Usage: sudo bash install.sh [--prepare-only] /path/to/den-plus.env'
    exit 0
fi
PREPARE_ONLY=no
if [[ "${1:-}" == --prepare-only ]]; then PREPARE_ONLY=yes; shift; fi
[[ "$EUID" == 0 && $# == 1 ]] || { echo 'Supply a private settings file and run with sudo.' >&2; exit 1; }
source "$ROOT/lib/core.sh"
source "$ROOT/lib/integration.sh"
[[ -f "$CORE_DIR/lib/core.sh" ]] || { echo 'Install core DEN first.' >&2; exit 1; }
source "$CORE_DIR/lib/core.sh"
require_core
read_settings "$CORE_DIR/.env"
read_plus_settings "$1"
require_plus_core
exec 9>/run/lock/den.lock
flock -n 9 || fail 'Another DEN operation is running.'
[[ ! -e "$PLUS_DIR" ]] || fail 'DEN+ is already installed; run sudo den-plus setup to retry an incomplete installation, or read docs/operations.md for updates.'
check_integration_available
if [[ "$PREPARE_ONLY" != yes ]]; then validate_inbuxa_network; fi
install -d -m 700 "$PLUS_DIR" "$PLUS_DIR/private"
for item in bin lib templates docs config tools; do cp -a "$ROOT/$item" "$PLUS_DIR/"; done
for item in README.md VERSION LICENSE LICENSE-docs install.sh; do install -m 600 "$ROOT/$item" "$PLUS_DIR/$item"; done
install -m 600 "$1" "$PLUS_DIR/.env"
chmod 755 "$PLUS_DIR/bin/den-plus"
ln -sfn "$PLUS_DIR/bin/den-plus" /usr/local/bin/den-plus
flock -u 9
if [[ "$PREPARE_ONLY" == yes ]]; then
    log 'Deployment staged without provisioning/startup. Restore private secrets, then run sudo den-plus setup.'
    exit 0
fi
exec bash "$PLUS_DIR/bin/den-plus" setup
