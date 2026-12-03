#!/usr/bin/env python3
import argparse
import csv
from datetime import datetime, timezone
import html
import json
import logging
import math
import os
from pathlib import Path
import shutil
import socket
import subprocess
import tempfile
import xml.etree.ElementTree as ET


LOG = logging.getLogger("den-plus-boinc")
REASONS = {
    1: "On battery", 2: "Computer in use", 4: "User request",
    8: "Schedule", 16: "Benchmark", 32: "Disk space", 64: "CPU throttle",
    128: "No recent input", 256: "Startup delay",
    512: "Media/exclusive application", 1024: "Other CPU load",
}


def number(value):
    if value is None:
        return None
    result = float(value)
    if not math.isfinite(result):
        raise ValueError("Non-finite BOINC or GPU measurement")
    return result


def reasons(value):
    mask = int(value)
    labels = [label for bit, label in REASONS.items() if mask & bit]
    unknown = mask & ~sum(REASONS)
    if unknown:
        labels.append(f"Other reason (0x{unknown:x})")
    return ", ".join(labels) if labels else "None"


class Client:
    def __init__(self):
        self.connection = None

    def __enter__(self):
        self.connection = socket.create_connection(("127.0.0.1", 31416), timeout=5)
        return self

    def __exit__(self, *_):
        self.connection.close()

    def query(self, operation):
        self.connection.sendall(
            f"<boinc_gui_rpc_request><{operation}/></boinc_gui_rpc_request>\x03".encode()
        )
        response = bytearray()
        while b"\x03" not in response:
            chunk = self.connection.recv(65536)
            if not chunk:
                raise ConnectionError("BOINC closed its status connection")
            response.extend(chunk)
            if len(response) > 4 * 1024 * 1024:
                raise ValueError("BOINC status response exceeds 4 MiB")
        root = ET.fromstring(response.split(b"\x03", 1)[0])
        if root.find("unauthorized") is not None or root.find("error") is not None:
            raise ValueError("BOINC refused read-only status access")
        return root


def read_tasks(root):
    tasks = []
    for result in root.findall(".//result"):
        active = result.find("active_task")
        fraction = number(active.findtext("fraction_done")) if active is not None else None
        if fraction is not None and not 0 <= fraction <= 1:
            raise ValueError("BOINC reported invalid task progress")
        tasks.append({
            "name": result.findtext("name"),
            "project_url": result.findtext("project_url"),
            "application": result.findtext("plan_class") or result.findtext("wu_name"),
            "resources": result.findtext("resources"),
            "state": int(result.findtext("state", "0")),
            "active": active is not None,
            "progress_pct": fraction * 100 if fraction is not None else None,
            "elapsed_seconds": number(active.findtext("elapsed_time")) if active is not None else None,
            "remaining_seconds": number(result.findtext("estimated_cpu_time_remaining")),
        })
    return tasks


def gpu_status(drm=Path("/sys/class/drm")):
    gpus, warnings, seen = [], [], set()
    for card in sorted(drm.glob("card[0-9]*")):
        device = (card / "device").resolve()
        if device in seen or not (device / "vendor").exists():
            continue
        seen.add(device)
        try:
            if (device / "vendor").read_text().strip() != "0x1002":
                continue
            gpu = {"name": f"AMD GPU ({device.name})"}
            runtime = device / "power/runtime_status"
            gpu["runtime_state"] = runtime.read_text().strip() if runtime.exists() else None
            hwmons = sorted((device / "hwmon").glob("hwmon*"))
            metrics = {
                "utilization_pct": (device / "gpu_busy_percent", 1),
                "vram_used_mib": (device / "mem_info_vram_used", 1024 ** 2),
                "vram_total_mib": (device / "mem_info_vram_total", 1024 ** 2),
            }
            if hwmons:
                metrics.update({
                    "temperature_c": (hwmons[0] / "temp1_input", 1000),
                    "power_w": (hwmons[0] / "power1_average", 1000000),
                    "power_limit_w": (hwmons[0] / "power1_cap", 1000000),
                })
            for name, (path, divisor) in metrics.items():
                gpu[name] = (
                    number(path.read_text().strip()) / divisor
                    if path.exists() and gpu["runtime_state"] != "suspended" else None
                )
            gpus.append(gpu)
        except (OSError, ValueError) as error:
            warnings.append(f"AMD telemetry unavailable: {error}")
    if shutil.which("nvidia-smi"):
        try:
            result = subprocess.run(
                ["nvidia-smi", "--query-gpu=name,utilization.gpu,memory.used,memory.total,"
                 "temperature.gpu,power.draw,power.limit", "--format=csv,noheader,nounits"],
                check=True, capture_output=True, text=True, timeout=10,
            )
            fields = ("utilization_pct", "vram_used_mib", "vram_total_mib",
                      "temperature_c", "power_w", "power_limit_w")
            for row in csv.reader(result.stdout.splitlines()):
                if len(row) != 7:
                    raise ValueError("Unexpected NVIDIA telemetry response")
                gpu = {"name": row[0].strip(), "runtime_state": "active"}
                gpu.update({
                    key: None if value.strip() in ("[N/A]", "[Not Supported]", "N/A") else number(value)
                    for key, value in zip(fields, row[1:])
                })
                gpus.append(gpu)
        except (OSError, ValueError, subprocess.SubprocessError) as error:
            warnings.append(f"NVIDIA telemetry unavailable: {error}")
    return gpus, warnings


