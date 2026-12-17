# Changelog — Print Server

All notable changes to `raspberry-pi-print-server` are documented here.
This project follows [Semantic Versioning](https://semver.org/).

## [1.2.0] - 2026-12-17

### Added
- **Raspberry Pi Web Dashboard** (`dashboard/`) — zero-dependency Python 3 HTTPS webserver on port 443 (with HTTP→HTTPS redirect on port 80), reusing `/etc/cups/ssl/printserver.crt|.key` (with self-signed fallback):
  - **System Metrics**: live CPU load & sparkline, 1m/5m/15m load averages, CPU temperature, RAM/swap usage & sparkline, SD card storage, uptime, CUPS service status, and version badge.
  - **Printer Status & Queue Management**: live CUPS printer cards and active job table with admin actions (Test Page, Pause/Resume, Set Default, Remove, Cancel Job / Cancel All).
  - **Server-Side Printer Installation Wizard**: scan connected USB/network printers (`lpinfo -v`), search CUPS drivers/PPDs (`lpinfo -m`), and install queues (with optional `_Raw` pairing for fast Windows PDF printing).
  - **Client Setup Hub**: OS-specific setup guides (Windows, macOS, Linux, iOS/Android), copyable IPP/Raw URLs, and a one-click downloadable Windows `.ps1` installer pre-filled for the Pi.
  - **Access Control**: read-only dashboard open on LAN; PBKDF2-SHA256 admin PIN/password with `HttpOnly` signed session cookies required for admin mutations.
- Systemd service unit (`dashboard/print-server-dashboard.service`) and automated installation in `scripts/setup.sh` (Phase 5).
- Automated unit & HTTP API test suite (`tests/test_dashboard.py`).

### Fixed
- Added `IPQoS cs0 cs0` in `/etc/ssh/sshd_config.d/99-pi-zero-wifi.conf` (via `scripts/setup.sh`) and `-o IPQoS=cs0` + single-bundle `scp -O` transfer in `scripts/upload.sh` to prevent non-interactive SSH/SCP stalls on Raspberry Pi Zero W Wi-Fi (`brcmfmac`).
- Surfaced project version prominently in the web dashboard header badge, `/api/health`, and `scripts/setup.sh` startup & summary banners.

## [1.1.0] - 2026-12-17

### Added
- Auto-configuration of both CUPS queues in `scripts/setup.sh` when the USB printer is connected:
  - `HPLaserJetM15a` (`hpcups`) for AirPrint / iOS / Android / Linux
  - `HPLaserJetM15a_Raw` (`-m raw`) for fast Windows PDF printing (offloads rasterization to Windows, eliminating multi-minute Pi Zero W CPU delays)
- Automatic TLS certificate installation in `scripts/setup.sh` when staged `printserver.crt` / `printserver.key` files are present.
- `scripts/setup-tls.ps1` — Windows PowerShell script using `mkcert` to generate a locally trusted HTTPS certificate (`IP`, `printserver.local`, `printserver`), install the local Root CA into Windows, and deploy to `/etc/cups/ssl/` on the Pi.
- `scripts/add-windows-printer.ps1` — Windows PowerShell script to automatically add the `HPLaserJetM15a_Raw` IPP printer using the `HP LaserJet M14-M17 PCLmS` driver.

### Fixed
- Replaced unsupported `DefaultErrorPolicy` directive in `/etc/cups/cupsd.conf` (which logged `Unknown directive DefaultErrorPolicy` in CUPS 2.4+) with per-printer `-o printer-error-policy=retry-job` via `lpadmin`.

## [1.0.0] - 2026-12-15

### Added
- First verified end-to-end production release on Raspberry Pi Zero W (`armv6l`) with HP LaserJet Pro M15a (`usb://` + `hpcups`, test page printed and network sharing verified).
- Added `-o DPkg::Lock::Timeout=120` to all `apt-get` calls in `scripts/setup.sh` so setup waits cleanly if background `apt-daily` temporarily holds the `dpkg` lock.

## [0.2.1] - 2026-12-15

### Changed
- Updated `scripts/upload.sh` to default `REMOTE_DIR` to `~` (with optional second argument override) instead of hardcoding `/home/pi`.

### Fixed
- Fixed missing `elapsed` duration calculation in `phase4_cups_config` of `scripts/setup.sh`.
- Fixed Phase 4 printer detection check to use `lpstat -v` instead of `lpstat -p -d | grep -i "device"`.
- Fixed `check_root` and `main()` startup order in `scripts/setup.sh` so non-root runs exit cleanly without `tee` log errors and `$LOG_FILE` is initialized before `detect_network`.
- Fixed Phase 5 `lpinfo`/`lpstat` error handling so fallback warnings trigger properly without pipeline masking.
- Fixed `scripts/upload.sh` `VERSION` fallback to report `unknown` when `VERSION` is missing or empty.

## [0.2.0] - 2026-12-15

### Added
- Script and installation versioning (`SCRIPT_VERSION`, `--version`, `/etc/print-server-release` manifest, and `upload.sh` build metadata).
- `DefaultErrorPolicy retry-job` and `PreserveJobFiles No` in `cupsd.conf` for headless reliability and SD card longevity.
- Wi-Fi power-save disablement (`iw dev wlan0 set power_save off` + persistent udev rule).
- `cupsd -t` config validation before restarting CUPS.

### Changed
- Replaced `hostname -I` / `/24` assumption with `detect_network()` (`ip -4 route get` / `ip -4 -o addr` + CIDR calculation).
- Reordered `cupsctl` before custom `cupsd.conf` patching to avoid directive clobbering.
- Replaced `netstat -tuln` with `ss -tuln`.
- Standardized printer name (`HPLaserJetM15a`), PPD (`drv:///hpcups.drv/hp-laserjet_m14-m17.ppd`), and `usb://` URI across scripts and docs.
- Updated `upload.sh` default target to `pi@printserver.local`.

### Removed
- Heavy/unused packages from `setup.sh` (`build-essential`, `*-dev` headers, `hplip-gui`).
- Unused `printadmin` system user creation.

### Fixed
- Corrected Pi Zero W OS requirement to **Raspberry Pi OS Lite (32-bit)** across `README.md` and `docs/os-selection.md`.
- Fixed broken `wget` path, log path (`/var/log/print-server-setup.log`), and `cupsd -t` command in `docs/`.

## [0.1.0] - 2026-05-31

### Added
- Initial CUPS + HPLIP setup script (`scripts/setup.sh`), `scripts/upload.sh`, and documentation (`README.md`, `docs/`).
