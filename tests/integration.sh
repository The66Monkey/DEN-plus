#!/usr/bin/env bash
# shellcheck disable=SC2034
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CORE_CHECKOUT="${DEN_CORE_CHECKOUT:-$ROOT/../DEN}"
[[ -f "$CORE_CHECKOUT/lib/core.sh" ]] || { echo 'Set DEN_CORE_CHECKOUT to a core DEN 1.2.0+ checkout.' >&2; exit 1; }
# shellcheck source=/dev/null
source "$CORE_CHECKOUT/lib/core.sh"
# shellcheck source=/dev/null
source "$CORE_CHECKOUT/lib/deploy.sh"
source "$ROOT/lib/core.sh"
source "$ROOT/lib/ai.sh"
source "$ROOT/lib/rag.sh"
source "$ROOT/lib/nas.sh"
source "$ROOT/lib/audiobooks.sh"
source "$ROOT/lib/matrix.sh"
source "$ROOT/lib/boinc.sh"
source "$ROOT/lib/vidbee.sh"
source "$ROOT/lib/integration.sh"
TEMP="$(mktemp -d)"
trap 'rm -rf "$TEMP"' EXIT
DATA_DIR="$TEMP/data"
PLUS_DIR="$TEMP/plus"
CORE_DIR="$TEMP/core"
DEPLOY_DIR="$PLUS_DIR"
CALLS="$TEMP/calls"
mkdir -p "$DATA_DIR" "$PLUS_DIR/private" "$CORE_DIR/private" "$CORE_DIR/templates"
mkdir -p "$CORE_DIR/lib/hosts"
cp "$CORE_CHECKOUT/lib/hosts/fedora.sh" "$CORE_DIR/lib/hosts/fedora.sh"
cp "$CORE_CHECKOUT/lib/torrent-vpn.sh" "$CORE_DIR/lib/torrent-vpn.sh"
cp -a "$ROOT/templates" "$PLUS_DIR/"
cp "$CORE_CHECKOUT/templates/merge-routes.jq" "$CORE_DIR/templates/"
cp "$CORE_CHECKOUT/templates/home.html" "$CORE_DIR/templates/"
mkdir -p "$CORE_DIR/docs/images"
cp "$CORE_CHECKOUT/docs/images/mascot.png" "$CORE_DIR/docs/images/"
read_settings "$CORE_CHECKOUT/config/example.env"
read_plus_settings "$ROOT/config/example.env"
[[ "$AI_ENABLED" == no && "$AUDIOBOOKS_ENABLED" == no && "$AUDIOBOOKS_DEVICE" == auto &&
    "$LAMP_ENABLED" == yes && "$INBUXA_ENABLED" == yes && "$BOINC_ENABLED" == no ]]
