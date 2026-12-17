#!/usr/bin/env bash

check_integration_available() {
    local marker="$CORE_DIR/private/den-plus-owner" file
    [[ ! -L "$marker" ]] || fail 'DEN+ ownership marker cannot be a symlink.'
    if [[ -f "$marker" ]]; then
        [[ "$(cat "$marker")" == "$PLUS_DIR" ]] || fail 'DEN+ integration belongs to another deployment.'
        for file in addon-hook addon-vpn-hook compose-addon.yml routes-addon.json dns-addon.conf backup-excludes home-addon.json ingress-addon.conf; do
            [[ ! -L "$CORE_DIR/private/$file" ]] || fail "DEN+ integration $file cannot be a symlink."
        done
        return 0
    fi
    for file in addon-hook addon-vpn-hook compose-addon.yml routes-addon.json dns-addon.conf backup-excludes home-addon.json ingress-addon.conf; do
        [[ ! -e "$CORE_DIR/private/$file" && ! -L "$CORE_DIR/private/$file" ]] || fail "Existing $file needs explicit integration; DEN+ will not overwrite it."
    done
}

claim_integration() {
    check_integration_available || return 1
    if [[ ! -f "$CORE_DIR/private/den-plus-owner" ]]; then
        printf '%s\n' "$PLUS_DIR" > "$CORE_DIR/private/den-plus-owner"
    fi
}

write_mail_ingress() (
    local file="$CORE_DIR/private/ingress-addon.conf" candidate backup address
    candidate="$(mktemp)" || return 1
    backup="$(mktemp)" || { rm -f "$candidate"; return 1; }
    trap 'rm -f "$candidate" "$backup"' EXIT
    if [[ "$INBUXA_ENABLED" == yes ]]; then
        address="$SMTP_BIND_ADDRESS"
        [[ "$address" != 0.0.0.0 ]] || address="$LAN_IP"
        printf '%s %s\n' "$address" "$SMTP_PORT" >> "$candidate"
        address="$MAILBOX_BIND_ADDRESS"
        [[ "$address" != 0.0.0.0 ]] || address="$LAN_IP"
        printf '%s %s\n%s %s\n' "$address" "$MAILBOX_SUBMISSION_PORT" "$address" "$MAILBOX_IMAPS_PORT" >> "$candidate"
    fi
    if [[ ! -e "$file" && "$INBUXA_ENABLED" != yes ]] || { [[ -f "$file" ]] && cmp -s "$file" "$candidate"; }; then
        return 0
    fi
    grep -Fq 'ingress-addon.conf' "$CORE_DIR/lib/hosts/fedora.sh" ||
        fail 'Core DEN must support add-on ingress settings before enabling Inbuxa.'
    if [[ -f "$file" ]]; then cp "$file" "$backup"; else rm "$backup"; fi
    install -m 600 "$candidate" "$file" || return 1
    if ! declare -F configure_network_guard >/dev/null; then
        source "$CORE_DIR/lib/hosts/fedora.sh" || return 1
    fi
    if ! DEPLOY_DIR="$CORE_DIR" configure_network_guard; then
        if [[ -f "$backup" ]]; then install -m 600 "$backup" "$file"; else rm -f "$file"; fi
        fail 'Could not apply add-on mail ingress settings.'
    fi
)

