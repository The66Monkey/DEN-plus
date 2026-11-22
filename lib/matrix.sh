#!/usr/bin/env bash

matrix_ensure_bridge_image() {
    local image='den-plus-matrimail:1.9.3-quicklogin1'
    if docker image inspect "$image" >/dev/null 2>&1; then
        return 0
    fi
    docker build -t "$image" -f "$PLUS_DIR/templates/Dockerfile.matrix-matrimail" \
        "$PLUS_DIR/templates" || fail 'Could not build the Matrimail image.'
}

matrix_prepare() {
    [[ "${MATRIX_ENABLED:-no}" == yes ]] || return 0
    local directory="$DATA_DIR/matrix" stage synapse_image bridge_image
    synapse_image='matrixdotorg/synapse:v1.165.0@sha256:673b4223c81a7634fd07d832b939a58f97081cfdaae7cdd2d1664cdcf7611b62'
    bridge_image='ghcr.io/leicas/matrimail@sha256:a338d37dc49e3cc1efd55d83f17372d260220b731aa1b31c7f8ab90de0b66891'
    [[ ! -L "$DATA_DIR" && ! -L "$directory" ]] || fail 'Matrix storage cannot be a symlink.'
    if [[ -e "$directory" ]]; then
        [[ ! -L "$directory/synapse" && ! -L "$directory/bridge" &&
            ! -L "$directory/element" && ! -L "$directory/private.env" ]] ||
            fail 'Matrix storage paths cannot be symlinks.'
        [[ -s "$directory/synapse/homeserver.yaml" && -s "$directory/bridge/config.yaml" &&
            -s "$directory/bridge/registration.yaml" && -s "$directory/element/config.json" &&
            -s "$directory/private.env" ]] || fail 'Matrix data is incomplete; restore it from backup.'
        python3 -c 'import json,sys; assert json.load(open(sys.argv[1]))["default_server_config"]["m.homeserver"]["base_url"] == sys.argv[2]' \
            "$directory/element/config.json" "https://matrix.$DOMAIN" ||
            fail 'Matrix server name differs from the saved configuration.'
        matrix_ensure_bridge_image
        return
    fi
    python3 -c 'import yaml' || fail 'Matrix setup requires python3-pyyaml.'
    stage="$(mktemp -d "$DATA_DIR/.matrix-setup.XXXXXX")" || return 1
    if ! (
        set -e
        install -d -m 755 "$stage/synapse" "$stage/element"
        install -d -m 755 -o 65532 -g 65532 "$stage/bridge"
        docker run --rm --network none -v "$stage/synapse:/data:z" \
            -e "SYNAPSE_SERVER_NAME=matrix.$DOMAIN" -e SYNAPSE_REPORT_STATS=no \
            "$synapse_image" generate
        docker run --rm --network none -v "$stage/bridge:/home/nonroot/app/data:z" \
            "$bridge_image" --generate-example-config --config /home/nonroot/app/data/config.yaml
        python3 "$PLUS_DIR/templates/matrix-config.py" "$stage" "matrix.$DOMAIN"
        docker run --rm --network none -v "$stage/bridge:/home/nonroot/app/data:z" \
            "$bridge_image" --generate-registration --config /home/nonroot/app/data/config.yaml \
            --registration /home/nonroot/app/data/registration.yaml
        chmod 644 "$stage/bridge/registration.yaml" "$stage/element/config.json"
        chown 991:991 "$stage/synapse/homeserver.yaml"
        chmod 600 "$stage/synapse/homeserver.yaml" "$stage/private.env"
        mv "$stage" "$directory"
    ); then
        rm -rf "$stage"
        fail 'Matrix initialization failed; existing services were not changed.'
    fi
    matrix_ensure_bridge_image
}