(
    CORE_DIR="$TEMP/compat"
    mkdir -p "$CORE_DIR/lib/hosts"
    touch "$CORE_DIR/.env"
    printf '%s\n' 'addon_hook prepare' > "$CORE_DIR/lib/deploy.sh"
    if (require_core) >"$TEMP/error" 2>&1; then fail 'Accepted core without add-on homepage support.'; fi
    grep -Fq 'lacks add-on homepage support' "$TEMP/error"
    printf '%s\n' 'home-addon.json' >> "$CORE_DIR/lib/deploy.sh"
    require_core
    : > "$CORE_DIR/lib/hosts/fedora.sh"
    if (require_plus_core) >"$TEMP/error" 2>&1; then fail 'Accepted core without mail ingress support.'; fi
    grep -Fq 'lacks add-on ingress support' "$TEMP/error"
    printf '%s\n' 'ingress-addon.conf' > "$CORE_DIR/lib/hosts/fedora.sh"
    require_plus_core
    VIDBEE_ENABLED=yes
    if (require_plus_core) >"$TEMP/error" 2>&1; then fail 'Accepted core without VPN hook support.'; fi
    grep -Fq 'add-on VPN change hooks' "$TEMP/error"
    printf '%s\n' 'addon-vpn-hook' > "$CORE_DIR/lib/torrent-vpn.sh"
    require_plus_core
)
(
    printf 'INBUXA_PROXY_SUBNET=10.42.17.248/29\n' > "$TEMP/proxy-settings"
    read_plus_settings "$TEMP/proxy-settings"
    [[ "$INBUXA_PROXY_IP" == 10.42.17.250 && "$INBUXA_MAIL_IP" == 10.42.17.251 ]]
)
printf '\n' > "$TEMP/empty-settings"
read_plus_settings "$TEMP/empty-settings"
[[ "$LAMP_ENABLED" == yes && "$INBUXA_ENABLED" == yes ]]
printf 'LAMP_ENABLED=no\nINBUXA_ENABLED=no\n' > "$TEMP/disabled-settings"
read_plus_settings "$TEMP/disabled-settings"
[[ "$LAMP_ENABLED" == no && "$INBUXA_ENABLED" == no ]]
read_plus_settings "$ROOT/config/example.env"
LAMP_ENABLED=no
INBUXA_ENABLED=no
for invalid in 'AI_ENABLED=maybe' 'AI_MODEL=bad model' 'DOMAIN=example.net' \
    'RAG_ENABLED=maybe' 'RAG_WEB_ENABLED=yes' 'NAS_ENABLED=maybe' 'NAS_ENABLED=yes' \
    'NAS_SERVER=8.8.8.8' 'NAS_SERVER=192.168.50.999' 'NAS_SHARE=../media' \
    'NAS_SHARE=media,guest' 'NAS_UID=012' 'NAS_GID=-1' \
    'AI_REMOTE_OLLAMA_URL=http://192.168.1.2:11434' 'AI_REMOTE_OLLAMA_URL=http://127.0.0.1:65536' \
    'AI_REMOTE_OLLAMA_URL=http://127.0.0.1:11435' 'AUDIOBOOKS_DEVICE=gpu' \
    'LAMP_ENABLED=maybe' 'INBUXA_ENABLED=maybe' 'MATRIX_ENABLED=maybe' 'VIDBEE_ENABLED=maybe' \
    'BOINC_ENABLED=maybe' 'BOINC_RUSTICL_ENABLE=radeonsi;bad' 'SMTP_BIND_ADDRESS=999.0.0.1' \
    'INBUXA_PROXY_SUBNET=8.8.8.0/29' 'INBUXA_PROXY_SUBNET=192.168.1.1/29' 'INBUXA_PROXY_SUBNET=192.168.1.0/24' \
    'SMTP_PORT=65536' 'INBUXA_SETUP_PORT=25' \
    'NVIDIA_POWER_LIMIT_W=5' 'NVIDIA_GPU_ID=invalid'; do
    printf '%s\n' "$invalid" > "$TEMP/settings"
    if (read_plus_settings "$TEMP/settings") >"$TEMP/error" 2>&1; then fail "Accepted invalid setting: $invalid"; fi
    [[ -s "$TEMP/error" ]]
done
printf 'AI_ENABLED=no\nAI_ENABLED=yes\n' > "$TEMP/settings"
if (read_plus_settings "$TEMP/settings") >/dev/null 2>&1; then fail 'Accepted duplicate setting.'; fi
read_plus_settings "$ROOT/config/example.env"
LAMP_ENABLED=no
INBUXA_ENABLED=no
MATRIX_ENABLED=yes
mkdir -p "$DATA_DIR/matrix"
if (matrix_prepare) >"$TEMP/error" 2>&1; then fail 'Accepted incomplete Matrix data.'; fi
grep -Fq 'Matrix data is incomplete' "$TEMP/error"
mkdir -p "$DATA_DIR/matrix/"{synapse,bridge,element}
printf 'saved\n' | tee "$DATA_DIR/matrix/synapse/homeserver.yaml" \
    "$DATA_DIR/matrix/bridge/config.yaml" "$DATA_DIR/matrix/bridge/registration.yaml" \
    "$DATA_DIR/matrix/private.env" >/dev/null
printf '{"default_server_config":{"m.homeserver":{"base_url":"https://matrix.%s"}}}\n' "$DOMAIN" \
    > "$DATA_DIR/matrix/element/config.json"
