#!/usr/bin/env bash
# shellcheck disable=SC2034
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$ROOT/lib/core.sh"
TEMP="$(mktemp -d)"
trap 'rm -rf "$TEMP"' EXIT
PLUS_DIR="$TEMP/plus"
CORE_DIR="$TEMP/core"
mkdir -p "$PLUS_DIR/private" "$CORE_DIR"
cp -a "$ROOT/templates" "$PLUS_DIR/"
cp "$ROOT/config/example.env" "$PLUS_DIR/.env"
printf 'DOMAIN=home.example.net\nEMAIL=admin@example.net\n' > "$CORE_DIR/.env"
printf 'WEBUI_SECRET_KEY=test-only\nWEBUI_ADMIN_EMAIL=admin@example.net\nWEBUI_ADMIN_PASSWORD=test-only\n' > "$PLUS_DIR/private/ai-webui.env"
plus_compose config --format json > "$TEMP/local.json"
jq -e '.name == "den-plus" and (.services | keys == ["openwebui"]) and
    .services.openwebui.network_mode == "host" and .services.openwebui.ports == null and
    .services.openwebui.environment.HOST == "172.30.44.1" and
    .services.openwebui.environment.PORT == "28413" and
    .services.openwebui.environment.OLLAMA_BASE_URLS == "http://127.0.0.1:11435" and
    .services.openwebui.environment.ENABLE_OPENAI_API == "false" and
    (.services.openwebui.image | test("@sha256:[a-f0-9]{64}$")) and
    .services.openwebui.healthcheck != null' "$TEMP/local.json" >/dev/null
printf '\nAI_REMOTE_OLLAMA_URL=http://127.0.0.1:11434\n' >> "$PLUS_DIR/.env"
plus_compose config --format json > "$TEMP/remote.json"
jq -e '.services.openwebui.environment.OLLAMA_BASE_URLS == "http://127.0.0.1:11435;http://127.0.0.1:11434"' "$TEMP/remote.json" >/dev/null
printf 'DEN+ independent Compose project, private listener and model providers passed.\n'
