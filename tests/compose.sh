#!/usr/bin/env bash
# shellcheck disable=SC2034
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$ROOT/lib/core.sh"
source "$ROOT/lib/integration.sh"
# shellcheck source=/dev/null
source "${DEN_CORE_CHECKOUT:-$ROOT/../DEN}/lib/core.sh"
fail() { printf '%s\n' "$*" >&2; exit 1; }
TEMP="$(mktemp -d)"
trap 'rm -rf "$TEMP"' EXIT
PLUS_DIR="$TEMP/plus"
CORE_DIR="$TEMP/core"
DATA_DIR="$TEMP/data"
mkdir -p "$PLUS_DIR/private" "$CORE_DIR" "$DATA_DIR"
cp -a "$ROOT/templates" "$PLUS_DIR/"
cp "$ROOT/config/example.env" "$PLUS_DIR/.env"
printf 'DOMAIN=home.example.net\nEMAIL=admin@example.net\n' > "$CORE_DIR/.env"
export DOMAIN=home.example.net
printf 'WEBUI_SECRET_KEY=test-only\nWEBUI_ADMIN_EMAIL=admin@example.net\nWEBUI_ADMIN_PASSWORD=test-only\n' > "$PLUS_DIR/private/ai-webui.env"
plus_compose config --format json > "$TEMP/local.json"
jq -e '.name == "den-plus" and (.services | keys == ["openwebui"]) and
    .services.openwebui.network_mode == "host" and .services.openwebui.ports == null and
    .services.openwebui.environment.HOST == "172.30.44.1" and
    .services.openwebui.environment.PORT == "28413" and
    .services.openwebui.environment.OLLAMA_BASE_URLS == "http://127.0.0.1:11436" and
    .services.openwebui.environment.ENABLE_OPENAI_API == "false" and
    (.services.openwebui.image | test("@sha256:[a-f0-9]{64}$")) and
    .services.openwebui.healthcheck != null' "$TEMP/local.json" >/dev/null
sed -i 's|^AI_REMOTE_OLLAMA_URL=.*|AI_REMOTE_OLLAMA_URL=http://127.0.0.1:11434|' "$PLUS_DIR/.env"
plus_compose config --format json > "$TEMP/remote.json"
jq -e '.services.openwebui.environment.OLLAMA_BASE_URLS == "http://127.0.0.1:11436"' "$TEMP/remote.json" >/dev/null
read_plus_settings "$PLUS_DIR/.env"
LAMP_ENABLED=yes
INBUXA_ENABLED=yes
NAS_ENABLED=yes
chown() { :; }
inbuxa_prepare
write_compose_integration "$TEMP/addon.yml"
cat > "$TEMP/base.yml" <<'EOF'
name: den
services:
  torrent-vpn:
    image: qmcgaw/gluetun:v3
    networks: [home]
  traefik:
    image: traefik:v3
    networks:
      home:
        ipv4_address: 172.30.44.2
  jellyfin:
    image: jellyfin/jellyfin:latest
networks:
  home:
    ipam:
      config:
        - subnet: 172.30.44.0/24
EOF
docker compose --project-name den --env-file "$PLUS_DIR/.env" \
    -f "$TEMP/base.yml" -f "$TEMP/addon.yml" config --format json > "$TEMP/services.json"
jq -e '.services.lamp.image == "php:8.3-apache" and
    .services["inbuxa-mail"].image == "registry.coffeylabs.org/inbuxa/inbuxa-server:latest" and
    .services["inbuxa-admin"].image == "registry.coffeylabs.org/inbuxa/inbuxa-admin:latest" and
    .services["inbuxa-admin"].healthcheck.test == ["CMD","wget","-q","--spider","http://127.0.0.1:8080/"] and
    .services["inbuxa-webmail"].image == "registry.coffeylabs.org/inbuxa/inbuxa-webmail:latest" and
    (.services["inbuxa-mail"].ports | any(.[]; if type == "string" then contains(":25:25") else .target == 25 and .published == "25" end)) and
    (.services["inbuxa-mail"].ports | any(.[]; if type == "string" then contains(":465:465") else .target == 465 and .published == "465" end)) and
    (.services["inbuxa-mail"].ports | any(.[]; if type == "string" then contains(":993:993") else .target == 993 and .published == "993" end)) and
    (.services["inbuxa-mail"].ports | any(.[]; if type == "string" then contains("127.0.0.1:18082:8080") else .target == 8080 and .published == "18082" and .host_ip == "127.0.0.1" end)) and
    .services["inbuxa-mail"].environment.INBUXA_ADMIN_URL == "https://admin.home.example.net" and
    .services["inbuxa-mail"].environment.INBUXA_WEBMAIL_URL == "https://webmail.home.example.net" and
    .services["inbuxa-webmail"].environment.PUBLIC_URL == "https://webmail.home.example.net" and
    .services["inbuxa-webmail"].environment.MAIL_SERVER_URL == "https://mx.home.example.net" and
    .services["inbuxa-admin"].environment.API_BASE_URL == "https://mx.home.example.net"' "$TEMP/services.json" >/dev/null
jq -e '.services.traefik.networks.home.ipv4_address == "172.30.44.2" and
    .services.traefik.networks["den-plus-mail-proxy"].ipv4_address == "172.31.254.2" and
    .services["inbuxa-mail"].networks["den-plus-mail-proxy"].aliases == ["inbuxa-mail-proxy"] and
    .networks["den-plus-mail-proxy"].internal == true' "$TEMP/services.json" >/dev/null
