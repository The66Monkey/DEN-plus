#!/usr/bin/env python3
import ipaddress
import json
import subprocess
import sys


def check_network(subnet, lan, tv, networks, routes):
    desired = ipaddress.ip_network(subnet)
    for label, value in (("LAN", lan), ("TV", tv)):
        if value and desired.overlaps(ipaddress.ip_network(value)):
            raise ValueError(f"Inbuxa proxy subnet overlaps the DEN {label}: {value}")

    owned_bridge = None
    for network in networks:
        name = network["Name"]
        subnets = [
            ipaddress.ip_network(item["Subnet"])
            for item in (network["IPAM"]["Config"] or []) if item.get("Subnet")
        ]
        if name == "den-plus-mail-proxy":
            if subnets != [desired] or not network["Internal"] or network["Driver"] != "bridge":
                raise ValueError("Existing den-plus-mail-proxy network has different settings; stop and review it before changing the subnet.")
            owned_bridge = (network.get("Options") or {}).get("com.docker.network.bridge.name") or f"br-{network['Id'][:12]}"
        elif any(item.version == 4 and desired.overlaps(item) for item in subnets):
            raise ValueError(f"Inbuxa proxy subnet overlaps Docker network {name}.")

    for route in routes:
        destination = route.get("dst", "default")
        if destination == "default":
            continue
        route_network = ipaddress.ip_network(destination, strict=False)
        if desired.overlaps(route_network) and not (
            owned_bridge and route.get("dev") == owned_bridge and route_network.subnet_of(desired)
        ):
            raise ValueError(f"Inbuxa proxy subnet overlaps host route {destination}.")


def main():
    ids = subprocess.run(
        ["docker", "network", "ls", "-q"], check=True, capture_output=True, text=True
    ).stdout.split()
    networks = []
    if ids:
        networks = json.loads(subprocess.run(
            ["docker", "network", "inspect", *ids], check=True, capture_output=True, text=True
        ).stdout)
    routes = json.loads(subprocess.run(
        ["ip", "-j", "-4", "route", "show", "table", "all"],
        check=True, capture_output=True, text=True,
    ).stdout)
    check_network(sys.argv[1], sys.argv[2], sys.argv[3], networks, routes)


if __name__ == "__main__":
    try:
        main()
    except (ValueError, KeyError, OSError, subprocess.CalledProcessError) as error:
        print(f"DEN+: Cannot use Inbuxa proxy subnet: {error}", file=sys.stderr)
        sys.exit(1)
