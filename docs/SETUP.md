# CUPS & HP Printer Setup Guide

Complete setup instructions for configuring CUPS and HP LaserJet Pro M15a printer on Raspberry Pi Zero W.

## Quick Start

> **Note:** Since this repository is private, `wget` from GitHub will fail without authentication. Upload the script from your local machine using `scripts/upload.sh` or `scp` instead.

```bash
# 1. Upload from your local machine (recommended for private repo):
#    ./scripts/upload.sh
#    or: scp scripts/setup.sh pi@<pi-ip>:~/

# Or if public/raw access is available:
wget https://raw.githubusercontent.com/dergachovda/raspberry-pi-print-server/main/scripts/setup.sh

# 2. Make it executable
chmod +x setup.sh

# 3. Run with sudo
sudo bash setup.sh

# 4. Follow on-screen prompts
```

## What the Script Does

### Phase 0: Hostname Configuration
- Sets the Pi hostname to `printserver` via `hostnamectl`
- Updates `/etc/hosts` so the hostname resolves locally
- Accessible on the network as `printserver.local` (via Avahi mDNS)

### Phase 1: System Setup
- Updates package manager (`apt update`)
- Upgrades system packages
- Installs build tools and dependencies
- Installs Avahi (mDNS) for network discovery

### Phase 2: CUPS Installation
- Installs CUPS (Common Unix Print System)
- Enables and starts CUPS service
- Verifies CUPS is listening on port 631

### Phase 3: HP Driver Installation
- Installs HPLIP (HP Linux Imaging and Printing)
- Installs HP printer drivers for CUPS
- Discovers HP printers on the network

### Phase 4: CUPS Configuration
- Configures CUPS to listen on all network interfaces (`Port 631`)
- Patches `<Location />`, `<Location /admin>`, `<Location /admin/conf>`, and `<Location /printers>` to allow access from the local subnet
- Enables printer sharing (`cupsctl --share-printers --remote-any`)
- Enables the CUPS web interface (`cupsctl WebInterface=yes`)
- Configures `PreserveJobFiles No` (prevents spool accumulation on the SD card)
- Installs staged TLS certs (`printserver.crt` / `printserver.key`) into `/etc/cups/ssl/` if present
- Auto-configures both `HPLaserJetM15a` (`hpcups`) and `HPLaserJetM15a_Raw` (`raw`) queues with `printer-error-policy=retry-job` when the USB printer is connected
- Adds `pi` user to the `lpadmin` group
- Validates the configuration with `cupsd -t` before restarting CUPS
- Restarts CUPS with the new configuration

### Phase 5: Testing & Validation
- Verifies CUPS is running
- Lists available devices and drivers
- Checks CUPS web interface accessibility
- Lists any configured printers

### Phase 6: Summary
- Displays setup completion status
- Shows CUPS web admin URL
- Provides next steps for printer configuration

## Adding the HP LaserJet Pro M15a

> **Note:** The HP LaserJet Pro M15a is **USB-only** (the M15w is the Wi-Fi model). Always use the `usb://` device URI rather than `hp://` for reliable CUPS printing on the Pi Zero W.

### Option A: Interactive Setup (`hp-setup`)

```bash
# 1. Connect printer via USB
# 2. Run HP setup utility
sudo hp-setup -i

# 3. Follow the prompts to add the printer
# 4. Verify it was added
lpstat -p -d
```

### Option B: Manual CLI Setup (`lpadmin`)

```bash
# 1. Connect printer via USB and find its usb:// URI
lpinfo -v | grep usb://

# 2. Add the printer using the usb:// URI (not hp://) and hpcups PPD
sudo lpadmin -p HPLaserJetM15a -m drv:///hpcups.drv/hp-laserjet_m14-m17.ppd -E -v "usb://HP/LaserJet%20M14-M17?serial=..."

# 3. Verify
lpstat -p -d
```

## Testing Print Functionality

```bash
# Test print to default printer
echo "Test print from Pi Zero W" | lp

# Test print to specific printer
echo "Test print" | lp -d HPLaserJetM15a

# Check print queue
lpq

# Check job status
lpstat -o
```

## Accessing CUPS Web Admin

Open a browser on your network and navigate to:
```
http://<pi-ip>:631
```

For remote administrative tasks (adding printers, changing settings), CUPS requires HTTPS:
```
https://<pi-ip>:631/admin
```

Example:
```
http://192.168.68.109:631
https://192.168.68.109:631/admin
```

Features:
- View installed printers
- Manage print jobs
- Configure printer settings
- Check CUPS logs

## Printing from Windows

Windows uses IPP (Internet Printing Protocol) to talk to CUPS directly — no Samba required.

