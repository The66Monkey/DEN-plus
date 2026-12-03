#!/usr/bin/env bash
set -euo pipefail

network=den-plus-mail-proxy
edge=den-infrastructure-edge-1

details="$(docker network inspect "$network")"
jq -e 'length == 1 and .[0].Internal == true and
    .[0].Driver == "bridge" and
    (.[0].IPAM.Config | any(.Subnet == "172.31.254.0/29"))' <<< "$details" >/dev/null || {
    echo "Unexpected Inbuxa proxy network configuration." >&2
    exit 1
}
docker inspect --format '{{.State.Running}}' "$edge" | grep -Fxq true
if jq -e '.[0].Containers | any(.Name == "den-infrastructure-edge-1" and .IPv4Address == "172.31.254.2/29")' \
    <<< "$details" >/dev/null; then
    exit 0
fi
if jq -e '.[0].Containers | any(.Name == "den-infrastructure-edge-1" or .IPv4Address == "172.31.254.2/29")' \
    <<< "$details" >/dev/null; then
    echo "Inbuxa proxy edge address is already in use or incorrectly configured." >&2
    exit 1
fi
docker network connect --ip 172.31.254.2 "$network" "$edge"
