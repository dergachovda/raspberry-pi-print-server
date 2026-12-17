"""Automated tests for the Raspberry Pi Print Server Web Dashboard."""

from __future__ import annotations

import json
import sys
import tempfile
import threading
import unittest
from http.server import ThreadingHTTPServer
from pathlib import Path
from urllib.error import HTTPError
from urllib.request import Request, urlopen

REPO_ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(REPO_ROOT / "dashboard"))

from auth import AuthManager  # noqa: E402
from cups_manager import CupsError, CupsManager  # noqa: E402
from server import DashboardApp, make_handler_class  # noqa: E402
from system_metrics import SystemMetricsCollector  # noqa: E402


class AuthManagerTests(unittest.TestCase):
    def test_set_verify_and_session_lifecycle(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            auth = AuthManager(Path(tmp) / "auth.json")
            self.assertFalse(auth.is_configured())

            with self.assertRaises(ValueError):
                auth.set_password("123")

            auth.set_password("987654")
            self.assertTrue(auth.is_configured())

            ok, err = auth.verify_password("987654", "10.0.0.2")
            self.assertTrue(ok)
            self.assertIsNone(err)

            ok, err = auth.verify_password("wrong", "10.0.0.2")
            self.assertFalse(ok)
            self.assertIsNotNone(err)

            token = auth.create_session_token()
            self.assertTrue(auth.validate_session_token(token))
            auth.revoke_session_token(token)
            self.assertFalse(auth.validate_session_token(token))


class CupsManagerValidationTests(unittest.TestCase):
    def test_invalid_inputs_rejected(self) -> None:
        cups = CupsManager(mock=True)
        with self.assertRaises(CupsError):
            cups.add_printer("bad name with spaces", "usb://HP/Test", "raw")
        with self.assertRaises(CupsError):
            cups.add_printer("ValidName", "file:///etc/passwd", "raw")
        with self.assertRaises(CupsError):
            cups.cancel_job("not-a-valid-job;rm -rf /")


class DashboardHTTPTests(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory()
        self.auth = AuthManager(Path(self._tmp.name) / "auth.json")
        self.auth.set_password("testpin123")
        self.metrics = SystemMetricsCollector()
        self.cups = CupsManager(mock=True)
        self.app = DashboardApp(
            auth=self.auth,
            metrics=self.metrics,
            cups=self.cups,
            use_tls=False,
            port=0,
        )
        handler = make_handler_class(self.app)
        self.server = ThreadingHTTPServer(("127.0.0.1", 0), handler)
        self.port = self.server.server_address[1]
        self.base_url = f"http://127.0.0.1:{self.port}"
        self._thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        self._thread.start()

    def tearDown(self) -> None:
        self.server.shutdown()
        self.server.server_close()
        self._tmp.cleanup()

    def _req(
        self,
        path: str,
        method: str = "GET",
        body: dict | None = None,
        token: str | None = None,
    ) -> tuple[int, dict | str]:
        headers = {}
        data = None
        if body is not None:
            data = json.dumps(body).encode("utf-8")
            headers["Content-Type"] = "application/json"
        if token:
            headers["Authorization"] = f"Bearer {token}"
        req = Request(self.base_url + path, data=data, headers=headers, method=method)
        try:
            with urlopen(req, timeout=5) as resp:
                raw = resp.read().decode("utf-8")
                ct = resp.headers.get("Content-Type", "")
                return resp.status, (json.loads(raw) if "application/json" in ct else raw)
        except HTTPError as err:
            raw = err.read().decode("utf-8")
            try:
                return err.code, json.loads(raw)
            except json.JSONDecodeError:
                return err.code, raw

    def test_public_endpoints_and_static_assets(self) -> None:
        status, html = self._req("/")
        self.assertEqual(status, 200)
        self.assertIn("Pi Print Server", html)

        status, health = self._req("/api/health")
        self.assertEqual(status, 200)
        self.assertEqual(health["status"], "ok")

        status, sys_data = self._req("/api/system")
        self.assertEqual(status, 200)
        self.assertIn("cpu", sys_data)
        self.assertIn("memory", sys_data)
        self.assertIn("disk", sys_data)

        status, printers = self._req("/api/printers")
        self.assertEqual(status, 200)
        self.assertEqual(len(printers["printers"]), 2)

        status, ps1 = self._req("/api/client-setup/windows-script?queue=HPLaserJetM15a_Raw&host=192.168.1.50&scheme=http")
        self.assertEqual(status, 200)
        self.assertIn("http://192.168.1.50:631/printers/HPLaserJetM15a_Raw", ps1)

    def test_admin_endpoints_require_auth_and_work_when_unlocked(self) -> None:
        # Unauthenticated admin call must return 401
        status, _ = self._req("/api/admin/devices")
        self.assertEqual(status, 401)

        # Wrong password
        status, _ = self._req("/api/auth/login", method="POST", body={"password": "wrong"})
        self.assertEqual(status, 401)

        # Correct password
        status, login = self._req("/api/auth/login", method="POST", body={"password": "testpin123"})
        self.assertEqual(status, 200)
        token = login["token"]

        # Scan devices
        status, devs = self._req("/api/admin/devices", token=token)
        self.assertEqual(status, 200)
        self.assertGreaterEqual(len(devs["devices"]), 1)

        # Search models
        status, models = self._req("/api/admin/models?q=raw", token=token)
        self.assertEqual(status, 200)
        self.assertTrue(any(m["model"] == "raw" for m in models["models"]))

        # Install printer + paired _Raw queue
        status, added = self._req(
            "/api/admin/printers",
            method="POST",
            body={
                "name": "OfficeLaser",
                "uri": "usb://HP/LaserJet%20M14-M17?serial=999",
                "model": "drv:///hpcups.drv/hp-laserjet_m14-m17.ppd",
                "description": "Office LaserJet",
                "create_raw_pair": True,
                "set_default": True,
            },
            token=token,
        )
        self.assertEqual(status, 201)
        self.assertEqual(added["created"], ["OfficeLaser", "OfficeLaser_Raw"])

        # Print test page and cancel job
        status, test_res = self._req("/api/admin/printers/OfficeLaser/test", method="POST", body={}, token=token)
        self.assertEqual(status, 200)
        self.assertIn("OfficeLaser-", test_res["message"])

        status, jobs = self._req("/api/jobs")
        self.assertEqual(len(jobs["jobs"]), 1)
        job_id = jobs["jobs"][0]["id"]

        status, _ = self._req(f"/api/admin/jobs/{job_id}", method="DELETE", token=token)
        self.assertEqual(status, 200)

        # Remove printer
        status, _ = self._req("/api/admin/printers/OfficeLaser_Raw", method="DELETE", token=token)
        self.assertEqual(status, 200)

        # Logout revokes token
        status, _ = self._req("/api/auth/logout", method="POST", body={}, token=token)
        self.assertEqual(status, 200)
        status, _ = self._req("/api/admin/devices", token=token)
        self.assertEqual(status, 401)


if __name__ == "__main__":
    unittest.main()
