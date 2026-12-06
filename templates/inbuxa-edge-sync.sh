#!/usr/bin/env bash
set -euo pipefail

network=den-plus-mail-proxy
edge=den-infrastructure-edge-1
subnet=@INBUXA_PROXY_SUBNET@
proxy_ip=@INBUXA_PROXY_IP@

details="$(docker network inspect "$network")"
jq -e --arg subnet "$subnet" 'length == 1 and .[0].Internal == true and
    .[0].Driver == "bridge" and
    (.[0].IPAM.Config | any(.Subnet == $subnet))' <<< "$details" >/dev/null || {
    echo "Unexpected Inbuxa proxy network configuration." >&2
    exit 1
}
docker inspect --format '{{.State.Running}}' "$edge" | grep -Fxq true
if jq -e --arg address "$proxy_ip/29" '.[0].Containers | any(.Name == "den-infrastructure-edge-1" and .IPv4Address == $address)' \
    <<< "$details" >/dev/null; then
    exit 0
fi
if jq -e --arg address "$proxy_ip/29" '.[0].Containers | any(.Name == "den-infrastructure-edge-1" or .IPv4Address == $address)' \
    <<< "$details" >/dev/null; then
    echo "Inbuxa proxy edge address is already in use or incorrectly configured." >&2
    exit 1
fi
docker network connect --ip "$proxy_ip" "$network" "$edge"
