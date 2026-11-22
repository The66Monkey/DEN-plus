#!/usr/bin/env python3
import json
import os
import secrets
import sys
from pathlib import Path

import yaml


def main():
    root = Path(sys.argv[1])
    hostname = sys.argv[2]
    bridge_path = root / "bridge" / "config.yaml"
    synapse_path = root / "synapse" / "homeserver.yaml"
    bridge = yaml.safe_load(bridge_path.read_text())
    synapse = yaml.safe_load(synapse_path.read_text())

    bridge["homeserver"]["address"] = "http://matrix-synapse:8008"
    bridge["homeserver"]["domain"] = hostname
    bridge["appservice"]["address"] = "http://matrix-matrimail:29319"
    bridge["appservice"]["hostname"] = "0.0.0.0"
    bridge["appservice"]["public_address"] = ""
    bridge["database"]["type"] = "sqlite3-fk-wal"
    bridge["database"]["uri"] = "file:/home/nonroot/app/data/matrimail.db?_txlock=immediate"
    bridge["bridge"]["permissions"] = {f"@admin:{hostname}": "admin"}
    bridge["encryption"]["allow"] = True
    bridge["encryption"]["default"] = True
    bridge["logging"]["min_level"] = "info"
    bridge_path.write_text(yaml.safe_dump(bridge, sort_keys=False))

    synapse["public_baseurl"] = f"https://{hostname}/"
    synapse["app_service_config_files"] = ["/data/matrimail-registration.yaml"]
    synapse["registration_shared_secret"] = secrets.token_hex(32)
    synapse["enable_registration"] = False
    synapse["federation_domain_whitelist"] = []
    synapse_path.write_text(yaml.safe_dump(synapse, sort_keys=False))

    config = {
        "default_server_config": {"m.homeserver": {"base_url": f"https://{hostname}"}},
        "disable_custom_urls": True,
        "disable_guests": True,
    }
    (root / "element" / "config.json").write_text(json.dumps(config) + "\n")
    env_path = root / "private.env"
    fd = os.open(env_path, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600)
    with os.fdopen(fd, "w") as env:
        env.write(f"MATRIMAIL_PASSPHRASE={secrets.token_hex(32)}\n")


if __name__ == "__main__":
    main()