> **Why use `HPLaserJetM15a_Raw` on Windows?** The Windows `HP LaserJet M14-M17 PCLmS` driver already renders PDFs locally into large PCLmS streams (often 50–80 MB for multi-page PDFs). Sending that to the standard `HPLaserJetM15a` queue forces the single-core Pi Zero W to re-rasterize the entire job a second time, causing multi-minute delays. Using `HPLaserJetM15a_Raw` bypasses Pi-side filtering and streams bytes straight to USB.

### Option A: Automated PowerShell Script *(recommended)*

Run from the `repository root` directory on Windows:

```powershell
.\scripts\add-windows-printer.ps1 -PiHost 192.168.68.109 -SetDefault
```

### Option B: Add Manually

1. Settings → Bluetooth & devices → Printers & scanners → **Add device**
2. Click **"Add manually"** (*"The printer that I want isn't listed"*)
3. Select **"Select a shared printer by name"**
4. Enter the Raw queue URL:
   ```
   http://192.168.68.109:631/printers/HPLaserJetM15a_Raw
   ```
5. When prompted for a driver, select **HP LaserJet M14-M17 PCLmS**

> **Note:** If Windows can't find the driver automatically, download the HP LaserJet M14-M17 driver from [hp.com](https://support.hp.com/us-en/drivers) or connect the printer once via USB to auto-install it.

### Trusted HTTPS Certificate for CUPS Web Admin

To eliminate browser "Not secure" warnings on `https://<pi-ip>:631/admin`, run:

```powershell
.\scripts\setup-tls.ps1 -PiHost 192.168.68.109
```

This installs `mkcert` (via `winget`), trusts a local Root CA in Windows, generates a certificate valid for the Pi IP, `printserver.local`, and `printserver`, and deploys it to `/etc/cups/ssl/` on the Pi. If Chrome was already open, navigate to `chrome://restart` so it reloads the Windows trust store.

### Verify

```powershell
# Check printer is installed and in Normal state
Get-Printer -Name "HPLaserJetM15a*" | Select-Object Name, PortName, PrinterStatus
```

---

## Printing from iPhone / iPad (AirPrint)

No setup required. CUPS advertises the printer via Bonjour/mDNS automatically (Avahi is installed by the script).

1. In any app, tap **Share → Print**
2. The printer **HPLaserJetM15a** appears automatically
3. Select it and print

---

## Printing from Android

The Android Default Print Service supports IPP natively.

1. Settings → Connected devices → **Print → Default Print Service**
2. The printer should be discovered automatically on the local network
3. If not found, add manually with URL:
   ```
   ipp://192.168.68.109:631/printers/HPLaserJetM15a
   ```

Alternatively, install **HP Print Service Plugin** from Google Play for full HP feature support.

---

## Troubleshooting

### CUPS Service Won't Start
```bash
# Check service status
sudo systemctl status cups

# View error logs
sudo journalctl -u cups -n 50

# Restart service
sudo systemctl restart cups
```

### Printer Not Detected
```bash
# List available devices
lpinfo --list-available-devices

# Run HP device discovery
sudo hp-discover -i

# Check USB connections
lsusb | grep -i hp
```

### Cannot Print from Network

```bash
# Verify CUPS is listening on all interfaces (should show 0.0.0.0:631)
sudo ss -tlnp | grep 631

# Verify Port 631 is set (not Listen localhost:631)
grep -E "^Port|^Listen" /etc/cups/cupsd.conf

# Verify /printers location allows your subnet
sudo grep -A8 "Location /printers" /etc/cups/cupsd.conf

# Verify printer is shared
cupsctl | grep share_printers

# Verify Pi is accessible from client
ping printserver.local
```

### Permission Denied When Printing
```bash
# Ensure user is in lpadmin group
groups pi

# Re-add to group if needed
sudo usermod -aG lpadmin pi

# Log out and back in for group membership to take effect
```

## Reverting Changes

If you need to revert to original CUPS configuration:

```bash
# Restore backup
sudo cp /etc/cups/cupsd.conf.bak /etc/cups/cupsd.conf

# Restart CUPS
sudo systemctl restart cups
```

## Logs

Setup script logs are saved to `/var/log/print-server-setup.log`. View recent log:

```bash
tail -f /var/log/print-server-setup.log
```

## Network Printing Security

The default configuration allows printing from local network (192.168.0.0/16). To modify:

Edit `/etc/cups/cupsd.conf` and change the subnet in these sections:
```
<Location />
  Allow 192.168.0.0/16
```

**Warning:** Do not expose CUPS to the internet without additional security measures.

## References

- [CUPS Documentation](https://www.cups.org/)
- [HPLIP Project](https://hplipopensource.com/)
- [HP LaserJet Pro M15a Specifications](https://www.hp.com/en-us/printers/business/hp-laserjet-pro-m15a-printer.html)
- [Raspberry Pi Official Guides](https://www.raspberrypi.com/documentation/)

## Support

For issues or questions:
1. Check the troubleshooting section above
2. Review `/var/log/print-server-setup.log` for detailed error messages
3. Run individual phases if setup.sh encounters issues
