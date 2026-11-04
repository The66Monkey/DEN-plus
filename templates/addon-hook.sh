#!/usr/bin/env bash
set -euo pipefail
exec bash /srv/den/plus/deployment/bin/den-plus "hook-$1"
