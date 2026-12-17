#!/usr/bin/env python3
"""Publish Raspberry Pi core voltage, throttle flags and ARM clock for node_exporter's textfile collector."""
import os
import subprocess
import tempfile

OUT_DIR = "/var/lib/node_exporter/textfile_collector"
OUT = os.path.join(OUT_DIR, "pi_power.prom")

# get_throttled: bits 0-3 are live, bits 16-19 are the same flags latched since boot
FLAGS = {0: "under_voltage", 1: "freq_capped", 2: "throttled", 3: "soft_temp_limit"}


def vcgencmd(*args):
    return subprocess.run(["vcgencmd", *args], capture_output=True, text=True, check=True).stdout.strip()


def render(volts, throttled, clock):
    lines = [
        "# HELP rpi_core_volts SoC core voltage from vcgencmd",
        "# TYPE rpi_core_volts gauge",
        f"rpi_core_volts {volts}",
        "# HELP rpi_throttle_flag 1 when the firmware flag is set; since_boot stays set until the next boot",
        "# TYPE rpi_throttle_flag gauge",
    ]
    for bit, flag in FLAGS.items():
        lines.append(f'rpi_throttle_flag{{flag="{flag}",when="now"}} {(throttled >> bit) & 1}')
        lines.append(f'rpi_throttle_flag{{flag="{flag}",when="since_boot"}} {(throttled >> (bit + 16)) & 1}')
    lines += [
        "# HELP rpi_arm_clock_hertz Current ARM core clock",
        "# TYPE rpi_arm_clock_hertz gauge",
        f"rpi_arm_clock_hertz {clock}",
    ]
    return "\n".join(lines) + "\n"


def main():
    volts = float(vcgencmd("measure_volts", "core").split("=")[1].rstrip("V"))
    throttled = int(vcgencmd("get_throttled").split("=")[1], 16)
    clock = int(vcgencmd("measure_clock", "arm").split("=")[1])

    os.makedirs(OUT_DIR, exist_ok=True)
    # Atomic rename: node_exporter must never read a half-written file.
    fd, tmp = tempfile.mkstemp(dir=OUT_DIR, prefix=".pi_power")
    with os.fdopen(fd, "w") as handle:
        handle.write(render(volts, throttled, clock))
    # mkstemp is 0600; the non-root node_exporter container must be able to read it.
    os.chmod(tmp, 0o644)
    os.replace(tmp, OUT)


if __name__ == "__main__":
    main()
