#!/usr/bin/env bash

PLUS_DIR=/srv/den/plus/deployment
CORE_DIR=/opt/den

read_plus_settings() {
    local file="$1" line key value
    local -A seen=()
    AI_ENABLED=no
    AI_MODEL=llama3.2:3b
    AI_REMOTE_OLLAMA_URL=
    AUDIOBOOKS_ENABLED=no
    AUDIOBOOKS_USER='admin'
    AUDIOBOOKS_VOICE=af_heart
    AUDIOBOOKS_LANG=en-us
    AUDIOBOOKS_DEVICE=auto
    NVIDIA_POWER_LIMIT_W=
    NVIDIA_GPU_ID=0
    [[ -f "$file" && ! -L "$file" ]] || fail 'DEN+ settings must be a regular file.'
    while IFS= read -r line || [[ -n "$line" ]]; do
        [[ -z "$line" || "$line" == \#* ]] && continue
        [[ "$line" == *=* ]] || fail 'Use unquoted KEY=value lines in DEN+ settings.'
        key="${line%%=*}"; value="${line#*=}"
        case "$key" in
            AI_ENABLED|AI_MODEL|AI_REMOTE_OLLAMA_URL|AUDIOBOOKS_ENABLED|AUDIOBOOKS_USER|AUDIOBOOKS_VOICE|AUDIOBOOKS_LANG|AUDIOBOOKS_DEVICE|NVIDIA_POWER_LIMIT_W|NVIDIA_GPU_ID) ;;
            *) fail "Unknown DEN+ setting: $key" ;;
        esac
        [[ ! -v "seen[$key]" ]] || fail "Duplicate DEN+ setting: $key"
        seen[$key]=1
        printf -v "$key" '%s' "$value"
    done < "$file"
    [[ "$AI_ENABLED" =~ ^(yes|no)$ && "$AUDIOBOOKS_ENABLED" =~ ^(yes|no)$ ]] || fail 'Feature switches must be yes or no.'
    [[ "$AI_MODEL" =~ ^[a-zA-Z0-9][a-zA-Z0-9._:/-]{0,127}$ ]] || fail 'AI_MODEL must be an Ollama tag without whitespace.'
    [[ -z "$AI_REMOTE_OLLAMA_URL" || "$AI_REMOTE_OLLAMA_URL" =~ ^http://127\.0\.0\.1:([1-9][0-9]{0,4})$ ]] || fail 'Workstation endpoint must use HTTP localhost with an explicit port.'
    if [[ -n "$AI_REMOTE_OLLAMA_URL" ]]; then
        (( ${AI_REMOTE_OLLAMA_URL##*:} <= 65535 )) || fail 'Workstation endpoint port is out of range.'
        [[ "${AI_REMOTE_OLLAMA_URL##*:}" != 11435 ]] || fail 'Workstation endpoint conflicts with local Ollama.'
    fi
    [[ "$AUDIOBOOKS_USER" =~ ^[a-zA-Z0-9][a-zA-Z0-9._@-]{0,63}$ ]] || fail 'Use an existing, simple Nextcloud username.'
    [[ "$AUDIOBOOKS_VOICE" =~ ^[a-z]{2}_[a-z]+$ ]] || fail 'Use a Kokoro voice name.'
    [[ "$AUDIOBOOKS_LANG" =~ ^[a-z]{2,3}(-[a-z]{2})?$ ]] || fail 'Use a Kokoro language code.'
    [[ "$AUDIOBOOKS_DEVICE" =~ ^(auto|cpu|cuda)$ ]] || fail 'AUDIOBOOKS_DEVICE must be auto, cpu or cuda.'
    [[ -z "$NVIDIA_POWER_LIMIT_W" || "$NVIDIA_POWER_LIMIT_W" =~ ^[1-9][0-9]{1,2}$ ]] || fail 'Power cap must be empty or a whole number from 10 to 999.'
    [[ "$NVIDIA_GPU_ID" =~ ^([0-9]+|GPU-[a-fA-F0-9-]+)$ ]] || fail 'Use an NVIDIA GPU index or UUID.'
}

core_compose() {
    DEPLOY_DIR="$CORE_DIR" compose "$@"
}

allow_data_traversal() {
    local user="$1"; shift
    if ! command -v setfacl >/dev/null; then dnf install -y acl || return 1; fi
    setfacl -m "u:$user:--x" "$@"
}

plus_compose() {
    env -i PATH="$PATH" HOME="${HOME:-/root}" docker compose \
        --project-name den-plus --project-directory "$PLUS_DIR" \
        --env-file "$CORE_DIR/.env" --env-file "$PLUS_DIR/.env" \
        -f "$PLUS_DIR/templates/compose.ai.yml" "$@"
}

require_core() {
    [[ -f "$CORE_DIR/lib/deploy.sh" && -f "$CORE_DIR/.env" ]] || fail 'Install core DEN first.'
    grep -Fq 'addon_hook prepare' "$CORE_DIR/lib/deploy.sh" || fail 'Core DEN 1.2.0+ add-on support is required; read docs/migration.md.'
}
