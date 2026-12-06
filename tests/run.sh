#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
for script in bin/den-plus install.sh lib/*.sh templates/*.sh tools/*.sh tests/*.sh; do bash -n "$script"; done
shellcheck --severity=warning -x -P "$ROOT" bin/den-plus install.sh lib/*.sh templates/*.sh tools/*.sh tests/*.sh
bash tests/integration.sh
bash tests/inbuxa-edge.sh
bash tests/backup.sh
bash tests/nas.sh
bash tests/boinc.sh
bash tests/rag-lifecycle.sh
bash tests/vidbee.sh
bash tests/compose.sh
bash tests/import-models.sh
python3 tests/audiobooks.py
python3 -B tests/rag.py
python3 -B tests/continue.py
python3 -B tests/ai-router.py
python3 -B tests/boinc.py
python3 -B tests/mail-network.py
bash bin/den-plus --help >/dev/null
bash install.sh --help >/dev/null
printf 'All DEN+ local checks passed. No live services were changed.\n'