def collect():
    snapshot = {
        "checked_at": datetime.now(timezone.utc).isoformat(timespec="seconds"),
        "status": "unavailable", "projects": [], "tasks": [], "errors": [],
        "cpu_pause": "Not reported", "gpu_pause": "Not reported",
    }
    snapshot["gpus"], snapshot["warnings"] = gpu_status()
    try:
        state = subprocess.run(
            ["systemctl", "show", "boinc-client.service", "--property=ActiveState", "--value"],
            check=True, capture_output=True, text=True, timeout=5,
        ).stdout.strip()
        if state == "inactive":
            snapshot["status"] = "stopped"
            return snapshot
        if state != "active":
            raise ValueError(f"BOINC service state: {state or 'not reported'}")
        with Client() as client:
            status = client.query("get_cc_status")
            projects = client.query("get_project_status")
            tasks = client.query("get_results")
        cpu_reason = status.findtext(".//task_suspend_reason")
        gpu_reason = status.findtext(".//gpu_suspend_reason")
        if cpu_reason is None or gpu_reason is None:
            raise ValueError("BOINC omitted suspension status")
        snapshot["cpu_pause"], snapshot["gpu_pause"] = reasons(cpu_reason), reasons(gpu_reason)
        snapshot["projects"] = [{
            "name": project.findtext("project_name"),
            "url": project.findtext("master_url"),
            "host_credit": number(project.findtext("host_total_credit")),
            "host_credit_per_day": number(project.findtext("host_expavg_credit")),
            "cpu_disabled": (
                any(node.text == "CPU" for node in project.findall("no_rsc_pref"))
                or project.findtext("no_cpu_pref") == "1"
            ),
        } for project in projects.findall(".//project")]
        snapshot["tasks"] = read_tasks(tasks)
        active = [task for task in snapshot["tasks"] if task["active"]]
        all_gpu = bool(active) and all("GPU" in (task["resources"] or "") for task in active)
        if int(cpu_reason) or (int(gpu_reason) and all_gpu):
            snapshot["status"] = "paused"
        else:
            snapshot["status"] = "running" if active else "idle"
    except (OSError, ValueError, ET.ParseError, subprocess.SubprocessError) as error:
        snapshot["errors"].append(str(error))
    return snapshot


def display(value, suffix="", precision=1):
    return "Not reported" if value is None else f"{value:,.{precision}f}{suffix}"


def summary(snapshot):
    parts = [snapshot["status"].capitalize()]
    parts.extend(project["name"] or "Unnamed project" for project in snapshot["projects"])
    active = [task for task in snapshot["tasks"] if task["active"]]
    if active:
        parts.append(display(active[0]["progress_pct"], "%", 2))
    for gpu in snapshot["gpus"]:
        if gpu.get("runtime_state") == "suspended":
            parts.append("GPU sleeping")
            continue
        parts.append(
            "GPU " + display(gpu.get("utilization_pct"), "%", 0) + ", "
            + display(gpu.get("temperature_c"), " C", 0) + ", "
            + display(gpu.get("power_w"), " W", 0) + " / "
            + display(gpu.get("power_limit_w"), " W cap", 0)
        )
    if snapshot["errors"]:
        parts.append("Status error; open details")
    if snapshot["warnings"]:
        parts.append("Telemetry warning; open details")
    parts.append("Checked " + snapshot["checked_at"])
    return " | ".join(parts)


