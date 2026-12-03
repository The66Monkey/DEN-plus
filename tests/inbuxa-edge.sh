#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TEMP="$(mktemp -d)"
trap 'rm -rf "$TEMP"' EXIT
mkdir "$TEMP/bin"
cat > "$TEMP/bin/docker" <<'EOF'
#!/usr/bin/env bash
case "$1 $2" in
    'network inspect') cat "$FIXTURE" ;;
    'network connect') printf '%s\n' "$*" >> "$CALLS" ;;
    'inspect --format') echo true ;;
    *) exit 1 ;;
esac
EOF
chmod +x "$TEMP/bin/docker"
export PATH="$TEMP/bin:$PATH" FIXTURE="$TEMP/network.json" CALLS="$TEMP/calls"
cat > "$FIXTURE" <<'EOF'
[{"Internal":true,"Driver":"bridge","IPAM":{"Config":[{"Subnet":"172.31.254.0/29"}]},"Containers":{}}]
EOF
bash "$ROOT/templates/inbuxa-edge-sync.sh"
grep -Fxq 'network connect --ip 172.31.254.2 den-plus-mail-proxy den-infrastructure-edge-1' "$CALLS"
printf '[{"Internal":true,"Driver":"bridge","IPAM":{"Config":[{"Subnet":"172.31.254.0/29"}]},"Containers":{"edge":{"Name":"den-infrastructure-edge-1","IPv4Address":"172.31.254.2/29"}}}]\n' > "$FIXTURE"
: > "$CALLS"
bash "$ROOT/templates/inbuxa-edge-sync.sh"
[[ ! -s "$CALLS" ]]
printf '[{"Internal":true,"Driver":"bridge","IPAM":{"Config":[{"Subnet":"172.31.254.0/29"}]},"Containers":{"other":{"Name":"other","IPv4Address":"172.31.254.2/29"}}}]\n' > "$FIXTURE"
if bash "$ROOT/templates/inbuxa-edge-sync.sh" >"$TEMP/error" 2>&1; then
    echo 'Accepted a conflicting proxy address.' >&2
    exit 1
fi
grep -Fq 'already in use' "$TEMP/error"
printf '[{"Internal":false,"Driver":"bridge","IPAM":{"Config":[{"Subnet":"172.31.254.0/29"}]},"Containers":{}}]\n' > "$FIXTURE"
if bash "$ROOT/templates/inbuxa-edge-sync.sh" >"$TEMP/error" 2>&1; then
    echo 'Accepted a non-internal proxy network.' >&2
    exit 1
fi
grep -Fq 'Unexpected Inbuxa proxy network' "$TEMP/error"
echo 'Inbuxa external edge reconnection checks passed.'
