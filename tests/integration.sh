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
source "$ROOT/lib/integration.sh"
TEMP="$(mktemp -d)"
trap 'rm -rf "$TEMP"' EXIT
DATA_DIR="$TEMP/data"
PLUS_DIR="$TEMP/plus"
CORE_DIR="$TEMP/core"
DEPLOY_DIR="$PLUS_DIR"
CALLS="$TEMP/calls"
mkdir -p "$DATA_DIR" "$PLUS_DIR/private" "$CORE_DIR/private" "$CORE_DIR/templates"
cp -a "$ROOT/templates" "$PLUS_DIR/"
cp "$CORE_CHECKOUT/templates/merge-routes.jq" "$CORE_DIR/templates/"
cp "$CORE_CHECKOUT/templates/home.html" "$CORE_DIR/templates/"
mkdir -p "$CORE_DIR/docs/images"
cp "$CORE_CHECKOUT/docs/images/mascot.png" "$CORE_DIR/docs/images/"
read_settings "$CORE_CHECKOUT/config/example.env"
read_plus_settings "$ROOT/config/example.env"
[[ "$AI_ENABLED" == no && "$AUDIOBOOKS_ENABLED" == no && "$AUDIOBOOKS_DEVICE" == auto &&
    "$LAMP_ENABLED" == yes && "$INBUXA_ENABLED" == yes ]]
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
    'LAMP_ENABLED=maybe' 'INBUXA_ENABLED=maybe' 'SMTP_BIND_ADDRESS=999.0.0.1' \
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
AI_ENABLED=yes
ai_prepare
cp "$PLUS_DIR/private/ai-webui.env" "$TEMP/secret"
ai_prepare
cmp "$TEMP/secret" "$PLUS_DIR/private/ai-webui.env"
[[ "$(stat -c %a "$PLUS_DIR/private/ai-webui.env")" == 600 ]]
grep -Fxq OLLAMA_KEEP_ALIVE=2m "$PLUS_DIR/private/ai-ollama.env"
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

compose() { printf 'core:%s:%s\n' "$DEPLOY_DIR" "$*" >> "$CALLS"; }
core_compose config --quiet
grep -Fxq "core:$CORE_DIR:config --quiet" "$CALLS"
[[ "$DEPLOY_DIR" == "$PLUS_DIR" ]]
dnsmasq() { printf 'dns:%s\n' "$*" >> "$CALLS"; return "${FAIL_DNS:-0}"; }
systemctl() { printf 'systemctl:%s\n' "$*" >> "$CALLS"; return 0; }
chown() { printf 'chown:%s\n' "$*" >> "$CALLS"; return 0; }
printf '{}\n' > "$CORE_DIR/private/routes-addon.json"
if (claim_integration) >/dev/null 2>&1; then fail 'Overwrote unowned add-on integration.'; fi
rm "$CORE_DIR/private/routes-addon.json"
write_integration
grep -Fq "https://ai.$DOMAIN/" "$CORE_DIR/home/index.html"
jq -e '.title == "DEN+ functions" and any(.features[]; .label == "AI - Open WebUI" and .enabled)' \
    "$CORE_DIR/private/home-addon.json" >/dev/null
! grep -Fq "href=\"https://lamp.$DOMAIN/" "$CORE_DIR/home/index.html"
grep -Fq 'Other features (not enabled)' "$CORE_DIR/home/index.html"
jq -e '.http.routers.ai.middlewares == ["private","headers"] and .http.services.ai.loadBalancer.servers[0].url == "http://172.30.44.1:28413"' "$CORE_DIR/routes.json" >/dev/null
grep -Fxq "host-record=ai.$DOMAIN,$LAN_IP" "$CORE_DIR/private/dnsmasq.conf"
[[ -f "$CORE_DIR/private/addon-hook" ]]
write_integration
ln -s /nonexistent "$CORE_DIR/private/test-link"
mv "$CORE_DIR/private/test-link" "$CORE_DIR/private/dns-addon.conf"
if (claim_integration) >/dev/null 2>&1; then fail 'Accepted symlink integration artifact.'; fi
rm "$CORE_DIR/private/dns-addon.conf"
write_integration
: > "$CALLS"
if FAIL_DNS=1 write_integration >/dev/null 2>&1; then fail 'DNS validation failure returned success.'; fi
! grep -Fxq systemctl:restart\ den-dns.service "$CALLS"
AI_ENABLED=no
AUDIOBOOKS_ENABLED=yes
LAMP_ENABLED=yes
INBUXA_ENABLED=yes
write_integration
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
