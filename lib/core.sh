#!/usr/bin/env bash

PLUS_DIR=/srv/den/plus/deployment
CORE_DIR=/opt/den

read_plus_settings() {
    local file="$1" line key value
    local -A seen=()
    AI_ENABLED=no
    AI_MODEL=llama3.2:3b
    AI_REMOTE_OLLAMA_URL=
    RAG_ENABLED=no
    RAG_WEB_ENABLED=no
    NAS_ENABLED=no
    NAS_SERVER=
    NAS_SHARE=media
    NAS_UID=1000
    NAS_GID=1000
    AUDIOBOOKS_ENABLED=no
    AUDIOBOOKS_USER='admin'
    AUDIOBOOKS_VOICE=af_heart
    AUDIOBOOKS_LANG=en-us
    AUDIOBOOKS_DEVICE=auto
    MATRIX_ENABLED=no
    VIDBEE_ENABLED=no
    BOINC_ENABLED=no
    BOINC_RUSTICL_ENABLE=
    LAMP_ENABLED=yes
    INBUXA_ENABLED=yes
    SMTP_BIND_ADDRESS=0.0.0.0
    SMTP_PORT=25
    MAILBOX_BIND_ADDRESS=0.0.0.0
    MAILBOX_SUBMISSION_PORT=465
    MAILBOX_IMAPS_PORT=993
    INBUXA_SETUP_PORT=18082
    INBUXA_PROXY_SUBNET=172.31.254.0/29
    NVIDIA_POWER_LIMIT_W=
    NVIDIA_GPU_ID=0
    [[ -f "$file" && ! -L "$file" ]] || fail 'DEN+ settings must be a regular file.'
    while IFS= read -r line || [[ -n "$line" ]]; do
        [[ -z "$line" || "$line" == \#* ]] && continue
        [[ "$line" == *=* ]] || fail 'Use unquoted KEY=value lines in DEN+ settings.'
        key="${line%%=*}"; value="${line#*=}"
        case "$key" in
            AI_ENABLED|AI_MODEL|AI_REMOTE_OLLAMA_URL|RAG_ENABLED|RAG_WEB_ENABLED|NAS_ENABLED|NAS_SERVER|NAS_SHARE|NAS_UID|NAS_GID|AUDIOBOOKS_ENABLED|AUDIOBOOKS_USER|AUDIOBOOKS_VOICE|AUDIOBOOKS_LANG|AUDIOBOOKS_DEVICE|MATRIX_ENABLED|VIDBEE_ENABLED|BOINC_ENABLED|BOINC_RUSTICL_ENABLE|LAMP_ENABLED|INBUXA_ENABLED|SMTP_BIND_ADDRESS|SMTP_PORT|MAILBOX_BIND_ADDRESS|MAILBOX_SUBMISSION_PORT|MAILBOX_IMAPS_PORT|INBUXA_SETUP_PORT|INBUXA_PROXY_SUBNET|NVIDIA_POWER_LIMIT_W|NVIDIA_GPU_ID) ;;
            *) fail "Unknown DEN+ setting: $key" ;;
        esac
        [[ ! -v "seen[$key]" ]] || fail "Duplicate DEN+ setting: $key"
        seen[$key]=1
        printf -v "$key" '%s' "$value"
    done < "$file"
    [[ "$AI_ENABLED" =~ ^(yes|no)$ && "$AUDIOBOOKS_ENABLED" =~ ^(yes|no)$ &&
        "$LAMP_ENABLED" =~ ^(yes|no)$ && "$INBUXA_ENABLED" =~ ^(yes|no)$ &&
        "$RAG_ENABLED" =~ ^(yes|no)$ && "$RAG_WEB_ENABLED" =~ ^(yes|no)$ &&
        "$NAS_ENABLED" =~ ^(yes|no)$ && "$MATRIX_ENABLED" =~ ^(yes|no)$ && "$VIDBEE_ENABLED" =~ ^(yes|no)$ &&
        "$BOINC_ENABLED" =~ ^(yes|no)$ ]] || fail 'Feature switches must be yes or no.'
    [[ -z "$BOINC_RUSTICL_ENABLE" || "$BOINC_RUSTICL_ENABLE" == radeonsi ]] ||
        fail 'BOINC_RUSTICL_ENABLE must be empty or radeonsi.'
    [[ "$NAS_SHARE" =~ ^[a-zA-Z0-9][a-zA-Z0-9_-]{0,63}$ ]] || fail 'NAS_SHARE must be one simple SMB share name.'
    [[ "$NAS_UID" =~ ^(0|[1-9][0-9]{0,8})$ && "$NAS_GID" =~ ^(0|[1-9][0-9]{0,8})$ ]] ||
        fail 'NAS_UID and NAS_GID must be numeric IDs from 0 to 999999999.'
    if [[ "$NAS_ENABLED" == yes || -n "$NAS_SERVER" ]]; then
        local nas_address
        nas_address="$(ipv4_number "$NAS_SERVER")" || fail 'NAS_SERVER must be a canonical private IPv4 address.'
        (( (nas_address >> 24) == 10 || (nas_address >> 20) == 2753 ||
            (nas_address >> 16) == 49320 )) || fail 'NAS_SERVER must be a private LAN address.'
    fi
    [[ "$RAG_WEB_ENABLED" != yes || "$RAG_ENABLED" == yes ]] || fail 'Online retrieval requires RAG_ENABLED=yes.'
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
    local address octet port
    local -a octets=()
    for address in "$SMTP_BIND_ADDRESS" "$MAILBOX_BIND_ADDRESS"; do
        [[ "$address" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]] || fail 'Mail bind addresses must be IPv4 addresses.'
        IFS=. read -r -a octets <<< "$address"
        for octet in "${octets[@]}"; do
            (( 10#$octet <= 255 )) || fail 'Mail bind addresses must be valid IPv4 addresses.'
        done
    done
    local -A used_ports=()
    for port in "$SMTP_PORT" "$MAILBOX_SUBMISSION_PORT" "$MAILBOX_IMAPS_PORT" "$INBUXA_SETUP_PORT"; do
        [[ "$port" =~ ^[1-9][0-9]{0,4}$ ]] && (( 10#$port <= 65535 )) ||
            fail 'Inbuxa ports must be whole numbers from 1 to 65535.'
        [[ ! -v "used_ports[$((10#$port))]" ]] || fail 'Mail host ports must be distinct.'
        used_ports[$((10#$port))]=1
    done
    for port in 22 53 80 443; do
        [[ ! -v "used_ports[$port]" ]] || fail "Mail host port $port conflicts with a DEN service."
    done
    local proxy_address
    [[ "$INBUXA_PROXY_SUBNET" == */29 ]] || fail 'INBUXA_PROXY_SUBNET must be a canonical private IPv4 /29.'
    proxy_address="$(ipv4_number "${INBUXA_PROXY_SUBNET%/29}")" ||
        fail 'INBUXA_PROXY_SUBNET must be a canonical private IPv4 /29.'
    (( (proxy_address & 7) == 0 &&
        ((proxy_address >> 24) == 10 || (proxy_address >> 20) == 2753 ||
         (proxy_address >> 16) == 49320) )) ||
        fail 'INBUXA_PROXY_SUBNET must be a canonical private IPv4 /29.'
    # These derived values are consumed by the integration templates.
    # shellcheck disable=SC2034
    printf -v INBUXA_PROXY_IP '%d.%d.%d.%d' \
        "$((proxy_address >> 24))" "$(((proxy_address >> 16) & 255))" \
        "$(((proxy_address >> 8) & 255))" "$(((proxy_address & 255) + 2))"
    # shellcheck disable=SC2034
    printf -v INBUXA_MAIL_IP '%d.%d.%d.%d' \
        "$((proxy_address >> 24))" "$(((proxy_address >> 16) & 255))" \
        "$(((proxy_address >> 8) & 255))" "$(((proxy_address & 255) + 3))"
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
    local -a files=(-f "$PLUS_DIR/templates/compose.empty.yml")
    if [[ "${AI_ENABLED:-no}" == yes || -f "$PLUS_DIR/private/ai-webui.env" ]]; then
        files+=(-f "$PLUS_DIR/templates/compose.ai.yml")
    fi
    if [[ "${RAG_ENABLED:-no}" == yes || -f "$PLUS_DIR/private/rag.env" ]]; then
        files+=(-f "$PLUS_DIR/templates/compose.rag.yml")
    fi
    if [[ "${RAG_WEB_ENABLED:-no}" == yes || -f "$PLUS_DIR/private/rag-searxng.yml" ]]; then
        files+=(-f "$PLUS_DIR/templates/compose.rag-web.yml")
    fi
    if [[ "${VIDBEE_ENABLED:-no}" == yes || -f "$PLUS_DIR/private/vidbee-installed" ]]; then
        files+=(-f "$PLUS_DIR/templates/compose.vidbee.yml")
        if [[ "${QBITTORRENT_VPN_ENABLED:-no}" == yes ]]; then
            files+=(-f "$PLUS_DIR/templates/compose.vidbee-vpn.yml")
        fi
    fi
    env -i PATH="$PATH" HOME="${HOME:-/root}" docker compose \
        --project-name den-plus --project-directory "$PLUS_DIR" \
        --env-file "$CORE_DIR/.env" --env-file "$PLUS_DIR/.env" \
        "${files[@]}" "$@"
}

require_core() {
    [[ -f "$CORE_DIR/lib/deploy.sh" && -f "$CORE_DIR/.env" ]] || fail 'Install core DEN first.'
    grep -Fq 'addon_hook prepare' "$CORE_DIR/lib/deploy.sh" || fail 'Core DEN 1.2.0+ add-on support is required; read docs/migration.md.'
    grep -Fq 'home-addon.json' "$CORE_DIR/lib/deploy.sh" ||
        fail 'Core DEN lacks add-on homepage support; update core DEN first.'
}

require_plus_core() {
    if [[ "$INBUXA_ENABLED" == yes ]]; then
        grep -Fq 'ingress-addon.conf' "$CORE_DIR/lib/hosts/fedora.sh" ||
            fail 'Core DEN lacks add-on ingress support required for Inbuxa; update core DEN first.'
    fi
    if [[ "$VIDBEE_ENABLED" == yes ]]; then
        [[ -f "$CORE_DIR/lib/torrent-vpn.sh" ]] &&
            grep -Fq 'addon-vpn-hook' "$CORE_DIR/lib/torrent-vpn.sh" ||
            fail 'VidBee requires a core DEN release with add-on VPN change hooks.'
    fi
}

validate_inbuxa_network() {
    [[ "${INBUXA_ENABLED:-no}" == yes ]] || return 0
    python3 "$ROOT/templates/check-mail-network.py" "$INBUXA_PROXY_SUBNET" "$LAN_CIDR" "${TV_CIDR:-}"
}