docker() {
    printf '%s\n' "$*" >> "$CALLS"
    case "$1 $2" in
        'image inspect') [[ "${IMAGE_PRESENT:-yes}" == yes ]] ;;
        'build -t') [[ "${FAIL_BUILD:-no}" != yes ]] ;;
        *) return 1 ;;
    esac
}
matrix_prepare
! grep -q '^build ' "$CALLS" || fail 'Rebuilt the existing Matrimail image.'
IMAGE_PRESENT=no matrix_prepare
grep -Fq 'build -t den-plus-matrimail:1.9.3-quicklogin1' "$CALLS" || fail 'Missing Matrimail image was not built.'
if (IMAGE_PRESENT=no FAIL_BUILD=yes matrix_prepare) >"$TEMP/error" 2>&1; then fail 'Accepted a failed Matrimail build.'; fi
grep -Fq 'Could not build the Matrimail image' "$TEMP/error"
unset -f docker
if (DOMAIN=other.example matrix_prepare) >"$TEMP/error" 2>&1; then fail 'Accepted a changed Matrix server name.'; fi
grep -Fq 'Matrix server name differs' "$TEMP/error"
MATRIX_ENABLED=no
AI_ENABLED=yes
ai_prepare
cp "$PLUS_DIR/private/ai-webui.env" "$TEMP/secret"
ai_prepare
cmp "$TEMP/secret" "$PLUS_DIR/private/ai-webui.env"
[[ "$(stat -c %a "$PLUS_DIR/private/ai-webui.env")" == 600 ]]
grep -Fxq OLLAMA_KEEP_ALIVE=2m "$PLUS_DIR/private/ai-ollama.env"
grep -Fxq LOCAL_OLLAMA_URL=http://127.0.0.1:11435 "$PLUS_DIR/private/ai-router.env"
grep -Fxq FALLBACK_MODEL=llama3.2:3b "$PLUS_DIR/private/ai-router.env"
AI_REMOTE_OLLAMA_URL=http://127.0.0.1:11434
ai_prepare
grep -Fxq REMOTE_OLLAMA_URL=http://127.0.0.1:11434 "$PLUS_DIR/private/ai-router.env"
AI_REMOTE_OLLAMA_URL=
ai_prepare
printf 'broken\n' > "$PLUS_DIR/private/ai-webui.env"
if (ai_prepare) >/dev/null 2>&1; then fail 'Regenerated broken existing credentials.'; fi
cp "$TEMP/secret" "$PLUS_DIR/private/ai-webui.env"
mv "$PLUS_DIR/private/ai-webui.env" "$TEMP/saved-secret"
touch "$DATA_DIR/ai/webui/existing-database"
if (ai_prepare) >/dev/null 2>&1; then fail 'Generated fresh credentials over existing WebUI data.'; fi
mv "$TEMP/saved-secret" "$PLUS_DIR/private/ai-webui.env"
curl() { return 1; }
if (ai_install_runtime "$TEMP/runtime") >"$TEMP/error" 2>&1; then fail 'Ollama download failure returned success.'; fi
grep -Fq 'Could not download, verify or extract' "$TEMP/error"
[[ ! -f "$TEMP/runtime/.verified" ]]
unset -f curl
mkdir -p "$TEMP/verified-runtime/bin"
touch "$TEMP/verified-runtime/.verified" "$TEMP/verified-runtime/bin/ollama"
chmod 700 "$TEMP/verified-runtime/bin"
chmod 600 "$TEMP/verified-runtime/bin/ollama"
ai_install_runtime "$TEMP/verified-runtime"
[[ "$(stat -c %a "$TEMP/verified-runtime/bin")" == 755 ]]
[[ "$(stat -c %a "$TEMP/verified-runtime/bin/ollama")" == 644 ]]

