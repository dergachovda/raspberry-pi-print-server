"""Authentication and session management for the Print Server Dashboard.

Uses Python 3 stdlib only (PBKDF2-HMAC-SHA256 + signed session cookies)
so it runs cleanly with minimal RAM on a Raspberry Pi Zero W.
"""

from __future__ import annotations

import base64
import hashlib
import hmac
import json
import os
import secrets
import threading
import time
from pathlib import Path
from typing import Optional

PBKDF2_ITERATIONS = 120_000
SESSION_TTL_SECONDS = 12 * 3600  # 12 hours
MAX_FAILED_ATTEMPTS = 5
LOCKOUT_SECONDS = 60


class AuthManager:
    """Manages admin password verification and HMAC-signed session tokens."""

    def __init__(
        self,
        config_path: Path,
        env_password: Optional[str] = None,
    ) -> None:
        self.config_path = Path(config_path)
        self._env_password = env_password if env_password else None
        self._secret_key = secrets.token_bytes(32)
        self._lock = threading.Lock()
        self._failed_attempts: dict[str, list[float]] = {}
        self._revoked_tokens: set[str] = set()

    def is_configured(self) -> bool:
        """Return True if an admin password/PIN is configured."""
        if self._env_password:
            return True
        data = self._read_config()
        return bool(data and data.get("password_hash") and data.get("salt"))

    def set_password(self, password: str) -> None:
        """Hash and persist a new admin password/PIN."""
        if not password or len(password) < 4:
            raise ValueError("Admin PIN/password must be at least 4 characters.")

        salt = secrets.token_bytes(16)
        dk = hashlib.pbkdf2_hmac(
            "sha256",
            password.encode("utf-8"),
            salt,
            PBKDF2_ITERATIONS,
        )
        payload = {
            "algorithm": "pbkdf2_sha256",
            "iterations": PBKDF2_ITERATIONS,
            "salt": base64.b64encode(salt).decode("ascii"),
            "password_hash": base64.b64encode(dk).decode("ascii"),
            "updated_at": int(time.time()),
        }
        self.config_path.parent.mkdir(parents=True, exist_ok=True)
        tmp_path = self.config_path.with_suffix(".tmp")
        with open(tmp_path, "w", encoding="utf-8") as fh:
            json.dump(payload, fh, indent=2)
            fh.write("\n")
        try:
            os.chmod(tmp_path, 0o600)
        except OSError:
            pass
        os.replace(tmp_path, self.config_path)

    def verify_password(self, password: str, client_ip: str = "unknown") -> tuple[bool, Optional[str]]:
        """Verify an admin password with simple per-IP rate limiting."""
        now = time.time()
        with self._lock:
            attempts = [t for t in self._failed_attempts.get(client_ip, []) if now - t < LOCKOUT_SECONDS]
            self._failed_attempts[client_ip] = attempts
            if len(attempts) >= MAX_FAILED_ATTEMPTS:
                wait = int(LOCKOUT_SECONDS - (now - attempts[0])) + 1
                return False, f"Too many failed attempts. Try again in {wait}s."

        valid = False
        if self._env_password is not None:
            valid = hmac.compare_digest(password, self._env_password)
        else:
            data = self._read_config()
            if not data:
                return False, "Admin password is not configured on this server."
            try:
                salt = base64.b64decode(data["salt"])
                expected = base64.b64decode(data["password_hash"])
                iterations = int(data.get("iterations", PBKDF2_ITERATIONS))
                candidate = hashlib.pbkdf2_hmac(
                    "sha256",
                    password.encode("utf-8"),
                    salt,
                    iterations,
                )
                valid = hmac.compare_digest(candidate, expected)
            except (KeyError, ValueError, TypeError):
                return False, "Corrupted auth configuration."

        with self._lock:
            if valid:
                self._failed_attempts.pop(client_ip, None)
            else:
                self._failed_attempts.setdefault(client_ip, []).append(now)

        if not valid:
            return False, "Invalid PIN or password."
        return True, None

    def create_session_token(self) -> str:
        """Create an HMAC-signed session token."""
        exp = int(time.time()) + SESSION_TTL_SECONDS
        nonce = secrets.token_hex(12)
        body = f"{exp}.{nonce}".encode("ascii")
        sig = hmac.new(self._secret_key, body, hashlib.sha256).hexdigest()
        return f"{exp}.{nonce}.{sig}"

    def validate_session_token(self, token: Optional[str]) -> bool:
        """Validate a session token's signature, expiration, and revocation."""
        if not token:
            return False
        with self._lock:
            if token in self._revoked_tokens:
                return False
        parts = token.split(".")
        if len(parts) != 3:
            return False
        exp_str, nonce, sig = parts
        try:
            exp = int(exp_str)
        except ValueError:
            return False
        if exp < int(time.time()):
            return False
        body = f"{exp_str}.{nonce}".encode("ascii")
        expected_sig = hmac.new(self._secret_key, body, hashlib.sha256).hexdigest()
        return hmac.compare_digest(sig, expected_sig)

    def revoke_session_token(self, token: Optional[str]) -> None:
        """Revoke an active session token on logout."""
        if not token:
            return
        with self._lock:
            self._revoked_tokens.add(token)
            if len(self._revoked_tokens) > 512:
                self._revoked_tokens.clear()

    def _read_config(self) -> Optional[dict]:
        if not self.config_path.is_file():
            return None
        try:
            with open(self.config_path, "r", encoding="utf-8") as fh:
                return json.load(fh)
        except (OSError, json.JSONDecodeError):
            return None
