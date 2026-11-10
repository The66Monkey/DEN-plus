#!/usr/bin/env bash
set -euo pipefail
[[ $# == 3 ]] || { echo 'Usage: bash tools/install-workstation-rag.sh SSH_HOST NAMESPACE REPOSITORY' >&2; exit 1; }
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DEST="$HOME/.local/lib/local-light"
CONFIG="$HOME/.config/local-light/profiles.json"
[[ -f "$DEST/worker.py" && -f "$CONFIG" ]] || { echo 'Install/configure local-light first.' >&2; exit 1; }
[[ -f "$HOME/.local/bin/local-light" && ! -L "$HOME/.local/bin/local-light" ]] ||
    { echo 'Expected a regular local-light launcher.' >&2; exit 1; }
[[ "$1" =~ ^[a-zA-Z0-9_.@-]+$ && "$1" != -* && "$2" =~ ^[a-zA-Z0-9][a-zA-Z0-9_.-]*$ ]] ||
    { echo 'Invalid SSH host or namespace.' >&2; exit 1; }
REPOSITORY="$(git -C "$3" rev-parse --show-toplevel)"
STAMP="$(date -u +%Y%m%dT%H%M%SZ)"
install -m 600 "$CONFIG" "$CONFIG.before-rag-$STAMP"
install -m 700 "$HOME/.local/bin/local-light" "$HOME/.local/bin/local-light.before-rag-$STAMP"
install -m 600 "$ROOT/tools/rag-client.py" "$ROOT/tools/local-light-rag.py" "$DEST/"
CANDIDATE="$(mktemp)"
trap 'rm -f "$CANDIDATE"' EXIT
jq --arg host "$1" --arg namespace "$2" --arg repository "$REPOSITORY" \
    '.prompt_character_limit //= 8000 | .rag.enabled=true | .rag.host=$host |
     .rag.repositories[$repository]=$namespace' "$CONFIG" > "$CANDIDATE"
install -m 600 "$CANDIDATE" "$CONFIG"
printf '#!/usr/bin/env bash\nset -euo pipefail\nexec python3 "%s/local-light-rag.py" "$@"\n' "$DEST" > "$CANDIDATE"
install -m 700 "$CANDIDATE" "$HOME/.local/bin/local-light"
printf 'Retrieval enabled for %s (%s). Other directories require --namespace or --no-rag.\n' "$REPOSITORY" "$2"
