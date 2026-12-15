#!/usr/bin/env python3
"""Publish Docker container state for node_exporter's textfile collector.

Docker's restart count lives only in the daemon API - cadvisor has no such
metric and kube-state-metrics does not run here - so it is read from the API
and written as textfile metrics for node_exporter to expose on :9100.
"""
import json
import os
import re
import subprocess
import tempfile
from datetime import datetime

OUT_DIR = "/var/lib/node_exporter/textfile_collector"
OUT = os.path.join(OUT_DIR, "docker_containers.prom")

FAMILIES = {
    "docker_container_restarts_total": ("counter", "Restarts since the container was created (docker RestartCount)"),
    "docker_container_start_time_seconds": ("gauge", "Unix time the container last started"),
    "docker_container_running": ("gauge", "1 while the container is running, 0 otherwise"),
    "docker_container_oom_killed": ("gauge", "1 if the container was last killed by the OOM killer"),
}


def docker(*args):
    return subprocess.run(["docker", *args], capture_output=True, text=True, check=True).stdout


TIMESTAMP = re.compile(r"^(\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2})(?:\.(\d+))?(Z|[+-]\d{2}:\d{2})?$")


def started_epoch(value):
    # Docker reports RFC3339 with nanosecond precision; trim to the microseconds
    # datetime.fromisoformat accepts instead of letting the parse fail.
    match = TIMESTAMP.match(value or "")
    if not match:
        return 0.0
    base, fraction, zone = match.group(1), (match.group(2) or "")[:6].ljust(6, "0"), match.group(3) or "+00:00"
    return datetime.fromisoformat(f"{base}.{fraction}{'+00:00' if zone == 'Z' else zone}").timestamp()


def values(container):
    state = container.get("State") or {}
    return {
        "docker_container_restarts_total": container.get("RestartCount", 0),
        "docker_container_start_time_seconds": started_epoch(state.get("StartedAt", "")),
        "docker_container_running": int(bool(state.get("Running"))),
        "docker_container_oom_killed": int(bool(state.get("OOMKilled"))),
    }


def main():
    ids = docker("ps", "-aq").split()
    containers = json.loads(docker("inspect", *ids)) if ids else []
    containers.sort(key=lambda c: (c.get("Name") or "").lstrip("/"))

    rows = [((c.get("Name") or c["Id"][:12]).lstrip("/"), values(c)) for c in containers]
    lines = []
    for metric, (kind, help_text) in FAMILIES.items():
        lines += [f"# HELP {metric} {help_text}", f"# TYPE {metric} {kind}"]
        lines += [f'{metric}{{container="{name}"}} {vals[metric]}' for name, vals in rows]

    os.makedirs(OUT_DIR, exist_ok=True)
    # Atomic rename: node_exporter must never read a half-written file.
    fd, tmp = tempfile.mkstemp(dir=OUT_DIR, prefix=".docker_containers")
    with os.fdopen(fd, "w") as handle:
        handle.write("\n".join(lines) + "\n")
    # mkstemp is 0600; the non-root node_exporter container must be able to read it.
    os.chmod(tmp, 0o644)
    os.replace(tmp, OUT)


if __name__ == "__main__":
    main()
