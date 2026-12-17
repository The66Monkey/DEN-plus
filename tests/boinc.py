#!/usr/bin/env python3
import importlib.util
import json
from pathlib import Path
from tempfile import TemporaryDirectory
from types import SimpleNamespace
import unittest
from unittest.mock import patch
import xml.etree.ElementTree as ET


ROOT = Path(__file__).resolve().parents[1]
SPEC = importlib.util.spec_from_file_location("boinc_status", ROOT / "templates/boinc-status.py")
boinc = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(boinc)

PROJECTS = """<reply><projects><project>
<project_name>PrimeGrid &lt;script&gt;</project_name><master_url>https://www.primegrid.com/</master_url>
<user_name>PRIVATE USER</user_name><email_hash>PRIVATE EMAIL HASH</email_hash>
<authenticator>SECRET KEY</authenticator><host_total_credit>12345</host_total_credit>
<host_expavg_credit>123</host_expavg_credit><no_rsc_pref>CPU</no_rsc_pref>
</project></projects></reply>"""
TASKS = """<reply><results><result>
<name>genefer20_test</name><project_url>https://www.primegrid.com/</project_url>
<state>2</state><plan_class>openclatiGFN20</plan_class><resources>0.183 CPUs + 1 AMD/ATI GPU</resources>
<estimated_cpu_time_remaining>7200</estimated_cpu_time_remaining>
<active_task><fraction_done>0.125</fraction_done><elapsed_time>3600</elapsed_time></active_task>
</result></results></reply>"""


class FakeClient:
    cpu_reason = 0
    gpu_reason = 0

    def __enter__(self):
        return self

    def __exit__(self, *_):
        pass

    def query(self, operation):
        if operation == "get_cc_status":
            return ET.fromstring(
                f"<reply><task_suspend_reason>{self.cpu_reason}</task_suspend_reason>"
                f"<gpu_suspend_reason>{self.gpu_reason}</gpu_suspend_reason></reply>"
            )
        return ET.fromstring(PROJECTS if operation == "get_project_status" else TASKS)