(
    NVIDIA_POWER_LIMIT_W=
    ! nvidia_power_policy_present "$TEMP/power-policy"
    NVIDIA_POWER_LIMIT_W=100
    nvidia_power_policy_present "$TEMP/power-policy"
    NVIDIA_POWER_LIMIT_W=
    touch "$TEMP/power-policy"
    nvidia_power_policy_present "$TEMP/power-policy"
)
(
    CALLS="$TEMP/power-calls"
    install() {
        printf '%s\n' "$*" >> "$CALLS"
        [[ "${FAIL_POWER_DROPIN:-no}" != yes || "$*" != *den-ollama-gpu-ready.conf* ]]
    }
    restorecon() { :; }
    systemctl() { :; }
    nvidia_power_policy_present() { [[ "$POWER_POLICY" == yes ]]; }
    nvidia-smi() { return 1; }
    NVIDIA_POWER_LIMIT_W=
    POWER_POLICY=no
    : > "$CALLS"
    configure_nvidia_power
    ! grep -Fq den-ollama-gpu-ready.conf "$CALLS" || fail 'Unconfigured NVIDIA policy affected Ollama.'
    POWER_POLICY=yes
    : > "$CALLS"
    configure_nvidia_power
    grep -Fq 'den-ollama-gpu-ready.conf /etc/systemd/system/den-ai-ollama.service.d/den-plus-gpu.conf' "$CALLS"
    if FAIL_POWER_DROPIN=yes configure_nvidia_power; then fail 'Accepted a failed GPU dependency install.'; fi
    NVIDIA_POWER_LIMIT_W=100
    : > "$CALLS"
    if (configure_nvidia_power) >"$TEMP/error" 2>&1; then fail 'Accepted an unavailable configured NVIDIA GPU.'; fi
    grep -Fq den-ollama-gpu-ready.conf "$CALLS"
)
! grep -Eq '^Requires=.*den-nvidia-power.service' "$ROOT/templates/systemd/den-ai-ollama.service" ||
    fail 'Default Ollama service requires NVIDIA.'
grep -Fxq 'Requires=den-nvidia-power.service' "$ROOT/templates/systemd/den-ollama-gpu-ready.conf"
grep -Fxq 'After=den-nvidia-power.service' "$ROOT/templates/systemd/den-ollama-gpu-ready.conf"

compose() { printf 'core:%s:%s\n' "$DEPLOY_DIR" "$*" >> "$CALLS"; }
core_compose config --quiet
grep -Fxq "core:$CORE_DIR:config --quiet" "$CALLS"
[[ "$DEPLOY_DIR" == "$PLUS_DIR" ]]
dnsmasq() { printf 'dns:%s\n' "$*" >> "$CALLS"; return "${FAIL_DNS:-0}"; }
validate_inbuxa_network() { :; }
systemctl() {
    printf 'systemctl:%s\n' "$*" >> "$CALLS"
    if [[ "$*" == 'restart den-dns.service' && "${FAIL_DNS_RESTART:-no}" == yes &&
        ! -e "$TEMP/dns-restart-failed" ]]; then
        touch "$TEMP/dns-restart-failed"
        return 1
    fi
}
configure_network_guard() { printf 'firewall:%s\n' "$DEPLOY_DIR" >> "$CALLS"; }
chown() { printf 'chown:%s\n' "$*" >> "$CALLS"; return 0; }
printf '{}\n' > "$CORE_DIR/private/routes-addon.json"
if (claim_integration) >/dev/null 2>&1; then fail 'Overwrote unowned add-on integration.'; fi
rm "$CORE_DIR/private/routes-addon.json"
if (FAIL_DNS=1 write_integration) >"$TEMP/error" 2>&1; then fail 'Accepted failed initial DNS validation.'; fi
[[ ! -e "$CORE_DIR/private/den-plus-owner" && ! -e "$CORE_DIR/private/compose-addon.yml" &&
   ! -e "$CORE_DIR/private/addon-hook" && ! -e "$CORE_DIR/routes.json" ]]
grep -Fq 'previous core configuration was restored' "$TEMP/error"
write_integration
grep -Fq "https://ai.$DOMAIN/" "$CORE_DIR/home/index.html"
jq -e '.title == "DEN+ functions" and any(.features[]; .label == "AI - Open WebUI" and .enabled)' \
    "$CORE_DIR/private/home-addon.json" >/dev/null
jq -e 'any(.features[]; .label == "Retrieval and memory" and
    .url == "https://github.com/The66Monkey/DEN-plus/blob/main/docs/retrieval.md")' \
    "$CORE_DIR/private/home-addon.json" >/dev/null
jq -e '[.features[] | select(.group == "inbuxa") | .enabled] == [false, false]' \
    "$CORE_DIR/private/home-addon.json" >/dev/null
INBUXA_ENABLED=yes
write_homepage_integration
jq -e '[.features[] | select(.group == "inbuxa") | {enabled, url}] ==
    [{enabled:true, url:("https://webmail." + $domain + "/")},
     {enabled:true, url:("https://admin." + $domain + "/")}]' --arg domain "$DOMAIN" \
    "$CORE_DIR/private/home-addon.json" >/dev/null
