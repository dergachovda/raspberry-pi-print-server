"""Lightweight Linux/Raspberry Pi system metrics collector (stdlib only).

Reads directly from /proc and /sys so there is zero external dependency
overhead on Raspberry Pi Zero W (512 MB RAM).
"""

from __future__ import annotations

import os
import platform
import socket
import subprocess
import threading
import time
from collections import deque
from pathlib import Path
from typing import Any, Optional


class SystemMetricsCollector:
    """Collects CPU, memory, disk, temperature, uptime, and service metrics."""

    def __init__(self, history_size: int = 30) -> None:
        self._lock = threading.Lock()
        self._prev_cpu: Optional[tuple[int, int]] = None
        self._history: deque[dict[str, Any]] = deque(maxlen=history_size)
        # Prime initial CPU sample so first request has a meaningful delta
        self._prev_cpu = self._read_cpu_times()

    def snapshot(self) -> dict[str, Any]:
        """Return a complete system metrics snapshot."""
        cpu_percent = self._get_cpu_percent()
        memory = self._read_memory()
        disk = self._read_disk("/")
        load_avg = self._read_load_avg()
        uptime_seconds = self._read_uptime()
        temp_c = self._read_temperature()
        cups_active = self._check_service_active("cups")
        release_info = self._read_release_manifest()
        ip_address = self._detect_ip()
        hostname = socket.gethostname()

        point = {
            "ts": int(time.time()),
            "cpu_percent": cpu_percent,
            "mem_percent": memory["percent"],
        }
        with self._lock:
            self._history.append(point)
            history = list(self._history)

        return {
            "hostname": hostname,
            "ip_address": ip_address,
            "platform": platform.machine(),
            "kernel": platform.release(),
            "uptime_seconds": uptime_seconds,
            "cpu": {
                "percent": cpu_percent,
                "cores": os.cpu_count() or 1,
                "load_1m": load_avg[0],
                "load_5m": load_avg[1],
                "load_15m": load_avg[2],
                "temp_c": temp_c,
            },
            "memory": memory,
            "disk": disk,
            "services": {
                "cups": cups_active,
            },
            "release": release_info,
            "history": history,
            "timestamp": int(time.time()),
        }

    def _read_cpu_times(self) -> Optional[tuple[int, int]]:
        try:
            with open("/proc/stat", "r", encoding="utf-8") as fh:
                first_line = fh.readline()
            parts = first_line.split()
            if not parts or parts[0] != "cpu":
                return None
            values = [int(v) for v in parts[1:]]
            idle = values[3] + (values[4] if len(values) > 4 else 0)
            total = sum(values)
            return total, idle
        except (OSError, ValueError, IndexError):
            return None

    def _get_cpu_percent(self) -> float:
        current = self._read_cpu_times()
        if current is None:
            return 0.0
        with self._lock:
            prev = self._prev_cpu
            self._prev_cpu = current
        if prev is None:
            return 0.0
        total_delta = current[0] - prev[0]
        idle_delta = current[1] - prev[1]
        if total_delta <= 0:
            return 0.0
        usage = (1.0 - (idle_delta / total_delta)) * 100.0
        return round(max(0.0, min(100.0, usage)), 1)

    @staticmethod
    def _read_memory() -> dict[str, Any]:
        info: dict[str, int] = {}
        try:
            with open("/proc/meminfo", "r", encoding="utf-8") as fh:
                for line in fh:
                    if ":" not in line:
                        continue
                    key, rest = line.split(":", 1)
                    parts = rest.strip().split()
                    if parts:
                        info[key] = int(parts[0]) * 1024  # kB -> bytes
        except (OSError, ValueError):
            return {
                "total_bytes": 0,
                "used_bytes": 0,
                "available_bytes": 0,
                "percent": 0.0,
                "swap_total_bytes": 0,
                "swap_used_bytes": 0,
                "swap_percent": 0.0,
            }

        total = info.get("MemTotal", 0)
        available = info.get("MemAvailable", info.get("MemFree", 0))
        used = max(0, total - available)
        percent = round((used / total) * 100.0, 1) if total > 0 else 0.0

        swap_total = info.get("SwapTotal", 0)
        swap_free = info.get("SwapFree", 0)
        swap_used = max(0, swap_total - swap_free)
        swap_percent = round((swap_used / swap_total) * 100.0, 1) if swap_total > 0 else 0.0

        return {
            "total_bytes": total,
            "used_bytes": used,
            "available_bytes": available,
            "percent": percent,
            "swap_total_bytes": swap_total,
            "swap_used_bytes": swap_used,
            "swap_percent": swap_percent,
        }

    @staticmethod
    def _read_disk(path: str) -> dict[str, Any]:
        try:
            st = os.statvfs(path)
            total = st.f_blocks * st.f_frsize
            free = st.f_bavail * st.f_frsize
            used = max(0, total - (st.f_bfree * st.f_frsize))
            percent = round((used / total) * 100.0, 1) if total > 0 else 0.0
            return {
                "path": path,
                "total_bytes": total,
                "used_bytes": used,
                "free_bytes": free,
                "percent": percent,
            }
        except OSError:
            return {
                "path": path,
                "total_bytes": 0,
                "used_bytes": 0,
                "free_bytes": 0,
                "percent": 0.0,
            }

    @staticmethod
    def _read_load_avg() -> tuple[float, float, float]:
        try:
            one, five, fifteen = os.getloadavg()
            return round(one, 2), round(five, 2), round(fifteen, 2)
        except OSError:
            return 0.0, 0.0, 0.0

    @staticmethod
    def _read_uptime() -> int:
        try:
            with open("/proc/uptime", "r", encoding="utf-8") as fh:
                return int(float(fh.read().split()[0]))
        except (OSError, ValueError, IndexError):
            return 0

    @staticmethod
    def _read_temperature() -> Optional[float]:
        thermal_path = Path("/sys/class/thermal/thermal_zone0/temp")
        if thermal_path.is_file():
            try:
                raw = thermal_path.read_text(encoding="utf-8").strip()
                return round(int(raw) / 1000.0, 1)
            except (OSError, ValueError):
                return None
        return None

    @staticmethod
    def _check_service_active(service_name: str) -> str:
        try:
            res = subprocess.run(
                ["systemctl", "is-active", service_name],
                capture_output=True,
                text=True,
                timeout=3,
                check=False,
            )
            status = res.stdout.strip()
            return status if status else "unknown"
        except (OSError, subprocess.SubprocessError):
            return "unknown"

    @staticmethod
    def _read_release_manifest() -> dict[str, str]:
        manifest_path = Path("/etc/print-server-release")
        result: dict[str, str] = {}
        if manifest_path.is_file():
            try:
                for line in manifest_path.read_text(encoding="utf-8").splitlines():
                    line = line.strip()
                    if not line or line.startswith("#") or "=" not in line:
                        continue
                    k, v = line.split("=", 1)
                    result[k.strip().lower()] = v.strip()
            except OSError:
                pass
        if not result.get("version"):
            here = Path(__file__).resolve().parent
            for ver_file in (here / "VERSION", here.parent / "VERSION"):
                if ver_file.is_file():
                    try:
                        v = ver_file.read_text(encoding="utf-8").strip()
                        if v:
                            result["version"] = v
                            break
                    except OSError:
                        pass
        return result

    @staticmethod
    def _detect_ip() -> str:
        try:
            with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as s:
                s.connect(("1.1.1.1", 80))
                return s.getsockname()[0]
        except OSError:
            try:
                return socket.gethostbyname(socket.gethostname())
            except OSError:
                return "127.0.0.1"