printf 'INBUXA_PROXY_SUBNET=10.42.17.248/29\n' > "$TEMP/custom-subnet.env"
read_plus_settings "$TEMP/custom-subnet.env"
write_compose_integration "$TEMP/custom-subnet.yml"
docker compose --project-name den --env-file "$PLUS_DIR/.env" \
    -f "$TEMP/base.yml" -f "$TEMP/custom-subnet.yml" config --format json > "$TEMP/custom-subnet.json"
jq -e '.services.traefik.networks["den-plus-mail-proxy"].ipv4_address == "10.42.17.250" and
    .services["inbuxa-mail"].networks["den-plus-mail-proxy"].ipv4_address == "10.42.17.251" and
    .services["inbuxa-mail"].environment.INBUXA_HTTP_TRUSTED_PROXIES == "10.42.17.250" and
    .networks["den-plus-mail-proxy"].ipam.config[0].subnet == "10.42.17.248/29"' "$TEMP/custom-subnet.json" >/dev/null
read_plus_settings "$PLUS_DIR/.env"
NAS_ENABLED=yes
jq -e '.services.jellyfin.volumes[0].source == "/mnt/den-nas" and
    .services.jellyfin.volumes[0].target == "/nas" and
    .services.jellyfin.volumes[0].read_only == true and
    .services.jellyfin.volumes[0].bind.propagation == "rslave"' "$TEMP/services.json" >/dev/null
RAG_ENABLED=yes
RAG_WEB_ENABLED=yes
sed -i -e 's/^RAG_ENABLED=.*/RAG_ENABLED=yes/' -e 's/^RAG_WEB_ENABLED=.*/RAG_WEB_ENABLED=yes/' "$PLUS_DIR/.env"
printf 'RAG_API_TOKEN=test-only\nPOSTGRES_PASSWORD=test-only\n' > "$PLUS_DIR/private/rag.env"
printf 'POSTGRES_PASSWORD=test-only\n' > "$PLUS_DIR/private/rag-db.env"
printf 'RAG_API_TOKEN=test-only\n' > "$PLUS_DIR/private/rag-web.env"
printf 'use_default_settings: true\n' > "$PLUS_DIR/private/rag-searxng.yml"
plus_compose config --format json > "$TEMP/rag.json"
jq -e '.services.rag.network_mode == "host" and
    .services["rag-db"].ports[0].host_ip == "127.0.0.1" and
    .services["rag-vpn"] == null and
    .services["rag-web"].network_mode == "container:den-torrent-vpn-1" and
    .services["rag-search"].network_mode == "container:den-torrent-vpn-1" and
    .services.rag.environment.HF_HUB_OFFLINE == "1" and
    (.services["rag-db"].image | test("@sha256:[a-f0-9]{64}$")) and
    (.services["rag-search"].image | test("@sha256:[a-f0-9]{64}$"))' "$TEMP/rag.json" >/dev/null
write_compose_integration "$TEMP/rag-addon.yml"
docker compose --project-name den --env-file "$PLUS_DIR/.env" \
    -f "$TEMP/base.yml" -f "$TEMP/rag-addon.yml" config --format json > "$TEMP/egress.json"
jq -e '.services["torrent-vpn"].ports[0].host_ip == "127.0.0.1" and
    .services["torrent-vpn"].ports[0].published == "28415" and
    .services["torrent-vpn"].environment.FIREWALL_INPUT_PORTS == "18427,28415"' "$TEMP/egress.json" >/dev/null
VIDBEE_ENABLED=yes
QBITTORRENT_VPN_ENABLED=no
plus_compose config --format json > "$TEMP/vidbee-direct.json"
jq -e '.services["vidbee-api"].network_mode == "host" and
    .services["vidbee-api"].environment.VIDBEE_API_HOST == "127.0.0.1" and
    any(.services["vidbee-api"].volumes[]; .source == "/srv/den/downloads/complete" and .target == "/data/downloads") and
    .services["vidbee-web"].environment.VIDBEE_API_URL_INTERNAL == "http://127.0.0.1:28416"' "$TEMP/vidbee-direct.json" >/dev/null
QBITTORRENT_VPN_ENABLED=yes
plus_compose config --format json > "$TEMP/vidbee-vpn.json"
jq -e '.services["vidbee-api"].network_mode == "container:den-torrent-vpn-1" and
    .services["vidbee-api"].environment.VIDBEE_API_HOST == "0.0.0.0" and
    any(.services["vidbee-api"].volumes[]; .target == "/etc/resolv.conf" and .read_only)' "$TEMP/vidbee-vpn.json" >/dev/null
write_compose_integration "$TEMP/vidbee-egress.yml"
docker compose --project-name den --env-file "$PLUS_DIR/.env" \
    -f "$TEMP/base.yml" -f "$TEMP/vidbee-egress.yml" config --format json > "$TEMP/vidbee-egress.json"
jq -e '.services["torrent-vpn"].environment.FIREWALL_INPUT_PORTS == "18427,28415,28416" and
    any(.services["torrent-vpn"].ports[]; .host_ip == "127.0.0.1" and .published == "28416")' "$TEMP/vidbee-egress.json" >/dev/null
printf 'DEN+ Compose services, isolated mail routing and model providers passed.\n'