grep -Fq "href=\"https://webmail.$DOMAIN/\"" "$CORE_DIR/home/index.html"
grep -Fq "href=\"https://admin.$DOMAIN/\"" "$CORE_DIR/home/index.html"
grep -Fq 'class="service-group"' "$CORE_DIR/home/index.html"
INBUXA_ENABLED=no
! grep -Fq BOINC "$CORE_DIR/home/index.html" || fail 'Disabled BOINC is advertised on the homepage.'
BOINC_ENABLED=yes
mkdir -p "$DATA_DIR/cache/addons"
printf '{"summary":"Running | GPU 70 C | Checked 2026-12-17 14:36 UTC"}\n' \
    > "$DATA_DIR/cache/addons/den-plus-boinc-status.json"
write_homepage_integration
grep -Fq "https://home.$DOMAIN/boinc/" "$CORE_DIR/home/index.html"
grep -Fq 'Running | GPU 70 C | Checked 2026-12-17 14:36 UTC' "$CORE_DIR/home/index.html"
BOINC_ENABLED=no
write_homepage_integration
! grep -Fq BOINC "$CORE_DIR/home/index.html" || fail 'Disabled BOINC retained its homepage card.'
! grep -Fq "href=\"https://lamp.$DOMAIN/" "$CORE_DIR/home/index.html"
grep -Fq 'Other features (not enabled)' "$CORE_DIR/home/index.html"
jq -e '.http.routers.ai.middlewares == ["private","headers"] and .http.services.ai.loadBalancer.servers[0].url == "http://172.30.44.1:28413"' "$CORE_DIR/routes.json" >/dev/null
grep -Fxq "host-record=ai.$DOMAIN,$LAN_IP" "$CORE_DIR/private/dnsmasq.conf"
[[ -f "$CORE_DIR/private/addon-hook" ]]
MATRIX_ENABLED=yes
write_integration
jq -e '.http.routers["matrix-web"].middlewares == ["private","headers"] and
    .http.routers["matrix-api"].middlewares == ["private","headers"] and
    (.http.routers["matrix-api"].rule | contains("PathPrefix(`/.well-known/matrix`)")) and
    .http.services["matrix-web"].loadBalancer.servers[0].url == "http://matrix-element:80" and
    .http.services["matrix-api"].loadBalancer.servers[0].url == "http://matrix-synapse:8008"' \
    "$CORE_DIR/routes.json" >/dev/null
grep -Fq "href=\"https://matrix.$DOMAIN/\"" "$CORE_DIR/home/index.html"
grep -Fxq "host-record=matrix.$DOMAIN,$LAN_IP" "$CORE_DIR/private/dnsmasq.conf"
grep -Fq 'matrix-matrimail:' "$CORE_DIR/private/compose-addon.yml"
MATRIX_ENABLED=no
write_integration
if grep -Fq "href=\"https://matrix.$DOMAIN/\"" "$CORE_DIR/home/index.html"; then
    fail 'Disabled Matrix still appears on the homepage.'
fi
if grep -Fq 'matrix-matrimail:' "$CORE_DIR/private/compose-addon.yml"; then
    fail 'Disabled Matrix is still in the core Compose project.'
fi
VIDBEE_ENABLED=yes
mv "$CORE_DIR/lib/torrent-vpn.sh" "$TEMP/torrent-vpn.sh"
if (write_integration) >"$TEMP/error" 2>&1; then fail 'Enabled VidBee without core VPN hooks.'; fi
grep -Fq 'requires a core DEN release with add-on VPN change hooks' "$TEMP/error"
mv "$TEMP/torrent-vpn.sh" "$CORE_DIR/lib/torrent-vpn.sh"
write_integration
jq -e '.http.routers.vidbee.middlewares == ["private","headers"] and
    (.http.routers.vidbee.rule | contains("HeaderRegexp(`Origin`, `.+`)")) and
    (.http.routers.vidbee.rule | contains("Header(`Origin`, `https://vidbee." + $domain + "`)")) and
    (.http.routers.vidbee.rule | contains("HeaderRegexp(`Sec-Fetch-Site`, `^(cross-site|same-site)$`)")) and
    .http.services.vidbee.loadBalancer.servers[0].url == "http://172.30.44.1:28417"' \
    --arg domain "$DOMAIN" "$CORE_DIR/routes.json" >/dev/null
