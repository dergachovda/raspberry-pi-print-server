# CUPS Network Configuration

Technical reference for CUPS configuration on Raspberry Pi Zero W for network printing.

## CUPS Architecture

CUPS uses a daemon (cupsd) that listens for print requests and manages printer queues. On Pi Zero W, CUPS is configured for:
- **Local access:** Administrative and printing
- **Network access:** Printing from other devices on the local network

## cupsd.conf Key Sections

### Listen Directive
Controls which sockets CUPS listens on.

```apache
# Local socket (always enabled)
Listen /run/cups/cups.sock

# Network listening (optional, for remote CUPS servers)
# Listen localhost:631
# Port 631
```

### Location Blocks
Control access to different CUPS resources.

```apache
# Root location (main CUPS interface)
<Location />
  Order allow,deny
  Allow localhost
  Allow 127.0.0.1
  Allow 192.168.0.0/16
</Location>

# Admin location (printer management)
<Location /admin>
  Order allow,deny
  Allow localhost
  Allow 127.0.0.1
  Allow 192.168.0.0/16
</Location>

# Configuration interface
<Location /admin/conf>
  Order allow,deny
  Allow localhost
  Allow 127.0.0.1
  Allow 192.168.0.0/16
</Location>
```

### Printer Class Permissions
```apache
<Policy default>
  # Allow local printing
  <Limit Create-Job Print-Job Print-URI Validate-Job>
    Require user @OWNER @SYSTEM
    Order allow,deny
    Allow localhost
    Allow 192.168.0.0/16
  </Limit>
</Policy>
```

## Printer Configuration Files

### Printer Queues
Stored in `/etc/cups/printers.conf`

Example entry for HP LaserJet Pro M15a (USB-only printer; M15w is the Wi-Fi model):
```
<Printer HPLaserJetM15a>
UUID urn:uuid:12345678-1234-1234-1234-123456789012
Info HP LaserJet Pro M15a
Location Main Office
MakeModel HP LaserJet M14-M17, hpcups 3.22.10
DeviceURI usb://HP/LaserJet%20M14-M17?serial=XXXXXXXXXX
State Idle
StateTime 1685892000
Accepting Yes
Shared Yes
JobPrivateAccess Default
JobPrivateValues Default
KeepLoggedEvents 30
MaxLogSize 0
OpPolicy default
ErrorPolicy retry-job
PrinterOpPolicy default
</Printer>
```

### Classes
Stored in `/etc/cups/classes.conf`

Allow grouping multiple printers for load balancing.

## Printer Drivers

### Driver Search Paths
```
/usr/share/cups/model/
/usr/share/ppd/
/etc/cups/ppd/
```

### PPD Files (PostScript Printer Description)
Define printer capabilities, options, and features.

For HP M15a, use the HPLIP `hpcups` PPD:
- `drv:///hpcups.drv/hp-laserjet_m14-m17.ppd` — HP LaserJet M14-M17 (recommended for M15a)
- `drv:///sample.drv/generic.ppd` — Generic PostScript (fallback)

## Adding Printers via Command Line

### Syntax
```bash
sudo lpadmin -p <printer-name> -m <driver-model> -E -v <device-uri>
```

### Parameters
- `-p` : Printer name (no spaces)
- `-m` : Driver model (from lpinfo)
- `-E` : Enable printer
- `-v` : Device URI (USB, network, socket, etc.)

### Device URI Examples

> **Note:** The HP LaserJet Pro M15a is **USB-only** (the M15w is the Wi-Fi model). Use the `usb://HP/...` URI rather than `hp://` for reliable CUPS operation.

**USB Connection (HP LaserJet Pro M15a):**
```
usb://HP/LaserJet%20M14-M17?serial=XXXXXXXXXX
```

**Network Socket (TCP/IP, Port 9100 — for network-capable printers):**
```
socket://192.168.68.50:9100
```

**Network URI (Bonjour/mDNS — for network-capable printers):**
```
ipp://HP-Printer._ipp._tcp.local/
```

## Useful Commands

### List Printers
```bash
lpstat -p -d  # Printers and default
lpinfo --list-available-devices  # Available devices
```

### List Drivers
```bash
lpinfo -m  # All available drivers
lpinfo --list-available-devices  # Device discovery
```

### Remove Printer
```bash
sudo lpadmin -x PrinterName
```

### Set Default Printer
```bash
lpadmin -d PrinterName
```

### Check Queue
```bash
lpq  # Print queue status
lpstat -o  # Job status
```

### Print Test Page
```bash
lp -d PrinterName /usr/share/cups/data/testprint
```

## Avahi/mDNS Integration

Enable printer discovery via Bonjour/mDNS:

```bash
# Install Avahi (if not already installed)
sudo apt install avahi-daemon

# Enable sharing printers via Avahi
# Edit /etc/cups/cupsd.conf
# Set: DefaultAuthType Basic

# Restart services
sudo systemctl restart cups avahi-daemon
```

## Troubleshooting Configuration

### View Active Configuration
```bash
cups-config --support  # Show CUPS build options
cupsctl --debug-logging  # Enable debug logging
```

### Check Syntax
```bash
sudo cupsd -t -c /etc/cups/cupsd.conf
```

### View Error Logs
```bash
# Recent errors
sudo journalctl -u cups -n 50

# All CUPS logs
sudo cat /var/log/cups/error_log | tail -50

# Access logs
sudo cat /var/log/cups/access_log | tail -50
```

## Network Security

### Restrict Access to Subnet
Modify Location blocks to limit IP ranges:

```apache
<Location />
  Order allow,deny
  Allow localhost
  Allow 127.0.0.1
  Allow 192.168.68.0/24  # Only 192.168.68.x
</Location>
```

### SSL/TLS Support
For secure remote printing (not enabled by default):

```apache
Listen 0.0.0.0:631
Listen [::]:631
DefaultAuthType Basic
WebInterface Yes
```

### Firewall Rules (ufw)
```bash
sudo ufw allow 631/tcp  # Allow CUPS port
sudo ufw allow from 192.168.68.0/24 to any port 631  # Subnet-specific
```

## Performance Tuning for Pi Zero W

### Reduce Logging (saves I/O)
```apache
MaxLogSize 0  # No rotation
LogLevel warn  # Less verbose
```

### Connection Limits
```apache
MaxConnections 100
KeepAliveTimeout 60
```

### Headless Reliability & SD Card Longevity
```apache
# In /etc/cups/cupsd.conf:
PreserveJobFiles No           # Delete job spool files after printing to save SD card space/wear
```
```bash
# Per-printer error policy (CUPS 2.4+ sets ErrorPolicy per-printer via lpadmin, not DefaultErrorPolicy in cupsd.conf):
sudo lpadmin -p HPLaserJetM15a -o printer-error-policy=retry-job
sudo lpadmin -p HPLaserJetM15a_Raw -o printer-error-policy=retry-job
```

### Job Processing
```apache
MaxJobs 500
MaxActiveJobs 100
```

## References

- [CUPS Configuration Reference](https://www.cups.org/doc/cupsd-conf.html)
- [PPD File Format](https://www.cups.org/doc/ppd-spec.html)
- [HPLIP Configuration](https://hplipopensource.com/)
- [Avahi Service Discovery](https://www.avahi.org/)
