#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TEMP="$(mktemp -d)"
trap 'rm -rf "$TEMP"' EXIT
mkdir -p "$TEMP/bin" "$TEMP/models/nested"
export MODEL_CALLS="$TEMP/calls"
cat > "$TEMP/bin/ollama" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$*" >> "$MODEL_CALLS"
case "$1" in
    list) ;;
    create)
        cat "$4" >> "$MODEL_CALLS"
        [[ "${FAIL_IMPORT:-no}" == no ]] ;;
    *) exit 1 ;;
esac
EOF
chmod 755 "$TEMP/bin/ollama"
export PATH="$TEMP/bin:$PATH"
touch "$TEMP/models/Qwen-Model-Q4.gguf" "$TEMP/models/mmproj-model.gguf" "$TEMP/models/nested/ignored.gguf"
bash "$ROOT/tools/import-local-models.sh" "$TEMP/models" >/dev/null
grep -Fq 'create qwen-model-q4:latest -f' "$MODEL_CALLS"
grep -Fxq "FROM \"$TEMP/models/Qwen-Model-Q4.gguf\"" "$MODEL_CALLS"
[[ "$(grep -c '^create ' "$MODEL_CALLS")" == 1 ]]
if FAIL_IMPORT=yes bash "$ROOT/tools/import-local-models.sh" "$TEMP/models" >/dev/null 2>&1; then
    echo 'Failed Ollama import returned success.' >&2; exit 1
fi
touch "$TEMP/models/bad model.gguf"
if bash "$ROOT/tools/import-local-models.sh" "$TEMP/models" >"$TEMP/error" 2>&1; then
    echo 'Accepted whitespace in model name.' >&2; exit 1
fi
grep -Fq 'Rename this file' "$TEMP/error"
printf 'Workstation GGUF imports, projector/subfolder skips and explicit failures passed.\n'