grep -Fq "href=\"https://vidbee.$DOMAIN/\"" "$CORE_DIR/home/index.html"
grep -Fxq "host-record=vidbee.$DOMAIN,$LAN_IP" "$CORE_DIR/private/dnsmasq.conf"
[[ -f "$CORE_DIR/private/addon-vpn-hook" ]]
VIDBEE_ENABLED=no
write_integration
[[ ! -e "$CORE_DIR/private/addon-vpn-hook" ]]
! grep -Fq "href=\"https://vidbee.$DOMAIN/\"" "$CORE_DIR/home/index.html"
ln -s /nonexistent "$CORE_DIR/private/test-link"
mv "$CORE_DIR/private/test-link" "$CORE_DIR/private/dns-addon.conf"
if (claim_integration) >/dev/null 2>&1; then fail 'Accepted symlink integration artifact.'; fi
rm "$CORE_DIR/private/dns-addon.conf"
write_integration
: > "$CALLS"
cp "$CORE_DIR/private/compose-addon.yml" "$TEMP/previous-compose"
cp "$CORE_DIR/private/routes-addon.json" "$TEMP/previous-routes"
cp "$CORE_DIR/private/dnsmasq.conf" "$TEMP/previous-dns"
if (LAMP_ENABLED=yes FAIL_DNS=1 write_integration) >/dev/null 2>&1; then fail 'DNS validation failure returned success.'; fi
! grep -Fxq systemctl:restart\ den-dns.service "$CALLS"
cmp "$TEMP/previous-compose" "$CORE_DIR/private/compose-addon.yml"
cmp "$TEMP/previous-routes" "$CORE_DIR/private/routes-addon.json"
cmp "$TEMP/previous-dns" "$CORE_DIR/private/dnsmasq.conf"
: > "$CALLS"
if (LAMP_ENABLED=yes FAIL_DNS_RESTART=yes write_integration) >/dev/null 2>&1; then
    fail 'DNS restart failure returned success.'
fi
[[ "$(grep -c '^systemctl:restart den-dns.service$' "$CALLS")" == 2 ]]
cmp "$TEMP/previous-compose" "$CORE_DIR/private/compose-addon.yml"
cmp "$TEMP/previous-dns" "$CORE_DIR/private/dnsmasq.conf"
AI_ENABLED=no
AUDIOBOOKS_ENABLED=yes
LAMP_ENABLED=yes
INBUXA_ENABLED=yes
write_integration
grep -Fxq "$LAN_IP $SMTP_PORT" "$CORE_DIR/private/ingress-addon.conf"
grep -Fxq "$LAN_IP $MAILBOX_SUBMISSION_PORT" "$CORE_DIR/private/ingress-addon.conf"
grep -Fxq "$LAN_IP $MAILBOX_IMAPS_PORT" "$CORE_DIR/private/ingress-addon.conf"
grep -Fxq "firewall:$CORE_DIR" "$CALLS"
SMTP_BIND_ADDRESS=192.168.50.42
write_mail_ingress
grep -Fxq "192.168.50.42 $SMTP_PORT" "$CORE_DIR/private/ingress-addon.conf"
cp "$CORE_DIR/private/ingress-addon.conf" "$TEMP/previous-ingress"
configure_network_guard() { return 1; }
SMTP_PORT=2525
if (write_mail_ingress) >"$TEMP/error" 2>&1; then fail 'Accepted firewall reload failure.'; fi
cmp "$TEMP/previous-ingress" "$CORE_DIR/private/ingress-addon.conf"
configure_network_guard() { printf 'firewall:%s\n' "$DEPLOY_DIR" >> "$CALLS"; }
SMTP_BIND_ADDRESS=0.0.0.0
SMTP_PORT=25
write_mail_ingress
! jq -e '.http.routers.ai' "$CORE_DIR/routes.json" >/dev/null
! grep -Fq "href=\"https://ai.$DOMAIN/" "$CORE_DIR/home/index.html"
grep -Fq "href=\"https://lamp.$DOMAIN/" "$CORE_DIR/home/index.html"
jq -e '.http.routers.lamp.rule == "Host(`lamp.home.example.net`)" and
    .http.services.lamp.loadBalancer.servers[0].url == "http://lamp:80" and
    .http.routers["inbuxa-admin"].middlewares == ["private","headers"] and
    .http.services["inbuxa-admin"].loadBalancer.servers[0].url == "http://inbuxa-admin:8080" and
    .http.services["inbuxa-webmail"].loadBalancer.servers[0].url == "http://inbuxa-webmail:8080" and
    .tcp.routers["inbuxa-mail"].tls.passthrough == true and
    (.tcp.routers["inbuxa-mail"].rule | contains("HostSNI(`mx.home.example.net`)"))' "$CORE_DIR/routes.json" >/dev/null
