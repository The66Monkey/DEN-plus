#!/usr/bin/env python3
import importlib.util
from pathlib import Path
import unittest

spec = importlib.util.spec_from_file_location(
    "mail_network", Path(__file__).resolve().parents[1] / "templates/check-mail-network.py"
)
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)


class MailNetworkTests(unittest.TestCase):
    def test_conflicts(self):
        subnet = "172.31.254.0/29"
        with self.assertRaisesRegex(ValueError, "LAN"):
            module.check_network(subnet, "172.31.254.0/24", "", [], [])
        with self.assertRaisesRegex(ValueError, "TV"):
            module.check_network(subnet, "192.168.1.0/24", "172.31.0.0/16", [], [])
        other = {"Name": "other", "IPAM": {"Config": [{"Subnet": "172.31.254.0/24"}]}}
        with self.assertRaisesRegex(ValueError, "Docker network other"):
            module.check_network(subnet, "192.168.1.0/24", "", [other], [])
        with self.assertRaisesRegex(ValueError, "host route"):
            module.check_network(subnet, "192.168.1.0/24", "", [], [{"dst": "172.31.254.0/24", "dev": "eth1"}])

    def test_existing_owned_network_and_routes(self):
        owned = {
            "Name": "den-plus-mail-proxy", "Id": "1234567890123456", "Driver": "bridge",
            "Internal": True, "Options": {}, "IPAM": {"Config": [{"Subnet": "172.31.254.0/29"}]},
        }
        routes = [{"dst": "172.31.254.0/29", "dev": "br-123456789012"},
                  {"dst": "172.31.254.1", "dev": "br-123456789012"}]
        module.check_network("172.31.254.0/29", "192.168.1.0/24", "", [owned], routes)
        with self.assertRaisesRegex(ValueError, "different settings"):
            module.check_network("172.31.253.0/29", "192.168.1.0/24", "", [owned], routes)

    def test_network_without_ipam_config(self):
        module.check_network("172.31.254.0/29", "192.168.1.0/24", "", [
            {"Name": "host", "IPAM": {"Config": None}}
        ], [])


if __name__ == "__main__":
    unittest.main()
