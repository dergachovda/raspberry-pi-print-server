# 🖨️ Print Server — Raspberry Pi Zero W

A headless network print server built on Raspberry Pi Zero W using CUPS and HP LaserJet Pro M15a.
Enables wireless printing from any device on the local network.

---

## Hardware

| Component | Spec |
|---|---|
| Board | Raspberry Pi Zero W |
| OS | Raspberry Pi OS Lite (32-bit) |
| RAM | 512 MB |
| Network | WiFi 802.11n (2.4GHz) |
| Printer | HP LaserJet Pro M15a (USB) |

---

## Setup Guide

### Prerequisites

- Raspberry Pi Zero W with Raspberry Pi OS Lite flashed
- SSH enabled (empty `ssh` file on boot partition)
- Pi connected to local network
- HP LaserJet Pro M15a connected via USB

> **Best Practice:** Set a static DHCP reservation for the Pi on your router so its IP address stays consistent for network printing, and keep CUPS configured with `ErrorPolicy retry-job` (applied by `setup.sh`) to avoid `stop-printer` pausing the queue on transient printer sleep or USB hiccups.

### 1. SSH into the Pi

```bash
ssh pi@<pi-ip>
```

### 2. Get the setup script

> **Note:** This repository is private. Choose one of the options below.

**Option A — Deploy via `upload.sh` from your local machine** *(recommended — includes web dashboard)*

Run this from the repo root on your local machine:
```bash
bash scripts/upload.sh pi@<pi-ip>
```

**Option B — Copy only `setup.sh` via SSH** *(CUPS only, without dashboard)*

```bash
cat scripts/setup.sh | ssh pi@<pi-ip> "cat > ~/setup.sh && chmod +x ~/setup.sh"
```

**Option B — Clone with a GitHub personal access token** *(on the Pi)*