write_homepage_integration() (
    local candidate boinc='{}' status_file="$DATA_DIR/cache/addons/den-plus-boinc-status.json"
    claim_integration || return 1
    candidate="$(mktemp)" || return 1
    trap 'rm -f "$candidate"' EXIT
    if [[ "${BOINC_ENABLED:-no}" == yes && -f "$status_file" ]]; then
        boinc="$(jq -ce 'if (.summary | type) == "string" then {summary} else error("Invalid BOINC status snapshot") end' "$status_file")" || return 1
    fi
    jq -n --arg domain "$DOMAIN" --arg ai "$AI_ENABLED" --arg rag "${RAG_ENABLED:-no}" \
        --arg audio "$AUDIOBOOKS_ENABLED" --arg nas "${NAS_ENABLED:-no}" \
        --arg lamp "$LAMP_ENABLED" --arg mail "$INBUXA_ENABLED" --arg power "${NVIDIA_POWER_LIMIT_W:-}" \
        --arg matrix "${MATRIX_ENABLED:-no}" --arg vidbee "${VIDBEE_ENABLED:-no}" --arg boinc_enabled "${BOINC_ENABLED:-no}" --argjson boinc "$boinc" '
        "https://github.com/The66Monkey/DEN-plus/blob/main/docs/" as $docs |
        {title:"DEN+ functions", features:[
            {label:"AI - Open WebUI", enabled:($ai == "yes"), url:("https://ai." + $domain + "/"),
                description:"Chat with local models."},
            {label:"Retrieval and memory", enabled:($rag == "yes"), url:($docs + "retrieval.md"),
                description:"Local-light retrieval, memory and optional VPN web search; guide and CLI commands."},
            {label:"Audiobooks - Nextcloud Inbox", enabled:($audio == "yes"), url:("https://files." + $domain + "/"),
                description:"Upload ebooks to Audiobook Inbox; listen in Jellyfin."},
            {label:"NAS media - Jellyfin", enabled:($nas == "yes"), url:("https://media." + $domain + "/"),
                description:"Read-only NAS library; manage mounts with den-plus nas-status."},
            {label:"LAMP website", enabled:($lamp == "yes"), url:("https://lamp." + $domain + "/"),
                description:"Private PHP/Apache website."},
            {label:"Matrix - Element", enabled:($matrix == "yes"), url:("https://matrix." + $domain + "/"),
                description:"Chat and bridged email."},
            {label:"VidBee", enabled:($vidbee == "yes"), url:("https://vidbee." + $domain + "/"),
                description:"Download video and audio."},
            {label:"Inbuxa mail", enabled:($mail == "yes"), group:"inbuxa", url:("https://webmail." + $domain + "/"),
                description:"Mail, calendar, contacts and files."},
            {label:"Inbuxa mail administration", enabled:($mail == "yes"), group:"inbuxa", url:("https://admin." + $domain + "/"),
                description:"Manage mail accounts and settings."},
            {label:"NVIDIA power policy", enabled:($power != ""), url:($docs + "ai.md"),
                description:"Persistent GPU power limits; guide and CLI commands."}
        ] + (if $boinc_enabled == "yes" then [
            {label:"BOINC", enabled:true, url:("https://home." + $domain + "/boinc/"),
                description:($boinc.summary // "Status not collected yet; open details after the first refresh.")}
        ] else [] end)}' > "$candidate" || return 1
    install -m 600 "$candidate" "$CORE_DIR/private/home-addon.json" || return 1
    DEPLOY_DIR="$CORE_DIR" write_homepage
)

write_compose_integration() {
    local destination="$1"
    if [[ "$AUDIOBOOKS_ENABLED" != yes && "$LAMP_ENABLED" != yes && "$INBUXA_ENABLED" != yes &&
        "${RAG_WEB_ENABLED:-no}" != yes && "${NAS_ENABLED:-no}" != yes && "${MATRIX_ENABLED:-no}" != yes &&
        ! ( "${VIDBEE_ENABLED:-no}" == yes && "${QBITTORRENT_VPN_ENABLED:-no}" == yes ) ]]; then
        printf 'services: {}\n' > "$destination"
        return
    fi
    {
        printf 'services:\n'
        if [[ "$AUDIOBOOKS_ENABLED" == yes ]]; then
            tail -n +2 "$PLUS_DIR/templates/compose.audiobooks.yml" || return 1
        fi
        if [[ "$LAMP_ENABLED" == yes ]]; then
            tail -n +2 "$PLUS_DIR/templates/compose.lamp.yml" || return 1
        fi
        if [[ "${MATRIX_ENABLED:-no}" == yes ]]; then
            tail -n +2 "$PLUS_DIR/templates/compose.matrix.yml" |
                sed "s|@PLUS_DIR@|$PLUS_DIR|g" || return 1
        fi
        if [[ "${RAG_WEB_ENABLED:-no}" == yes &&
            ( "${VIDBEE_ENABLED:-no}" != yes || "${QBITTORRENT_VPN_ENABLED:-no}" != yes ) ]]; then
            tail -n +2 "$PLUS_DIR/templates/compose.rag-egress.yml" || return 1
        elif [[ "${VIDBEE_ENABLED:-no}" == yes && "${QBITTORRENT_VPN_ENABLED:-no}" == yes ]]; then
            printf '  torrent-vpn:\n    environment:\n      FIREWALL_INPUT_PORTS: '\''18427'
            [[ "${RAG_WEB_ENABLED:-no}" != yes ]] || printf ',28415'
            [[ "${VIDBEE_ENABLED:-no}" != yes || "${QBITTORRENT_VPN_ENABLED:-no}" != yes ]] || printf ',28416'
            printf "'\n    ports:\n"
            [[ "${RAG_WEB_ENABLED:-no}" != yes ]] || printf "      - '127.0.0.1:28415:28415'\n"
            [[ "${VIDBEE_ENABLED:-no}" != yes || "${QBITTORRENT_VPN_ENABLED:-no}" != yes ]] || printf "      - '127.0.0.1:28416:28416'\n"
        fi
        if [[ "${NAS_ENABLED:-no}" == yes ]]; then
            tail -n +2 "$PLUS_DIR/templates/compose.nas.yml" || return 1
        fi
        if [[ "$INBUXA_ENABLED" == yes ]]; then
            tail -n +2 "$PLUS_DIR/templates/compose.inbuxa.yml" |
                sed -e "s/@DOMAIN@/$DOMAIN/g" \
                    -e "s/@SMTP_BIND_ADDRESS@/$SMTP_BIND_ADDRESS/g" \
                    -e "s/@SMTP_PORT@/$SMTP_PORT/g" \
                    -e "s/@MAILBOX_BIND_ADDRESS@/$MAILBOX_BIND_ADDRESS/g" \
                    -e "s/@MAILBOX_SUBMISSION_PORT@/$MAILBOX_SUBMISSION_PORT/g" \
                    -e "s/@MAILBOX_IMAPS_PORT@/$MAILBOX_IMAPS_PORT/g" \
                    -e "s/@INBUXA_SETUP_PORT@/$INBUXA_SETUP_PORT/g" \
                    -e "s/@INBUXA_PROXY_IP@/$INBUXA_PROXY_IP/g" \
                    -e "s/@INBUXA_MAIL_IP@/$INBUXA_MAIL_IP/g" \
                    -e "s|@INBUXA_ENV_FILE@|$PLUS_DIR/private/inbuxa.env|g" \
                    -e "s|@INBUXA_CONFIG_DIR@|$DATA_DIR/mail/inbuxa/config|g" \
                    -e "s|@INBUXA_DATA_DIR@|$DATA_DIR/mail/inbuxa/data|g" || return 1
            printf '\nnetworks:\n'
            sed "s|@INBUXA_PROXY_SUBNET@|$INBUXA_PROXY_SUBNET|g" "$PLUS_DIR/templates/network.inbuxa.yml" || return 1
        fi
    } > "$destination"
}

write_integration() (
    local candidate='' compose_candidate='' hostname rollback_dir index file cleanup_index
    local firewall_attempted=no dns_restarted=no
    local -a rollback_files=(
        "$CORE_DIR/private/den-plus-owner" "$CORE_DIR/private/addon-hook"
        "$CORE_DIR/private/addon-vpn-hook" "$CORE_DIR/private/compose-addon.yml"
        "$CORE_DIR/private/routes-addon.json" "$CORE_DIR/private/dns-addon.conf"
        "$CORE_DIR/private/backup-excludes" "$CORE_DIR/private/home-addon.json"
        "$CORE_DIR/private/ingress-addon.conf" "$CORE_DIR/private/inbuxa-edge-sync"
        "$CORE_DIR/private/dnsmasq.conf" "$CORE_DIR/routes.json" "$CORE_DIR/home/index.html"
    )
    check_integration_available || return 1
    validate_inbuxa_network || return 1
    rollback_dir="$(mktemp -d)" || return 1
    for index in "${!rollback_files[@]}"; do
        file="${rollback_files[$index]}"
        if [[ -e "$file" || -L "$file" ]]; then
            if ! cp -a "$file" "$rollback_dir/$index"; then
                for cleanup_index in "${!rollback_files[@]}"; do rm -f "$rollback_dir/$cleanup_index"; done
                rmdir "$rollback_dir"
                return 1
            fi
        fi
    done
    rollback_integration() {
        local status=$? failed=no
        trap - EXIT
        [[ -z "$candidate" ]] || rm -f "$candidate"
        [[ -z "$compose_candidate" ]] || rm -f "$compose_candidate"
        if (( status != 0 )); then
            for index in "${!rollback_files[@]}"; do
                file="${rollback_files[$index]}"
                if [[ -e "$rollback_dir/$index" || -L "$rollback_dir/$index" ]]; then
                    cp -a "$rollback_dir/$index" "$file" || failed=yes
                else
                    rm -f "$file" || failed=yes
                fi
            done
            if [[ "$firewall_attempted" == yes ]]; then
                if ! declare -F configure_network_guard >/dev/null; then
                    source "$CORE_DIR/lib/hosts/fedora.sh" || failed=yes
                fi
                DEPLOY_DIR="$CORE_DIR" configure_network_guard || failed=yes
            fi
            if [[ "$dns_restarted" == yes ]]; then
                systemctl restart den-dns.service || failed=yes
            fi
            if [[ "$failed" == yes ]]; then
                printf 'DEN+: Integration rollback failed; saved files remain in %s. Restore them before starting DEN.\n' "$rollback_dir" >&2
                exit 1
            fi
            printf 'DEN+: Integration failed; previous core configuration was restored. Resolve the error and rerun sudo den-plus setup.\n' >&2
        fi
        for index in "${!rollback_files[@]}"; do rm -f "$rollback_dir/$index"; done
        rmdir "$rollback_dir"
        exit "$status"
    }
    trap rollback_integration EXIT
    claim_integration || return 1
    if [[ "${VIDBEE_ENABLED:-no}" == yes ]]; then vidbee_require_core || return 1; fi
    inbuxa_prepare || return 1
    candidate="$(mktemp)" || return 1
    compose_candidate="$(mktemp)" || return 1
    write_compose_integration "$compose_candidate" || return 1
    install -m 600 "$compose_candidate" "$CORE_DIR/private/compose-addon.yml" || return 1
    firewall_attempted=yes
    write_mail_ingress || return 1
    if [[ "$AUDIOBOOKS_ENABLED" == yes ]]; then
        printf '%s/media/.audiobooks-work\n' "$DATA_DIR" > "$CORE_DIR/private/backup-excludes" || return 1
    else
        : > "$CORE_DIR/private/backup-excludes"
    fi
    jq -n --arg ai "$AI_ENABLED" --arg lamp "$LAMP_ENABLED" --arg inbuxa "$INBUXA_ENABLED" \
        --arg matrix "${MATRIX_ENABLED:-no}" --arg vidbee "${VIDBEE_ENABLED:-no}" --arg domain "$DOMAIN" '
        {
            http: (
                {
                    routers: (
                        (if $ai == "yes" then {ai: {rule: ("Host(`ai." + $domain + "`)"), entryPoints: ["websecure"],
                            service: "ai", middlewares: ["private","headers"], tls: {certResolver:"home"}}} else {} end) +
                        (if $lamp == "yes" then {lamp: {rule: ("Host(`lamp." + $domain + "`)"), entryPoints: ["websecure"],
                            service: "lamp", middlewares: ["private","headers"], tls: {certResolver:"home"}}} else {} end) +
                        (if $vidbee == "yes" then {vidbee: {rule: ("Host(`vidbee." + $domain +
                            "`) && (!HeaderRegexp(`Origin`, `.+`) || Header(`Origin`, `https://vidbee." + $domain +
                            "`)) && (!HeaderRegexp(`Sec-Fetch-Site`, `^(cross-site|same-site)$`) || (Method(`GET`) && Path(`/`)))"), entryPoints: ["websecure"],
                            service: "vidbee", middlewares: ["private","headers"], tls: {certResolver:"home"}}} else {} end) +
                        (if $matrix == "yes" then {
                            "matrix-web": {rule: ("Host(`matrix." + $domain + "`)"), entryPoints: ["websecure"],
                                service: "matrix-web", middlewares: ["private","headers"], tls: {certResolver:"home"}},
                            "matrix-api": {rule: ("Host(`matrix." + $domain + "`) && (PathPrefix(`/_matrix`) || PathPrefix(`/_synapse/client`) || PathPrefix(`/.well-known/matrix`))"),
                                entryPoints: ["websecure"], service: "matrix-api", middlewares: ["private","headers"],
                                tls: {certResolver:"home"}}
                        } else {} end) +
                        (if $inbuxa == "yes" then {
                            "inbuxa-admin": {rule: ("Host(`admin." + $domain + "`)"), entryPoints: ["websecure"],
                                service: "inbuxa-admin", middlewares: ["private","headers"], tls: {certResolver:"home"}},
                            "inbuxa-webmail": {rule: ("Host(`webmail." + $domain + "`)"), entryPoints: ["websecure"],
                                service: "inbuxa-webmail", middlewares: ["headers"], tls: {certResolver:"home"}}
                        } else {} end)
                    ),
                    services: (
                        (if $ai == "yes" then {ai: {loadBalancer: {servers:[{url:"http://172.30.44.1:28413"}]}}} else {} end) +
                        (if $lamp == "yes" then {lamp: {loadBalancer: {servers:[{url:"http://lamp:80"}]}}} else {} end) +
                        (if $vidbee == "yes" then {vidbee: {loadBalancer: {servers:[{url:"http://172.30.44.1:28417"}]}}} else {} end) +
                        (if $matrix == "yes" then {
                            "matrix-web": {loadBalancer: {servers:[{url:"http://matrix-element:80"}]}},
                            "matrix-api": {loadBalancer: {servers:[{url:"http://matrix-synapse:8008"}]}}
                        } else {} end) +
                        (if $inbuxa == "yes" then {
                            "inbuxa-admin": {loadBalancer: {servers:[{url:"http://inbuxa-admin:8080"}]}},
                            "inbuxa-webmail": {loadBalancer: {servers:[{url:"http://inbuxa-webmail:8080"}]}}
                        } else {} end)
                    )
                }
            ),
            tcp: (if $inbuxa == "yes" then {
                routers: {"inbuxa-mail": {
                    rule: ("HostSNI(`mx." + $domain + "`) || HostSNI(`autoconfig." + $domain +
                        "`) || HostSNI(`autodiscover." + $domain + "`) || HostSNI(`mta-sts." +
                        $domain + "`) || HostSNI(`ua-auto-config." + $domain + "`)"),
                    entryPoints: ["websecure"], service: "inbuxa-mail", tls: {passthrough:true}}},
                services: {"inbuxa-mail": {loadBalancer: {
                    servers: [{address:"inbuxa-mail-proxy:8443"}], serversTransport:"inbuxa-proxy"}}},
                serversTransports: {"inbuxa-proxy": {proxyProtocol: {version:2}}}
            } else {} end)
        }' > "$candidate" || return 1
    install -m 600 "$candidate" "$CORE_DIR/private/routes-addon.json" || return 1
    rm -f "$candidate"
    : > "$CORE_DIR/private/dns-addon.conf"
    if [[ "$LAMP_ENABLED" == yes ]]; then
        printf 'host-record=lamp.%s,%s\n' "$DOMAIN" "$LAN_IP" >> "$CORE_DIR/private/dns-addon.conf" || return 1
    fi
    if [[ "$INBUXA_ENABLED" == yes ]]; then
        for hostname in mx autoconfig autodiscover mta-sts ua-auto-config admin webmail; do
            printf 'host-record=%s.%s,%s\n' "$hostname" "$DOMAIN" "$LAN_IP" >> "$CORE_DIR/private/dns-addon.conf" || return 1
        done
    fi
    if [[ "$AI_ENABLED" == yes ]]; then
        printf 'host-record=ai.%s,%s\n' "$DOMAIN" "$LAN_IP" >> "$CORE_DIR/private/dns-addon.conf" || return 1
    fi
    if [[ "${VIDBEE_ENABLED:-no}" == yes ]]; then
        printf 'host-record=vidbee.%s,%s\n' "$DOMAIN" "$LAN_IP" >> "$CORE_DIR/private/dns-addon.conf" || return 1
        install -m 600 "$PLUS_DIR/templates/addon-vpn-hook.sh" "$CORE_DIR/private/addon-vpn-hook" || return 1
    elif [[ -f "$CORE_DIR/private/addon-vpn-hook" ]]; then
        if [[ -f "$PLUS_DIR/private/vidbee-installed" ]]; then
            plus_compose stop --timeout 120 vidbee-web vidbee-api || return 1
        fi
        rm "$CORE_DIR/private/addon-vpn-hook" || return 1
    fi
    if [[ "${MATRIX_ENABLED:-no}" == yes ]]; then
        printf 'host-record=matrix.%s,%s\n' "$DOMAIN" "$LAN_IP" >> "$CORE_DIR/private/dns-addon.conf" || return 1
    fi
    install -m 600 "$PLUS_DIR/templates/addon-hook.sh" "$CORE_DIR/private/addon-hook" || return 1
    core_compose config --quiet || return 1
    write_homepage_integration || return 1
    DEPLOY_DIR="$CORE_DIR" write_routes || return 1
    candidate="$(mktemp)" || return 1
    DEPLOY_DIR="$CORE_DIR" write_vpn_dns > "$candidate" || return 1
    dnsmasq --test --conf-file="$candidate" || { rm -f "$candidate"; return 1; }
    install -m 600 "$candidate" "$CORE_DIR/private/dnsmasq.conf" || return 1
    rm -f "$candidate"
    dns_restarted=yes
    systemctl restart den-dns.service || return 1
    if [[ -f "$CORE_DIR/private/external-edge" && "$INBUXA_ENABLED" == yes ]]; then
        sed -e "s|@INBUXA_PROXY_SUBNET@|$INBUXA_PROXY_SUBNET|g" \
            -e "s|@INBUXA_PROXY_IP@|$INBUXA_PROXY_IP|g" \
            "$PLUS_DIR/templates/inbuxa-edge-sync.sh" > "$candidate" || return 1
        install -m 700 "$candidate" "$CORE_DIR/private/inbuxa-edge-sync" || return 1
        rm -f "$candidate"
        candidate="$(mktemp)" || return 1
        sed "s|@CORE_DIR@|$CORE_DIR|g" "$PLUS_DIR/templates/systemd/den-plus-inbuxa-edge.service" > "$candidate" || return 1
        install -m 644 "$candidate" /etc/systemd/system/den-plus-inbuxa-edge.service || return 1
        install -m 644 "$PLUS_DIR/templates/systemd/den-plus-inbuxa-edge.timer" /etc/systemd/system/den-plus-inbuxa-edge.timer || return 1
        systemctl daemon-reload || return 1
        systemctl enable --now den-plus-inbuxa-edge.timer || return 1
    elif [[ -f /etc/systemd/system/den-plus-inbuxa-edge.timer ]]; then
        systemctl disable --now den-plus-inbuxa-edge.timer || return 1
    fi
)

plus_prepare() {
    vidbee_prepare || return 1
    configure_nvidia_power || return 1
    boinc_prepare || return 1
    rag_prepare || return 1
    matrix_prepare || return 1
    if [[ "${NAS_ENABLED:-no}" == yes ]]; then
        nas_prepare || return 1
    else
        nas_setup || return 1
    fi
    if [[ "$LAMP_ENABLED" == yes ]]; then
        [[ ! -L "$DATA_DIR" && ! -L "$DATA_DIR/lamp" && ! -L "$DATA_DIR/lamp/www" ]] || fail 'LAMP storage paths cannot be symlinks.'
        install -d -m 755 "$DATA_DIR/lamp/www" || return 1
        if [[ -z "$(ls -A "$DATA_DIR/lamp/www")" ]]; then
            cat > "$DATA_DIR/lamp/www/index.html" <<EOF || return 1
<!doctype html>
<title>LAMP - DEN+</title>
<p>The DEN+ LAMP site is running. Replace the files in $DATA_DIR/lamp/www with your site.</p>
EOF
            chmod 644 "$DATA_DIR/lamp/www/index.html" || return 1
        fi
    fi
    if [[ "$AI_ENABLED" == yes ]]; then
        ai_prepare || return 1
        if [[ ! -f /etc/systemd/system/den-ai-ollama.service ||
            ! -f /etc/systemd/system/den-ai-router.service ||
            ! -f /opt/den-ai/ollama-0.40.13/.verified ]]; then
            ai_install || return 1
        fi
    elif [[ -f "$PLUS_DIR/private/ai-webui.env" ]]; then
        plus_compose stop --timeout 120 || return 1
        if [[ -f /etc/systemd/system/den-ai-router.service ]]; then
            systemctl disable --now den-ai-router.service || return 1
        fi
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
}

inbuxa_prepare() {
    [[ "${INBUXA_ENABLED:-no}" == yes ]] || return 0
    local secrets="$PLUS_DIR/private/inbuxa.env" candidate app_secret oauth_secret saved_webmail_secret saved_oauth_secret
    install -d -m 700 "$PLUS_DIR/private" || return 1
    [[ ! -L "$secrets" ]] || fail 'Inbuxa secret file cannot be a symlink.'
    if [[ ! -e "$secrets" ]]; then
        app_secret="$(openssl rand -hex 32)" || return 1
        oauth_secret="$(openssl rand -hex 32)" || return 1
        candidate="$(mktemp "$PLUS_DIR/private/inbuxa.env.XXXXXX")" || return 1
        (
            umask 077
            printf 'APP_SECRET=%s\nINBUXA_WEBMAIL_CLIENT_SECRET=%s\nOAUTH_CLIENT_SECRET=%s\n' \
                "$app_secret" "$oauth_secret" "$oauth_secret" > "$candidate"
        ) || { rm -f "$candidate"; return 1; }
        install -m 600 "$candidate" "$secrets" || { rm -f "$candidate"; return 1; }
        rm -f "$candidate"
    fi
    [[ -f "$secrets" ]] || fail 'Inbuxa secret path must be a regular file.'
    saved_webmail_secret="$(sed -n 's/^INBUXA_WEBMAIL_CLIENT_SECRET=//p' "$secrets")"
    saved_oauth_secret="$(sed -n 's/^OAUTH_CLIENT_SECRET=//p' "$secrets")"
    [[ "$(wc -l < "$secrets")" == 3 ]] &&
        grep -Eq '^APP_SECRET=[a-f0-9]{64}$' "$secrets" &&
        grep -Eq '^INBUXA_WEBMAIL_CLIENT_SECRET=[a-f0-9]{64}$' "$secrets" &&
        grep -Eq '^OAUTH_CLIENT_SECRET=[a-f0-9]{64}$' "$secrets" &&
        [[ "$saved_webmail_secret" == "$saved_oauth_secret" ]] ||
        fail 'Inbuxa secret file is incomplete; restore it from backup.'
    chmod 600 "$secrets" || return 1
    local directory
    for directory in "$DATA_DIR/mail/inbuxa/config" "$DATA_DIR/mail/inbuxa/data"; do
        [[ ! -L "$DATA_DIR" && ! -L "$DATA_DIR/mail" && ! -L "$DATA_DIR/mail/inbuxa" && ! -L "$directory" ]] ||
            fail 'Inbuxa storage paths cannot be symlinks.'
        install -d -m 750 "$directory" || return 1
        chmod 750 "$directory" && chown 2000:2000 "$directory" || return 1
    done
}

plus_start() {
    nas_start || return 1
    rag_start || return 1
    vidbee_start || return 1
    boinc_start || return 1
    if [[ "$AI_ENABLED" == yes ]]; then
        ai_start || return 1
        plus_compose up -d --wait --wait-timeout 900 openwebui || return 1
    fi
    audiobooks_start
}

plus_stop() {
    nas_stop || return 1
    boinc_stop || return 1
    audiobooks_stop || return 1
    if [[ "$AI_ENABLED" == yes || "${RAG_ENABLED:-no}" == yes || -f "$PLUS_DIR/private/rag.env" ||
        "${VIDBEE_ENABLED:-no}" == yes || -f "$PLUS_DIR/private/vidbee-installed" ]]; then
        plus_compose stop --timeout 120 || return 1
    fi
    ai_stop
}

before_backup() {
    local file="$DATA_DIR/cache/addons/den-plus-backup-state" unit state
    [[ ! -e "$file" ]] || fail 'Unrestored DEN+ backup state exists; run sudo den-plus resume-backup first.'
    local -a units=()
    if [[ "$AUDIOBOOKS_ENABLED" == yes ]]; then units+=(den-audiobooks.timer den-audiobooks.service); fi
    if [[ "$AI_ENABLED" == yes ]]; then units+=(den-ai-ollama.service den-ai-router.service); fi
    if [[ "${NAS_ENABLED:-no}" == yes ]]; then units+=(den-plus-nas-check.timer); fi
    if [[ "${BOINC_ENABLED:-no}" == yes ]]; then units+=(boinc-client.service den-plus-boinc-status.timer); fi
    install -d -m 700 "$DATA_DIR/cache/addons" || return 1
    : > "$file"
    for unit in "${units[@]}"; do
        state="$(systemctl is-active "$unit")" || [[ "$state" == inactive || "$state" == failed || "$state" == activating ]] || return 1
        case "$state" in active|activating) printf '%s\n' "$unit" >> "$file" ;; esac
    done
    if [[ "$AI_ENABLED" == yes || "${RAG_ENABLED:-no}" == yes || "${VIDBEE_ENABLED:-no}" == yes ]]; then
        state="$(plus_compose ps --status running --services)" || return 1
        for unit in rag-db rag-search rag-web rag openwebui vidbee-api vidbee-web; do
            if grep -Fxq "$unit" <<< "$state"; then printf '%s\n' "$unit" >> "$file"; fi
        done
    fi
    plus_stop
}

after_backup() {
    local file="$DATA_DIR/cache/addons/den-plus-backup-state" unit
    [[ -f "$file" ]] || return 0
    while IFS= read -r unit; do
        case "$unit" in
            den-ai-ollama.service|den-ai-router.service) systemctl start "$unit" || return 1 ;;
            den-audiobooks.timer|den-plus-nas-check.timer) systemctl start "$unit" || return 1 ;;
            boinc-client.service|den-plus-boinc-status.timer) systemctl start "$unit" || return 1 ;;
            den-audiobooks.service) systemctl start --no-block "$unit" || return 1 ;;
            rag-search|rag-web|vidbee-api|vidbee-web)
                plus_compose up -d --no-deps --force-recreate --wait --wait-timeout 300 "$unit" || return 1 ;;
            openwebui|rag-db|rag)
                plus_compose start --wait --wait-timeout 900 "$unit" || return 1 ;;
            *) fail "Invalid DEN+ backup-state entry: $unit" ;;
        esac
    done < "$file"
    rm "$file"
}
