#!/usr/bin/env bash

claim_integration() {
    local marker="$CORE_DIR/private/den-plus-owner" file
    [[ ! -L "$marker" ]] || fail 'DEN+ ownership marker cannot be a symlink.'
    if [[ -f "$marker" ]]; then
        [[ "$(cat "$marker")" == "$PLUS_DIR" ]] || fail 'DEN+ integration belongs to another deployment.'
        for file in addon-hook compose-addon.yml routes-addon.json dns-addon.conf backup-excludes; do
            [[ ! -L "$CORE_DIR/private/$file" ]] || fail "DEN+ integration $file cannot be a symlink."
        done
        return 0
    fi
    for file in addon-hook compose-addon.yml routes-addon.json dns-addon.conf backup-excludes; do
        [[ ! -e "$CORE_DIR/private/$file" && ! -L "$CORE_DIR/private/$file" ]] || fail "Existing $file needs explicit integration; DEN+ will not overwrite it."
    done
    printf '%s\n' "$PLUS_DIR" > "$marker"
}

write_integration() (
    local candidate=''
    trap '[[ -z "$candidate" ]] || rm -f "$candidate"' EXIT
    claim_integration || return 1
    candidate="$(mktemp)" || return 1
    if [[ "$AUDIOBOOKS_ENABLED" == yes ]]; then
        install -m 600 "$PLUS_DIR/templates/compose.audiobooks.yml" "$CORE_DIR/private/compose-addon.yml" || return 1
        printf '%s/media/.audiobooks-work\n' "$DATA_DIR" > "$CORE_DIR/private/backup-excludes" || return 1
    else
        printf 'services: {}\n' > "$CORE_DIR/private/compose-addon.yml" || return 1
        : > "$CORE_DIR/private/backup-excludes"
    fi
    jq -n --arg enabled "$AI_ENABLED" --arg domain "$DOMAIN" '
        {http: (if $enabled == "yes" then {
            routers: {ai: {rule: ("Host(`ai." + $domain + "`)"), entryPoints: ["websecure"],
                service: "ai", middlewares: ["private","headers"], tls: {certResolver:"home"}}},
            services: {ai: {loadBalancer: {servers:[{url:"http://172.30.44.1:28413"}]}}}
        } else {} end)}' > "$candidate" || return 1
    install -m 600 "$candidate" "$CORE_DIR/private/routes-addon.json" || return 1
    rm -f "$candidate"
    : > "$CORE_DIR/private/dns-addon.conf"
    if [[ "$AI_ENABLED" == yes ]]; then
        printf 'host-record=ai.%s,%s\n' "$DOMAIN" "$LAN_IP" > "$CORE_DIR/private/dns-addon.conf" || return 1
    fi
    install -m 600 "$PLUS_DIR/templates/addon-hook.sh" "$CORE_DIR/private/addon-hook" || return 1
    core_compose config --quiet || return 1
    DEPLOY_DIR="$CORE_DIR" write_routes || return 1
    candidate="$(mktemp)" || return 1
    DEPLOY_DIR="$CORE_DIR" write_vpn_dns > "$candidate" || return 1
    dnsmasq --test --conf-file="$candidate" || { rm -f "$candidate"; return 1; }
    install -m 600 "$candidate" "$CORE_DIR/private/dnsmasq.conf" || return 1
    rm -f "$candidate"
    systemctl restart den-dns.service
)

plus_prepare() {
    configure_nvidia_power || return 1
    if [[ "$AI_ENABLED" == yes ]]; then
        ai_prepare || return 1
        if [[ ! -f /etc/systemd/system/den-ai-ollama.service || ! -f /opt/den-ai/ollama-0.40.13/.verified ]]; then
            ai_install || return 1
        fi
    elif [[ -f "$PLUS_DIR/private/ai-webui.env" ]]; then
        plus_compose stop --timeout 120 || return 1
        if [[ -f /etc/systemd/system/den-ai-ollama.service ]]; then
            systemctl disable --now den-ai-ollama.service || return 1
        fi
    fi
    if [[ "$AUDIOBOOKS_ENABLED" == yes ]]; then
        audiobooks_prepare || return 1
        audiobooks_runtime || return 1
        [[ -f /etc/den-plus/audiobooks.env ]] || audiobooks_environment "$AUDIOBOOKS_DEVICE" || return 1
        install -m 644 "$PLUS_DIR/templates/systemd/den-audiobooks."{service,timer} /etc/systemd/system/ || return 1
        systemctl daemon-reload || return 1
    elif [[ -f /etc/systemd/system/den-audiobooks.timer ]]; then
        systemctl disable --now den-audiobooks.timer || return 1
        systemctl stop den-audiobooks.service || return 1
    fi
    return 0
}

plus_start() {
    if [[ "$AI_ENABLED" == yes ]]; then
        ai_start || return 1
        plus_compose up -d --wait --wait-timeout 900 openwebui || return 1
    fi
    audiobooks_start
}

plus_stop() {
    audiobooks_stop || return 1
    if [[ "$AI_ENABLED" == yes ]]; then plus_compose stop --timeout 120 || return 1; fi
    ai_stop
}

before_backup() {
    local file="$DATA_DIR/cache/addons/den-plus-backup-state" unit state
    [[ ! -e "$file" ]] || fail 'Unrestored DEN+ backup state exists; run sudo den-plus resume-backup first.'
    local -a units=()
    if [[ "$AUDIOBOOKS_ENABLED" == yes ]]; then units+=(den-audiobooks.timer den-audiobooks.service); fi
    if [[ "$AI_ENABLED" == yes ]]; then units+=(den-ai-ollama.service); fi
    install -d -m 700 "$DATA_DIR/cache/addons" || return 1
    : > "$file"
    for unit in "${units[@]}"; do
        state="$(systemctl is-active "$unit")" || [[ "$state" == inactive || "$state" == failed || "$state" == activating ]] || return 1
        case "$state" in active|activating) printf '%s\n' "$unit" >> "$file" ;; esac
    done
    if [[ "$AI_ENABLED" == yes ]]; then
        state="$(plus_compose ps --status running --services)" || return 1
        if [[ "$state" == openwebui ]]; then printf 'openwebui\n' >> "$file"; fi
    fi
    plus_stop
}

after_backup() {
    local file="$DATA_DIR/cache/addons/den-plus-backup-state" unit
    [[ -f "$file" ]] || return 0
    while IFS= read -r unit; do
        case "$unit" in
            den-ai-ollama.service) systemctl start "$unit" || return 1 ;;
            den-audiobooks.timer) systemctl start "$unit" || return 1 ;;
            den-audiobooks.service) systemctl start --no-block "$unit" || return 1 ;;
            openwebui) plus_compose start --wait --wait-timeout 900 openwebui || return 1 ;;
            *) fail "Invalid DEN+ backup-state entry: $unit" ;;
        esac
    done < "$file"
    rm "$file"
}
