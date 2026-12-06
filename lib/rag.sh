#!/usr/bin/env bash

rag_prepare() {
    [[ "${RAG_ENABLED:-no}" == yes ]] || return 0
    local directory secrets="$PLUS_DIR/private/rag.env" token password
    for directory in "$DATA_DIR/ai/rag" "$DATA_DIR/ai/rag/database" "$DATA_DIR/ai/rag/embedding"; do
        [[ ! -L "$directory" ]] || fail 'Retrieval data directories cannot be symlinks.'
        install -d -m 700 "$directory" || return 1
    done
    install -d -m 700 "$PLUS_DIR/private" || return 1
    [[ ! -L "$secrets" ]] || fail 'Retrieval secrets cannot be a symlink.'
    if [[ ! -e "$secrets" ]]; then
        [[ -z "$(find "$DATA_DIR/ai/rag/database" -mindepth 1 -maxdepth 1 -print -quit)" ]] ||
            fail 'Existing retrieval database requires its matching secrets.'
        token="$(openssl rand -hex 32)" || return 1
        password="$(openssl rand -hex 32)" || return 1
        (umask 077; printf 'RAG_API_TOKEN=%s\nPOSTGRES_PASSWORD=%s\n' "$token" "$password" > "$secrets") || return 1
    fi
    grep -Eq '^RAG_API_TOKEN=[a-f0-9]{64}$' "$secrets" &&
        grep -Eq '^POSTGRES_PASSWORD=[a-f0-9]{64}$' "$secrets" || fail 'Invalid retrieval secrets; restore the original file.'
    chmod 600 "$secrets" || return 1
    for directory in rag-db rag-web; do
        [[ ! -L "$PLUS_DIR/private/$directory.env" ]] || fail 'Derived retrieval secrets cannot be symlinks.'
    done
    grep '^POSTGRES_PASSWORD=' "$secrets" > "$PLUS_DIR/private/rag-db.env" || return 1
    grep '^RAG_API_TOKEN=' "$secrets" > "$PLUS_DIR/private/rag-web.env" || return 1
    chmod 600 "$PLUS_DIR/private/rag-db.env" "$PLUS_DIR/private/rag-web.env" || return 1
    if [[ "${RAG_WEB_ENABLED:-no}" == yes ]]; then
        [[ "${QBITTORRENT_ENABLED:-no}" == yes && "${QBITTORRENT_VPN_ENABLED:-no}" == yes ]] ||
            fail 'Online retrieval requires core qBittorrent with its provider VPN enabled.'
        [[ -f "$CORE_DIR/private/torrent-vpn/wg0.conf" ]] || fail 'Online retrieval requires an imported provider VPN profile.'
        [[ ! -L "$PLUS_DIR/private/rag-searxng.yml" ]] || fail 'SearXNG settings cannot be a symlink.'
        if [[ ! -e "$PLUS_DIR/private/rag-searxng.yml" ]]; then
            token="$(openssl rand -hex 32)" || return 1
            printf 'use_default_settings: true\nserver:\n  secret_key: "%s"\n  limiter: false\n  image_proxy: false\nsearch:\n  formats: [html, json]\n' "$token" > "$PLUS_DIR/private/rag-searxng.yml" || return 1
            chmod 600 "$PLUS_DIR/private/rag-searxng.yml" || return 1
        fi
    fi
}

rag_services() {
    [[ "${RAG_ENABLED:-no}" == yes ]] || return 0
    printf '%s\n' rag-db rag
    if [[ "${RAG_WEB_ENABLED:-no}" == yes ]]; then printf '%s\n' rag-search rag-web; fi
}

rag_configure_egress() {
    [[ "${RAG_WEB_ENABLED:-no}" == yes ]] || return 0
    local running
    running="$(core_compose ps --status running --services)" || return 1
    if [[ "${VIDBEE_ENABLED:-no}" == yes ]]; then vidbee_vpn_before || return 1; fi
    core_compose stop --timeout 120 qbittorrent || return 1
    core_compose up -d --no-deps --force-recreate --wait --wait-timeout 300 torrent-vpn || return 1
    if grep -Fxq qbittorrent <<< "$running"; then
        core_compose up -d --no-deps --force-recreate --wait --wait-timeout 300 qbittorrent || return 1
    else
        core_compose create --no-deps --force-recreate qbittorrent || return 1
    fi
    if [[ "${VIDBEE_ENABLED:-no}" == yes ]]; then vidbee_vpn_after || return 1; fi
}

rag_setup() {
    [[ "${RAG_ENABLED:-no}" == yes ]] || fail 'Set RAG_ENABLED=yes in DEN+ settings first.'
    rag_prepare || return 1
    local -a services=()
    mapfile -t services < <(rag_services)
    plus_compose config --quiet || return 1
    plus_compose pull "${services[@]}" || return 1
    # Asset downloads happen only during explicit provisioning, never at inference.
    plus_compose run --rm --no-deps --entrypoint python -e HF_HUB_OFFLINE=0 -e TRANSFORMERS_OFFLINE=0 rag -c \
        'from sentence_transformers import SentenceTransformer; SentenceTransformer("sentence-transformers/all-MiniLM-L6-v2",revision="1110a243fdf4706b3f48f1d95db1a4f5529b4d41",device="cpu",cache_folder="/app/backend/data/cache/embedding/models")' || return 1
    rag_configure_egress || return 1
    rag_start
}

rag_start() {
    [[ "${RAG_ENABLED:-no}" == yes ]] || return 0
    plus_compose up -d --wait --wait-timeout 300 rag-db || return 1
    plus_compose up -d --no-deps --force-recreate --wait --wait-timeout 300 rag || return 1
    if [[ "${RAG_WEB_ENABLED:-no}" == yes ]]; then
        core_compose exec -T torrent-vpn /gluetun-entrypoint healthcheck || return 1
        # A restarted VPN has a new namespace even when its container ID is unchanged.
        plus_compose up -d --no-deps --force-recreate --wait --wait-timeout 300 rag-search rag-web || return 1
    fi
}

rag_health_check() {
    [[ "${RAG_ENABLED:-no}" == yes ]] || return 0
    curl --noproxy '*' -fsS --max-time 10 http://127.0.0.1:28414/health >/dev/null ||
        fail 'Retrieval is unavailable; run sudo den-plus rag-status.'
    if [[ "${RAG_WEB_ENABLED:-no}" == yes ]]; then
        core_compose exec -T torrent-vpn /gluetun-entrypoint healthcheck || return 1
        curl --noproxy '*' -fsS --max-time 10 http://127.0.0.1:28415/health >/dev/null ||
            fail 'VPN web fetcher is unavailable.'
    fi
}