1. Generate a token at [github.com/settings/tokens](https://github.com/settings/tokens) with `repo` scope
2. On the Pi:
```bash
git clone https://<your-token>@github.com/dergachovda/raspberry-pi-print-server.git
cd raspberry-pi-zero-w/raspberry-pi-print-server/scripts
chmod +x setup.sh
```

### 3. Run the setup script

```bash
sudo bash setup.sh
```

The script automatically:
- Updates system packages
- Installs CUPS and HP drivers (HPLIP)
- Configures CUPS for local network access (auto-detects subnet) and validates `cupsd.conf` with `cupsd -t`
- Auto-configures both `HPLaserJetM15a` (AirPrint/mobile) and `HPLaserJetM15a_Raw` (fast Windows PDF printing) with `printer-error-policy=retry-job` when the USB printer is connected
- Installs staged TLS certificates (`printserver.crt`/`printserver.key`) into `/etc/cups/ssl/` if present
- Disables Wi-Fi power saving to keep the print server reachable
- Logs everything to `/var/log/print-server-setup.log`

### 4. Add the printer

**USB connection:**
```bash
sudo hp-setup -i
```

**Or manually via CUPS CLI:**
```bash
# Find device URI (use the usb:// URI, not hp://)
lpinfo --include-schemes usb -v

# Add printer
sudo lpadmin -p HPLaserJetM15a -m drv:///hpcups.drv/hp-laserjet_m14-m17.ppd -E -v usb://HP/LaserJet%20Pro%20M15a

# Set as default
sudo lpadmin -d HPLaserJetM15a
```

> **Note:** Use the `usb://` device URI (not `hp://`) when adding the printer.

### 5. Verify

```bash
lpstat -p -d
```

---

## Usage

### Print from the Pi

```bash
# Print a file
lp -d HPLaserJetM15a /path/to/file.pdf

# Print plain text
echo "Hello, World!" | lp -d HPLaserJetM15a

# Check queue
lpq -P HPLaserJetM15a
```

### Print from any network device

The printer is automatically discoverable via **Bonjour/IPP** on the local network.

| Platform | How to add |
|---|---|
| macOS | System Settings → Printers → Add → AirPrint |
| Windows *(recommended — fast PDFs)* | Run `.\scripts\add-windows-printer.ps1 -PiHost <pi-ip>` (uses `HPLaserJetM15a_Raw`) |
| Linux | CUPS web UI or `lpadmin` |
| iOS/Android | AirPrint / Mopria (automatic discovery via `HPLaserJetM15a`) |

**Manual URLs:**
- **AirPrint / mobile / Linux:** `ipp://<pi-ip>:631/printers/HPLaserJetM15a`
- **Windows (fast raw queue):** `http://<pi-ip>:631/printers/HPLaserJetM15a_Raw` *(with `HP LaserJet M14-M17 PCLmS` driver)*

### Web Dashboard (HTTPS)

The Pi runs a lightweight, zero-dependency Python 3 web dashboard on **port 443** (with an automatic HTTP→HTTPS redirect on **port 80**), reusing the TLS certificate from `/etc/cups/ssl/printserver.crt`:

```
https://<pi-ip>/
```

Features:
- **System Metrics**: Live CPU load, memory/swap, SD card usage, CPU temperature, uptime, and CUPS status.
- **Printer Status & Queue**: Live status of all CUPS queues and active jobs (pause/resume, set default, test page, cancel jobs).
- **Install Printer on Pi**: Scan connected USB/network printers, search CUPS drivers/PPDs, and add queues (with optional `_Raw` queue pairing).
- **Connect Devices**: OS-specific setup guides (Windows, macOS, Linux, iOS/Android) with copyable IPP URLs and a one-click downloadable Windows `.ps1` installer.

**Access Control:**
- Viewing metrics, printer status, and device setup guides is open on your local network.
- Admin actions (adding/removing printers, test print, pause/resume, cancelling jobs) require unlocking with the admin PIN/password.
- An initial 6-digit PIN is generated during `setup.sh` (or set via `DASHBOARD_ADMIN_PASSWORD`). Change it anytime on the Pi:
  ```bash
  sudo python3 /opt/print-server-dashboard/server.py --set-password
  ```
- Manage the dashboard service:
  ```bash
  sudo systemctl status print-server-dashboard
  sudo journalctl -u print-server-dashboard -f
  ```
- Local preview/development on your PC (with mock CUPS data):
  ```bash
  DASHBOARD_ADMIN_PASSWORD=1234 python3 dashboard/server.py --no-tls --port 8080 --http-port 0 --mock
  ```

### CUPS Web Admin

```
http://<pi-ip>:631
```

For remote administration (`/admin`), use HTTPS—CUPS enforces TLS for remote admin access:

```
https://<pi-ip>:631/admin
```

To replace CUPS's self-signed certificate with a locally trusted HTTPS certificate on Windows (removes browser "Not secure" warnings):

```powershell
.\scripts\setup-tls.ps1 -PiHost <pi-ip>
```

Login with `pi` user credentials.

---

## Maintenance

### Check CUPS status

```bash
sudo systemctl status cups
```

### Restart CUPS

```bash
sudo systemctl restart cups
```

### View logs

```bash
# Setup log
sudo tail -f /var/log/print-server-setup.log

# CUPS error log
sudo tail -f /var/log/cups/error_log

# CUPS access log
sudo tail -f /var/log/cups/access_log
```

### Update system packages

```bash
sudo apt update && sudo apt upgrade -y
sudo systemctl restart cups
```

### Clear print queue

```bash
# Cancel all jobs
sudo cancel -a

# Cancel specific job
lpstat -o  # find job ID
cancel <job-id>
```

### Check installed version

```bash
# Installed version and repo commit on the Pi
cat /etc/print-server-release

# Script version
bash ~/setup.sh --version
```

### Re-run setup (idempotent)

```bash
# From local machine — re-transfer latest version
cat scripts/setup.sh | ssh pi@<pi-ip> "cat > ~/setup.sh && chmod +x ~/setup.sh"
ssh pi@<pi-ip> "sudo bash ~/setup.sh"
```

### Revert CUPS config

```bash
sudo cp /etc/cups/cupsd.conf.bak /etc/cups/cupsd.conf
sudo systemctl restart cups
```

---

## Project Structure

```
raspberry-pi-print-server/
├── README.md               ← this file
├── VERSION                 ← project semantic version (1.2.0)
├── CHANGELOG.md            ← release history
├── dashboard/              ← lightweight Python 3 HTTPS web dashboard
│   ├── server.py           ← HTTPS webserver, REST API & HTTP->HTTPS redirector
│   ├── system_metrics.py   ← /proc & /sys CPU, RAM, disk, temp, uptime collector
│   ├── cups_manager.py     ← CUPS CLI wrapper (status, jobs, scan, install)
│   ├── auth.py             ← salted PBKDF2 admin PIN & signed session cookies
│   ├── print-server-dashboard.service ← systemd unit file
│   └── static/             ← zero-dependency HTML/CSS/JS dashboard UI
├── tests/
│   └── test_dashboard.py   ← automated unit & HTTP API tests
├── scripts/
│   ├── setup.sh            ← automated Pi setup script (CUPS, queues, dashboard, TLS, Wi-Fi PM)
│   ├── upload.sh           ← helper script to upload scripts + dashboard + build metadata to the Pi
│   ├── setup-tls.ps1       ← Windows script to generate & deploy trusted mkcert HTTPS cert
│   └── add-windows-printer.ps1 ← Windows script to add the fast Raw IPP printer
├── config/                 ← optional/empty (CUPS config snapshots)
└── docs/
    ├── SETUP.md            ← detailed setup guide
    ├── CUPS-config.md      ← CUPS configuration reference
    └── os-selection.md     ← OS selection decision
```

---

## Troubleshooting

| Problem | Fix |
|---|---|
| CUPS not starting | `sudo journalctl -u cups -n 50` |
| Printer not detected | `lsusb \| grep -i hp` — check USB connection |
| Cannot print from network | Check `cupsd.conf` subnet matches your network |
| Permission denied | Ensure user is in `lpadmin` group: `groups pi` |
| Setup script fails | Check `/var/log/print-server-setup.log` |

---

## Related Docs

- [Changelog](CHANGELOG.md)
- [Detailed Setup Guide](docs/SETUP.md)
- [CUPS Configuration Reference](docs/CUPS-config.md)
- [OS Selection Decision](docs/os-selection.md)
- [CUPS Official Docs](https://www.cups.org/)
- [HPLIP Project](https://hplipopensource.com/)
