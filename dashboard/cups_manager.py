"""CUPS printer status, queue management, and printer installation wrapper.

Executes CUPS CLI tools (lpstat, lpinfo, lpadmin, cupsenable, cupsdisable,
lp, cancel) safely with shell=False and strict input validation.
Supports a mock mode (--mock) for local UI/API development without CUPS.
"""

from __future__ import annotations

import re
import subprocess
import threading
import time
from typing import Any, Optional

PRINTER_NAME_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$")
JOB_ID_RE = re.compile(r"^[A-Za-z0-9._-]+-\d+$")
ALLOWED_URI_SCHEMES = ("usb://", "ipp://", "ipps://", "socket://", "lpd://", "http://", "https://", "dnssd://", "hp://")


class CupsError(RuntimeError):
    """Raised when a CUPS operation fails or receives invalid input."""


class CupsManager:
    """Interfaces with local CUPS commands to inspect and manage printers."""

    def __init__(self, mock: bool = False) -> None:
        self.mock = mock
        self._lock = threading.Lock()
        self._models_cache: tuple[float, list[dict[str, str]]] = (0.0, [])
        self._mock_printers: list[dict[str, Any]] = [
            {
                "name": "HPLaserJetM15a",
                "state": "idle",
                "enabled": True,
                "accepting": True,
                "is_default": True,
                "uri": "usb://HP/LaserJet%20M14-M17?serial=MOCK1234",
                "description": "HP LaserJet Pro M15a",
                "is_raw": False,
                "status_message": "Ready to print",
            },
            {
                "name": "HPLaserJetM15a_Raw",
                "state": "idle",
                "enabled": True,
                "accepting": True,
                "is_default": False,
                "uri": "usb://HP/LaserJet%20M14-M17?serial=MOCK1234",
                "description": "HP LaserJet Pro M15a (Raw - Fast Windows)",
                "is_raw": True,
                "status_message": "Ready to print",
            },
        ]
        self._mock_jobs: list[dict[str, Any]] = []
        self._mock_job_seq = 100

    # ------------------------------------------------------------------
    # Read operations
    # ------------------------------------------------------------------

    def list_printers(self) -> list[dict[str, Any]]:
        if self.mock:
            return [dict(p) for p in self._mock_printers]

        default_printer = self._get_default_printer()
        uris = self._get_device_uris()
        accepting_map = self._get_accepting_map()
        descriptions = self._get_descriptions()

        res = self._run(["lpstat", "-p"], allow_fail=True)
        printers: list[dict[str, Any]] = []
        current: Optional[dict[str, Any]] = None

        for raw_line in res.stdout.splitlines():
            line = raw_line.rstrip()
            m = re.match(r"^printer\s+(\S+)\s+(.*)$", line)
            if m:
                if current:
                    printers.append(current)
                name = m.group(1)
                rest = m.group(2)
                lower = rest.lower()
                if "disabled" in lower:
                    state = "disabled"
                    enabled = False
                elif "now printing" in lower:
                    state = "printing"
                    enabled = True
                elif "is idle" in lower:
                    state = "idle"
                    enabled = True
                else:
                    state = "unknown"
                    enabled = "disabled" not in lower

                uri = uris.get(name, "")
                desc = descriptions.get(name, "")
                is_raw = name.lower().endswith("_raw") or "(raw" in desc.lower()
                current = {
                    "name": name,
                    "state": state,
                    "enabled": enabled,
                    "accepting": accepting_map.get(name, True),
                    "is_default": name == default_printer,
                    "uri": uri,
                    "description": desc or name,
                    "is_raw": is_raw,
                    "status_message": rest.strip(),
                }
            elif current and line.strip():
                # Continuation lines from lpstat -p often hold printer reason/alerts
                extra = line.strip()
                if extra and extra not in current["status_message"]:
                    current["status_message"] = f"{current['status_message']} — {extra}"

        if current:
            printers.append(current)

        return printers

    def list_jobs(self) -> list[dict[str, Any]]:
        if self.mock:
            return [dict(j) for j in self._mock_jobs]

        res = self._run(["lpstat", "-W", "not-completed", "-o"], allow_fail=True)
        jobs: list[dict[str, Any]] = []
        for raw_line in res.stdout.splitlines():
            line = raw_line.strip()
            if not line:
                continue
            parts = line.split(None, 4)
            if len(parts) < 3:
                continue
            job_id = parts[0]
            printer = job_id.rsplit("-", 1)[0] if "-" in job_id else "unknown"
            user = parts[1]
            size = parts[2]
            submitted = parts[3] + (" " + parts[4] if len(parts) > 4 else "") if len(parts) > 3 else ""
            jobs.append(
                {
                    "id": job_id,
                    "printer": printer,
                    "user": user,
                    "size_bytes": int(size) if size.isdigit() else 0,
                    "submitted": submitted,
                }
            )
        return jobs

    def discover_devices(self) -> list[dict[str, Any]]:
        """Discover connected USB and network printers via lpinfo -v."""
        if self.mock:
            return [
                {
                    "device_class": "direct",
                    "uri": "usb://HP/LaserJet%20M14-M17?serial=MOCK1234",
                    "scheme": "usb",
                    "recommended": True,
                    "warning": "",
                },
                {
                    "device_class": "direct",
                    "uri": "hp:/usb/HP_LaserJet_M14-M17?serial=MOCK1234",
                    "scheme": "hp",
                    "recommended": False,
                    "warning": "Avoid hp:// backend for HP LaserJet M15a — use the usb:// URI instead.",
                },
            ]

        res = self._run(["lpinfo", "-v"], timeout=20)
        devices: list[dict[str, Any]] = []
        seen_uris: set[str] = set()

        for raw_line in res.stdout.splitlines():
            line = raw_line.strip()
            if not line:
                continue
            parts = line.split(None, 1)
            if len(parts) != 2:
                continue
            dev_class, uri = parts
            if "://" not in uri and not uri.startswith("hp:/"):
                continue
            if uri in seen_uris:
                continue
            seen_uris.add(uri)

            scheme = uri.split(":", 1)[0].lower()
            warning = ""
            recommended = scheme == "usb"
            if scheme == "hp":
                warning = "HPLIP hp:// backend can silently drop jobs on HP LaserJet M15a — prefer usb://."

            devices.append(
                {
                    "device_class": dev_class,
                    "uri": uri,
                    "scheme": scheme,
                    "recommended": recommended,
                    "warning": warning,
                }
            )

        # Put USB devices first
        devices.sort(key=lambda d: (0 if d["scheme"] == "usb" else 1, d["uri"]))
        return devices

    def search_models(self, query: str = "", limit: int = 80) -> list[dict[str, str]]:
        """Search available CUPS PPD/driver models (cached for 5 minutes)."""
        now = time.time()
        with self._lock:
            cached_at, models = self._models_cache

        if not models or (now - cached_at) > 300:
            if self.mock:
                models = [
                    {"model": "raw", "description": "Raw Queue (Fast Windows PDF — no Pi rasterization)"},
                    {"model": "drv:///hpcups.drv/hp-laserjet_m14-m17.ppd", "description": "HP LaserJet M14-M17, hpcups (Recommended for AirPrint/Linux)"},
                    {"model": "everywhere", "description": "IPP Everywhere (Driverless network printer)"},
                    {"model": "drv:///sample.drv/generic.ppd", "description": "Generic PostScript Printer"},
                ]
            else:
                res = self._run(["lpinfo", "-m"], timeout=25)
                parsed: list[dict[str, str]] = [
                    {"model": "raw", "description": "Raw Queue (Fast Windows PDF — bypasses Pi CPU rasterization)"},
                    {"model": "everywhere", "description": "IPP Everywhere (Driverless network printer)"},
                ]
                for raw_line in res.stdout.splitlines():
                    line = raw_line.strip()
                    if not line:
                        continue
                    parts = line.split(None, 1)
                    if len(parts) == 2:
                        parsed.append({"model": parts[0], "description": parts[1]})
                models = parsed

            with self._lock:
                self._models_cache = (now, models)

        q = query.strip().lower()
        if not q:
            # Show raw, everywhere, and HP/LaserJet matches first
            priority = [m for m in models if m["model"] in ("raw", "everywhere") or "m14-m17" in m["model"].lower()]
            rest = [m for m in models if m not in priority]
            return (priority + rest)[:limit]

        tokens = q.split()
        matched = [
            m
            for m in models
            if all(tok in m["model"].lower() or tok in m["description"].lower() for tok in tokens)
        ]
        return matched[:limit]

    # ------------------------------------------------------------------
    # Admin write operations
    # ------------------------------------------------------------------

    def add_printer(
        self,
        name: str,
        uri: str,
        model: str,
        description: str = "",
        shared: bool = True,
        set_default: bool = False,
        create_raw_pair: bool = False,
    ) -> list[str]:
        """Install/configure a printer queue (and optionally a paired _Raw queue)."""
        self._validate_printer_name(name)
        self._validate_uri(uri)
        if not model or len(model) > 256 or any(c in model for c in ("\n", "\r", "\x00")):
            raise CupsError("Invalid printer driver/model.")
        desc = (description or name).strip()[:120]

        created: list[str] = []

        if self.mock:
            self._mock_upsert_printer(name, uri, desc, is_raw=(model == "raw"), set_default=set_default)
            created.append(name)
            if create_raw_pair and model != "raw":
                raw_name = f"{name}_Raw"
                self._validate_printer_name(raw_name)
                self._mock_upsert_printer(raw_name, uri, f"{desc} (Raw - Fast Windows)", is_raw=True, set_default=False)
                created.append(raw_name)
            return created

        cmd = [
            "lpadmin",
            "-p", name,
            "-v", uri,
            "-m", model,
            "-E",
            "-o", f"printer-is-shared={'true' if shared else 'false'}",
            "-o", "printer-error-policy=retry-job",
            "-D", desc,
        ]
        self._run(cmd, timeout=20)
        created.append(name)

        if set_default:
            self._run(["lpadmin", "-d", name], timeout=10)

        if create_raw_pair and model != "raw":
            raw_name = f"{name}_Raw"
            self._validate_printer_name(raw_name)
            raw_cmd = [
                "lpadmin",
                "-p", raw_name,
                "-v", uri,
                "-m", "raw",
                "-E",
                "-o", f"printer-is-shared={'true' if shared else 'false'}",
                "-o", "printer-error-policy=retry-job",
                "-D", f"{desc} (Raw - Fast Windows)",
            ]
            self._run(raw_cmd, timeout=20)
            created.append(raw_name)

        return created

    def remove_printer(self, name: str) -> None:
        self._validate_printer_name(name)
        if self.mock:
            self._mock_printers = [p for p in self._mock_printers if p["name"] != name]
            return
        self._run(["lpadmin", "-x", name], timeout=10)

    def set_printer_enabled(self, name: str, enabled: bool) -> None:
        self._validate_printer_name(name)
        if self.mock:
            for p in self._mock_printers:
                if p["name"] == name:
                    p["enabled"] = enabled
                    p["state"] = "idle" if enabled else "disabled"
                    p["status_message"] = "Ready to print" if enabled else "Paused by admin"
            return
        cmd = ["cupsenable", name] if enabled else ["cupsdisable", name]
        self._run(cmd, timeout=10)

    def set_default_printer(self, name: str) -> None:
        self._validate_printer_name(name)
        if self.mock:
            for p in self._mock_printers:
                p["is_default"] = p["name"] == name
            return
        self._run(["lpadmin", "-d", name], timeout=10)

    def print_test_page(self, name: str) -> str:
        self._validate_printer_name(name)
        if self.mock:
            self._mock_job_seq += 1
            job_id = f"{name}-{self._mock_job_seq}"
            self._mock_jobs.append(
                {
                    "id": job_id,
                    "printer": name,
                    "user": "dashboard",
                    "size_bytes": 256,
                    "submitted": time.strftime("%Y-%m-%d %H:%M:%S"),
                }
            )
            return f"request id is {job_id} (mock)"

        test_text = (
            "========================================\n"
            "  Raspberry Pi Print Server Test Page\n"
            "========================================\n"
            f"Printer Queue: {name}\n"
            f"Timestamp:     {time.strftime('%Y-%m-%d %H:%M:%S')}\n"
            "Status:        OK\n"
        )
        res = subprocess.run(
            ["lp", "-d", name, "-t", "Pi Dashboard Test Page"],
            input=test_text,
            capture_output=True,
            text=True,
            timeout=15,
            check=False,
        )
        if res.returncode != 0:
            raise CupsError(res.stderr.strip() or res.stdout.strip() or "Failed to submit test page.")
        return res.stdout.strip() or "Test page queued."

    def cancel_job(self, job_id: str) -> None:
        if not JOB_ID_RE.match(job_id):
            raise CupsError("Invalid job ID format.")
        if self.mock:
            self._mock_jobs = [j for j in self._mock_jobs if j["id"] != job_id]
            return
        self._run(["cancel", job_id], timeout=10)

    def cancel_all_jobs(self, printer: Optional[str] = None) -> None:
        if printer:
            self._validate_printer_name(printer)
        if self.mock:
            if printer:
                self._mock_jobs = [j for j in self._mock_jobs if j["printer"] != printer]
            else:
                self._mock_jobs = []
            return
        cmd = ["cancel", "-a", printer] if printer else ["cancel", "-a"]
        self._run(cmd, timeout=10)

    # ------------------------------------------------------------------
    # Internal helpers
    # ------------------------------------------------------------------

    def _mock_upsert_printer(self, name: str, uri: str, desc: str, is_raw: bool, set_default: bool) -> None:
        if set_default:
            for p in self._mock_printers:
                p["is_default"] = False
        self._mock_printers = [p for p in self._mock_printers if p["name"] != name]
        self._mock_printers.append(
            {
                "name": name,
                "state": "idle",
                "enabled": True,
                "accepting": True,
                "is_default": set_default,
                "uri": uri,
                "description": desc,
                "is_raw": is_raw,
                "status_message": "Ready to print",
            }
        )

    def _get_default_printer(self) -> Optional[str]:
        res = self._run(["lpstat", "-d"], allow_fail=True)
        for line in res.stdout.splitlines():
            m = re.search(r"system default destination:\s*(\S+)", line)
            if m:
                return m.group(1)
        return None

    def _get_device_uris(self) -> dict[str, str]:
        res = self._run(["lpstat", "-v"], allow_fail=True)
        uris: dict[str, str] = {}
        for line in res.stdout.splitlines():
            m = re.match(r"^device for\s+(\S+):\s+(.+)$", line.strip())
            if m:
                uris[m.group(1)] = m.group(2).strip()
        return uris

    def _get_accepting_map(self) -> dict[str, bool]:
        res = self._run(["lpstat", "-a"], allow_fail=True)
        result: dict[str, bool] = {}
        for line in res.stdout.splitlines():
            parts = line.split(None, 2)
            if len(parts) >= 2:
                result[parts[0]] = "not accepting" not in line.lower()
        return result

    def _get_descriptions(self) -> dict[str, str]:
        res = self._run(["lpstat", "-l", "-p"], allow_fail=True)
        result: dict[str, str] = {}
        current_name: Optional[str] = None
        for line in res.stdout.splitlines():
            m = re.match(r"^printer\s+(\S+)\s+", line)
            if m:
                current_name = m.group(1)
                continue
            if current_name and "Description:" in line:
                result[current_name] = line.split("Description:", 1)[1].strip()
        return result

    @staticmethod
    def _validate_printer_name(name: str) -> None:
        if not name or not PRINTER_NAME_RE.match(name):
            raise CupsError(
                "Printer name must start with a letter/number and contain only letters, numbers, '.', '_', or '-' (max 64 chars)."
            )

    @staticmethod
    def _validate_uri(uri: str) -> None:
        if not uri or len(uri) > 512 or any(c in uri for c in ("\n", "\r", "\x00", " ")):
            raise CupsError("Invalid device URI.")
        if not uri.startswith(ALLOWED_URI_SCHEMES) and not uri.startswith("hp:/"):
            raise CupsError(f"Unsupported device URI scheme: {uri}")

    @staticmethod
    def _run(cmd: list[str], timeout: int = 10, allow_fail: bool = False) -> subprocess.CompletedProcess[str]:
        try:
            res = subprocess.run(
                cmd,
                capture_output=True,
                text=True,
                timeout=timeout,
                check=False,
            )
        except FileNotFoundError as exc:
            if allow_fail:
                return subprocess.CompletedProcess(cmd, 127, "", str(exc))
            raise CupsError(f"Required CUPS command not found: {cmd[0]}") from exc
        except subprocess.TimeoutExpired as exc:
            raise CupsError(f"CUPS command timed out: {' '.join(cmd)}") from exc

        if res.returncode != 0 and not allow_fail:
            detail = res.stderr.strip() or res.stdout.strip() or f"exit code {res.returncode}"
            raise CupsError(detail)
        return res