grep -Fq 'image: php:8.3-apache' "$CORE_DIR/private/compose-addon.yml"
grep -Fq 'image: registry.coffeylabs.org/inbuxa/inbuxa-server:latest' "$CORE_DIR/private/compose-addon.yml"
grep -Fq 'name: den-plus-mail-proxy' "$CORE_DIR/private/compose-addon.yml"
grep -Fq 'INBUXA_WEBMAIL_CLIENT_SECRET=' "$PLUS_DIR/private/inbuxa.env"
grep -Fq 'APP_SECRET=' "$PLUS_DIR/private/inbuxa.env"
grep -Fxq "host-record=lamp.$DOMAIN,$LAN_IP" "$CORE_DIR/private/dnsmasq.conf"
grep -Fxq "host-record=mx.$DOMAIN,$LAN_IP" "$CORE_DIR/private/dnsmasq.conf"
grep -Fxq "host-record=autoconfig.$DOMAIN,$LAN_IP" "$CORE_DIR/private/dnsmasq.conf"
jq -e '.tcp.services["inbuxa-mail"].loadBalancer.servers[0].address == "inbuxa-mail-proxy:8443" and
    .tcp.serversTransports["inbuxa-proxy"].proxyProtocol.version == 2' "$CORE_DIR/private/routes-addon.json" >/dev/null
grep -Fq /mnt/audiobook-inbox "$CORE_DIR/private/compose-addon.yml"
grep -Fxq "$DATA_DIR/media/.audiobooks-work" "$CORE_DIR/private/backup-excludes"
LAMP_ENABLED=no
INBUXA_ENABLED=no
write_mail_ingress
[[ ! -s "$CORE_DIR/private/ingress-addon.conf" ]]

MODE=number
core_compose() {
    printf 'nextcloud:%s\n' "$*" >> "$CALLS"
    case "$*" in
        *files_external:list*) printf '[]\n' ;;
        *files_external:create*)
            case "$MODE" in number) printf '7\n' ;; array) printf '[{"mount_id":7}]\n' ;; invalid) printf '{}\n' ;; esac ;;
    esac
}
for MODE in number array; do
    : > "$CALLS"
    audiobooks_nextcloud
    grep -Fq 'files_external:verify 7' "$CALLS"
done
MODE=invalid
if audiobooks_nextcloud >"$TEMP/error" 2>&1; then fail 'Accepted malformed Nextcloud mount response.'; fi
grep -Fq 'Unexpected Nextcloud mount response' "$TEMP/error"
AI_ENABLED=yes
AUDIOBOOKS_ENABLED=no
install() { printf 'install:%s\n' "$*" >> "$CALLS"; }
configure_nvidia_power() { printf 'power\n' >> "$CALLS"; }
ai_prepare() { printf 'ai-prepare\n' >> "$CALLS"; }
ai_install() { printf 'ai-install\n' >> "$CALLS"; }
: > "$CALLS"
plus_prepare
grep -Fxq power "$CALLS"
[[ "$(grep -n '^power$' "$CALLS" | cut -d: -f1)" -lt "$(grep -n '^ai-prepare$' "$CALLS" | cut -d: -f1)" ]]
grep -Fxq 'After=akmods.service' "$ROOT/templates/systemd/den-gpu-ready.conf"
grep -Fxq 'Wants=akmods.service' "$ROOT/templates/systemd/den-gpu-ready.conf"
grep -Fq 'After=akmods.service ' "$ROOT/templates/systemd/den-nvidia-power.service"
printf 'DEN+ settings, stable secrets, core delegation, integration ownership, DNS failure and Nextcloud checks passed.\n'
