#!/usr/bin/env bash

vidbee_require_core() {
    grep -Fq 'addon-vpn-hook' "$CORE_DIR/lib/torrent-vpn.sh" ||
        fail 'VidBee requires a core DEN release with add-on VPN change hooks.'
}

vidbee_prepare() {
    local directory mode
    [[ ! -L "$PLUS_DIR/private/vidbee-installed" ]] || fail 'VidBee installation marker cannot be a symlink.'
    if [[ -f "$PLUS_DIR/private/vidbee-installed" ]]; then
        plus_compose stop --timeout 120 vidbee-web vidbee-api || return 1
    fi
    [[ "${VIDBEE_ENABLED:-no}" == yes ]] || return 0
    vidbee_require_core || return 1
    ensure_media_storage || return 1
    for directory in "$DATA_DIR" "$DATA_DIR/downloads" "$DATA_DIR/downloads/complete" "$DATA_DIR/vidbee"; do
        [[ ! -L "$directory" ]] || fail 'VidBee data paths cannot be symlinks.'
        if [[ ! -d "$directory" ]]; then
            mode=755
            [[ "$directory" != "$DATA_DIR/vidbee" ]] || mode=700
            install -d -o 1000 -g 1000 -m "$mode" "$directory" || return 1
        fi
    done
    setpriv --reuid=1000 --regid=1000 --clear-groups test -w "$DATA_DIR/downloads/complete" ||
        fail 'VidBee user 1000 cannot write to the completed downloads folder.'
    setpriv --reuid=1000 --regid=1000 --clear-groups test -w "$DATA_DIR/vidbee" ||
        fail 'VidBee user 1000 cannot write to its data folder.'
    : > "$PLUS_DIR/private/vidbee-installed"
}

vidbee_start() {
    [[ "${VIDBEE_ENABLED:-no}" == yes ]] || return 0
    if [[ "${QBITTORRENT_VPN_ENABLED:-no}" == yes ]]; then
        if ! DEPLOY_DIR="$CORE_DIR" torrent_vpn_profile_ready; then
            log 'VidBee is stopped until the required torrent VPN profile is installed.'
            return 0
        fi
        core_compose exec -T torrent-vpn /gluetun-entrypoint healthcheck || return 1
    fi
    plus_compose up -d --no-deps --force-recreate --wait --wait-timeout 300 vidbee-api || return 1
    plus_compose up -d --no-deps --force-recreate --wait --wait-timeout 300 vidbee-web || return 1
    rm -f "$PLUS_DIR/private/vidbee-vpn-resume"
}

vidbee_vpn_before() {
    [[ "${VIDBEE_ENABLED:-no}" == yes ]] || return 0
    if [[ "${1:-}" == off && "${RAG_WEB_ENABLED:-no}" == yes ]]; then
        fail 'Disable DEN+ online retrieval before turning off the torrent VPN.'
    fi
    local file="$PLUS_DIR/private/vidbee-vpn-resume" running unit
    [[ ! -L "$file" ]] || fail 'VidBee VPN state cannot be a symlink.'
    if [[ ! -e "$file" ]]; then
        running="$(plus_compose ps --status running --services)" || return 1
        : > "$file"
        for unit in vidbee-api vidbee-web; do
            if grep -Fxq "$unit" <<< "$running"; then printf '%s\n' "$unit" >> "$file"; fi
        done
    fi
    plus_compose stop --timeout 120 vidbee-web vidbee-api
}

vidbee_vpn_prepare() (
    [[ "${VIDBEE_ENABLED:-no}" == yes ]] || return 0
    local candidate
    candidate="$(mktemp)" || return 1
    trap 'rm -f "$candidate"' EXIT
    claim_integration || return 1
    write_compose_integration "$candidate" || return 1
    install -m 600 "$candidate" "$CORE_DIR/private/compose-addon.yml"
)

vidbee_vpn_after() {
    [[ "${VIDBEE_ENABLED:-no}" == yes ]] || return 0
    local file="$PLUS_DIR/private/vidbee-vpn-resume" unit
    [[ -f "$file" && ! -L "$file" ]] || fail 'VidBee VPN prior state is missing.'
    if [[ "${QBITTORRENT_VPN_ENABLED:-no}" == yes ]]; then
        if ! DEPLOY_DIR="$CORE_DIR" torrent_vpn_profile_ready; then
            log 'VidBee remains stopped until the torrent VPN profile is installed.'
            return 0
        fi
        core_compose exec -T torrent-vpn /gluetun-entrypoint healthcheck || return 1
    fi
    while IFS= read -r unit; do
        case "$unit" in
            vidbee-api|vidbee-web)
                plus_compose up -d --no-deps --force-recreate --wait --wait-timeout 300 "$unit" || return 1 ;;
            *) fail 'Invalid VidBee VPN prior state.' ;;
        esac
    done < "$file"
    rm "$file"
}