class StatusTests(unittest.TestCase):
    def collect(self, client=None, service="active"):
        with patch.object(boinc, "Client", return_value=client or FakeClient()), \
                patch.object(boinc, "gpu_status", return_value=([], [])), \
                patch.object(boinc.subprocess, "run", return_value=SimpleNamespace(stdout=service)):
            return boinc.collect()

    def test_running_gpu_progress_and_private_fields(self):
        snapshot = self.collect()
        self.assertEqual(snapshot["status"], "running")
        self.assertEqual(snapshot["tasks"][0]["progress_pct"], 12.5)
        self.assertTrue(snapshot["projects"][0]["cpu_disabled"])
        self.assertEqual(snapshot["projects"][0]["host_credit"], 12345)
        snapshot["summary"] = boinc.summary(snapshot)
        page = boinc.render(snapshot)
        for secret in ("PRIVATE USER", "PRIVATE EMAIL HASH", "SECRET KEY", "authenticator"):
            self.assertNotIn(secret, json.dumps(snapshot) + page)
        self.assertIn("PrimeGrid &lt;script&gt;", page)
        self.assertNotIn("<script>", page)
        self.assertIn('value="12.5"', page)
        self.assertIn('http-equiv="refresh" content="30"', page)

    def test_media_pause_and_cpu_load_pause(self):
        for attribute, value, reason in (
            ("gpu_reason", 512, "Media/exclusive application"),
            ("cpu_reason", 1024, "Other CPU load"),
        ):
            client = FakeClient()
            setattr(client, attribute, value)
            snapshot = self.collect(client)
            self.assertEqual(snapshot["status"], "paused")
            self.assertIn(reason, snapshot["cpu_pause"] + snapshot["gpu_pause"])

    def test_compact_summary_preserves_status_and_warnings(self):
        snapshot = self.collect()
        snapshot["checked_at"] = "2026-12-17T14:36:47+00:00"
        snapshot["gpus"] = [
            {"runtime_state": "active", "temperature_c": 70.2},
            {"runtime_state": "suspended"},
        ]
        self.assertEqual(
            boinc.summary(snapshot),
            "Running | GPU 70 C | GPU sleeping | Checked 2026-12-17 14:36 UTC",
        )
        snapshot["status"] = "unavailable"
        snapshot["errors"] = ["RPC failed"]
        snapshot["warnings"] = ["Telemetry failed"]
        snapshot["gpus"] = [{"runtime_state": "active", "temperature_c": None}]
        self.assertEqual(
            boinc.summary(snapshot),
            "Unavailable | GPU Not reported | Status error; open details | "
            "Telemetry warning; open details | Checked 2026-12-17 14:36 UTC",
        )

    def test_stopped_and_failed_client_are_not_reported_running(self):
        self.assertEqual(self.collect(service="inactive")["status"], "stopped")
        failed = self.collect(service="failed")
        self.assertEqual(failed["status"], "unavailable")
        self.assertIn("failed", failed["errors"][0])
        client = FakeClient()
        with patch.object(client, "query", side_effect=ConnectionRefusedError("RPC refused")):
            unavailable = self.collect(client)
        self.assertEqual(unavailable["status"], "unavailable")
        self.assertIn("RPC refused", unavailable["errors"])
        self.assertIn("RPC refused", boinc.render(unavailable))

    def test_invalid_progress_is_an_explicit_failure(self):
        with self.assertRaisesRegex(ValueError, "invalid task progress"):
            boinc.read_tasks(ET.fromstring(TASKS.replace("0.125", "1.25")))
        with self.assertRaisesRegex(ValueError, "Non-finite"):
            boinc.read_tasks(ET.fromstring(TASKS.replace("0.125", "NaN")))

    def test_amd_counters_and_sleep_without_waking_gpu(self):
        with TemporaryDirectory() as temporary, patch.object(boinc.shutil, "which", return_value=None):
            root = Path(temporary)
            device = root / "card2/device"
            for name, value in {
                "vendor": "0x1002", "power/runtime_status": "active",
                "gpu_busy_percent": "100", "mem_info_vram_used": str(256 * 1024 ** 2),
                "mem_info_vram_total": str(4096 * 1024 ** 2),
                "hwmon/hwmon1/power1_cap": "135000000",
                "hwmon/hwmon1/power1_average": "128000000",
                "hwmon/hwmon1/temp1_input": "70000",
            }.items():
                path = device / name
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_text(value)
            gpus, warnings = boinc.gpu_status(root)
            self.assertFalse(warnings)
            self.assertEqual(gpus[0]["power_limit_w"], 135)
            self.assertEqual(gpus[0]["temperature_c"], 70)
            self.assertEqual(gpus[0]["vram_used_mib"], 256)
            (device / "power/runtime_status").write_text("suspended")
            (device / "gpu_busy_percent").write_text("unreadable while asleep")
            gpus, warnings = boinc.gpu_status(root)
            self.assertFalse(warnings)
            self.assertEqual(gpus[0]["runtime_state"], "suspended")
            self.assertIsNone(gpus[0]["utilization_pct"])

    def test_nvidia_unavailable_counters_and_atomic_error_page(self):
        result = SimpleNamespace(stdout="Test GPU, 100, 256, 4096, 70, [N/A], 135\n")
        with TemporaryDirectory() as temporary, \
                patch.object(boinc.shutil, "which", return_value="/usr/bin/nvidia-smi"), \
                patch.object(boinc.subprocess, "run", return_value=result):
            gpus, warnings = boinc.gpu_status(Path(temporary))
            self.assertFalse(warnings)
            self.assertIsNone(gpus[0]["power_w"])
            self.assertEqual(gpus[0]["power_limit_w"], 135)
            page = Path(temporary) / "index.html"
            boinc.write_atomic(page, "old success")
            boinc.write_atomic(page, boinc.render(self.collect(service="failed")))
            self.assertIn("Unavailable", page.read_text())
            self.assertNotIn("old success", page.read_text())
            self.assertEqual(page.stat().st_mode & 0o777, 0o644)


if __name__ == "__main__":
    unittest.main()