def render(snapshot):
    escape = lambda value: html.escape(str(value), quote=True)
    projects = "".join(
        "<li><strong>" + escape(project["name"] or "Unnamed project") + "</strong> - "
        + ("CPU work disabled" if project["cpu_disabled"] else "CPU work allowed")
        + "; host credit " + display(project["host_credit"], precision=0)
        + "; recent average " + display(project["host_credit_per_day"], " credits/day", 0) + "</li>"
        for project in snapshot["projects"]
    ) or "<li>No attached projects reported.</li>"
    tasks = ""
    for task in snapshot["tasks"]:
        progress = task["progress_pct"]
        bar = f'<progress max="100" value="{progress}"></progress>' if progress is not None else ""
        tasks += (
            '<article class="card"><h3>' + escape(task["name"]) + "</h3><p>"
            + escape(task["resources"] or task["application"] or "Resources not reported")
            + "</p>" + bar + "<p>" + display(progress, "%", 2)
            + " | Elapsed " + display(
                task["elapsed_seconds"] / 3600 if task["elapsed_seconds"] is not None else None, " h", 2,
            ) + " | Estimated remaining " + display(
                task["remaining_seconds"] / 3600 if task["remaining_seconds"] is not None else None, " h", 2,
            ) + " | " + ("Active" if task["active"] else "Queued/result state " + str(task["state"]))
            + "</p></article>"
        )
    gpus = "".join(
        '<article class="card"><h3>' + escape(gpu["name"]) + "</h3><dl>"
        + "".join("<dt>" + label + "</dt><dd>" + display(gpu.get(key), unit, precision) + "</dd>"
                  for label, key, unit, precision in (
                      ("Utilization", "utilization_pct", "%", 0),
                      ("Temperature", "temperature_c", " C", 0),
                      ("Power", "power_w", " W", 1), ("Power limit", "power_limit_w", " W", 0),
                      ("VRAM used", "vram_used_mib", " MiB", 0),
                      ("VRAM total", "vram_total_mib", " MiB", 0),
                  ))
        + "</dl><p>Runtime: " + escape(gpu.get("runtime_state") or "Not reported") + "</p></article>"
        for gpu in snapshot["gpus"]
    )
    notices = "".join(
        '<p class="notice">' + escape(message) + "</p>"
        for message in snapshot["errors"] + snapshot["warnings"]
    )
    replacements = {
        "STATUS": escape(snapshot["status"].capitalize()), "CHECKED": escape(snapshot["checked_at"]),
        "CPU_PAUSE": escape(snapshot["cpu_pause"]), "GPU_PAUSE": escape(snapshot["gpu_pause"]),
        "PROJECTS": projects, "TASKS": tasks or "<p>No tasks reported.</p>",
        "GPUS": gpus or "<p>No supported GPU telemetry reported.</p>", "NOTICES": notices,
    }
    page = Path(__file__).with_suffix(".html").read_text()
    for key, value in replacements.items():
        page = page.replace("{{" + key + "}}", value)
    return page


def write_atomic(path, text):
    path.parent.mkdir(parents=True, exist_ok=True)
    descriptor, temporary = tempfile.mkstemp(prefix=".boinc-", dir=path.parent)
    try:
        with os.fdopen(descriptor, "w") as stream:
            stream.write(text)
        os.chmod(temporary, 0o644)
        os.replace(temporary, path)
    finally:
        if os.path.exists(temporary):
            os.unlink(temporary)


def main():
    parser = argparse.ArgumentParser(description="Read-only BOINC and GPU status; never reads account keys.")
    parser.add_argument("--output", type=Path)
    parser.add_argument("--page", type=Path)
    args = parser.parse_args()
    snapshot = collect()
    snapshot["summary"] = summary(snapshot)
    data = json.dumps(snapshot, indent=2, allow_nan=False) + "\n"
    if args.page:
        write_atomic(args.page, render(snapshot))
    if args.output:
        write_atomic(args.output, data)
    else:
        print(data, end="")
    for message in snapshot["errors"] + snapshot["warnings"]:
        LOG.error("%s", message)
    return 1 if snapshot["errors"] else 0


if __name__ == "__main__":
    raise SystemExit(main())
