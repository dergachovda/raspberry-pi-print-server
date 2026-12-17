#!/bin/bash
# setup.sh - Automate CUPS and HP LaserJet Pro M15a setup on Raspberry Pi Zero W
# Usage: sudo bash setup.sh

set -e
export DEBIAN_FRONTEND=noninteractive

# ============================================================================
# Configuration
# ============================================================================

SCRIPT_VERSION="1.2.0"
APT_OPTS=(-o DPkg::Lock::Timeout=120)
RELEASE_FILE="/etc/print-server-release"
REPO_COMMIT="unknown"
LOG_FILE="/var/log/print-server-setup.log"
PRINTER_MODEL="HP LaserJet Pro M15a"
CUPS_PORT="631"
PRINTER_HOSTNAME="printserver"
PI_IP=""
NETWORK_SUBNET=""

# Color output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m' # No Color

# Phase tracking
SCRIPT_START=$(date +%s)
PHASE_RESULTS=()

# ============================================================================
# Utility Functions
# ============================================================================

log() {
  local msg="[$(date +'%Y-%m-%d %H:%M:%S')] $1"
  echo -e "${GREEN}${msg}${NC}" | tee -a "$LOG_FILE"
}

warn() {
  local msg="[$(date +'%Y-%m-%d %H:%M:%S')] WARNING: $1"
  echo -e "${YELLOW}${msg}${NC}" | tee -a "$LOG_FILE"
}

error() {
  local msg="[$(date +'%Y-%m-%d %H:%M:%S')] ERROR: $1"
  echo -e "${RED}${msg}${NC}" | tee -a "$LOG_FILE"
  exit 1
}

format_duration() {
  local secs=$1
  if [[ $secs -ge 60 ]]; then
    printf "%dm %02ds" $((secs / 60)) $((secs % 60))
  else
    printf "%ds" $secs
  fi
}

print_summary() {
  local total_elapsed=$(( $(date +%s) - SCRIPT_START ))
  log ""
  log "======================================"
  log "  SETUP SUMMARY — v$SCRIPT_VERSION ($REPO_COMMIT)"
  log "======================================"
  for r in "${PHASE_RESULTS[@]}"; do log "$r"; done
  if [[ ${#PHASE_RESULTS[@]} -gt 0 ]]; then
    log "--------------------------------------"
  fi
  log "  Total elapsed: $(format_duration $total_elapsed)"
  log "======================================"
}

check_root() {
  if [[ $EUID -ne 0 ]]; then
    echo -e "${RED}[$(date +'%Y-%m-%d %H:%M:%S')] ERROR: This script must run as root. Use: sudo bash setup.sh${NC}" >&2
    exit 1
  fi
}

resolve_repo_metadata() {
  local script_dir
  script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

  if [[ -f "$script_dir/.print-server-build" ]]; then
    # shellcheck source=/dev/null
    source "$script_dir/.print-server-build" || true
  fi

  if [[ "$REPO_COMMIT" == "unknown" ]] && command -v git &>/dev/null; then
    REPO_COMMIT=$(git -C "$script_dir" rev-parse --short HEAD 2>/dev/null || echo "unknown")
  fi
}

write_release_manifest() {
  local installed_at
  installed_at=$(date -u +"%Y-%m-%dT%H:%M:%SZ")
  cat > "$RELEASE_FILE" << EOF
PROJECT=print-server
VERSION=$SCRIPT_VERSION
REPO_COMMIT=$REPO_COMMIT
INSTALLED_AT=$installed_at
HOSTNAME=$PRINTER_HOSTNAME
EOF
  chmod 644 "$RELEASE_FILE"
  log "Recorded installation metadata to $RELEASE_FILE ✓"
}

detect_network() {
  local cidr=""
  PI_IP=$(ip -4 route get 1.1.1.1 2>/dev/null | awk '{for (i=1; i<=NF; i++) if ($i=="src") {print $(i+1); exit}}' || true)

  if [[ -n "$PI_IP" ]]; then
    cidr=$(ip -4 -o addr show scope global 2>/dev/null | awk -v ip="$PI_IP" 'index($4, ip "/") == 1 {print $4; exit}' || true)
  fi

  if [[ -z "$cidr" ]]; then
    cidr=$(ip -4 -o addr show scope global 2>/dev/null | awk '{print $4; exit}' || true)
    if [[ -n "$cidr" && -z "$PI_IP" ]]; then
      PI_IP="${cidr%%/*}"
    fi
  fi

  if [[ -z "$PI_IP" ]]; then
    PI_IP=$(hostname -I 2>/dev/null | awk '{print $1}' || true)
  fi

  if [[ -n "$cidr" ]] && command -v python3 &>/dev/null; then
    NETWORK_SUBNET=$(python3 -c "import ipaddress, sys; print(ipaddress.IPv4Interface(sys.argv[1]).network)" "$cidr" 2>/dev/null || true)
  fi

  if [[ -z "$NETWORK_SUBNET" && -n "$PI_IP" ]]; then
    NETWORK_SUBNET="$(echo "$PI_IP" | cut -d. -f1-3).0/24"
  fi

  log "Detected Pi IP: ${PI_IP:-unknown}, Network subnet: ${NETWORK_SUBNET:-unknown}"
}

disable_wifi_power_save() {
  local iw_bin
  iw_bin=$(command -v iw 2>/dev/null || true)
  if [[ -z "$iw_bin" ]]; then
    warn "iw not found; skipping Wi-Fi power management configuration"
    return 0
  fi

  if ip link show wlan0 &>/dev/null; then
    log "Disabling Wi-Fi power management on wlan0..."
    "$iw_bin" dev wlan0 set power_save off || warn "Failed to disable power_save on wlan0"
  else
    log "Interface wlan0 not present; skipping immediate power_save command"
  fi

  local udev_rule="/etc/udev/rules.d/70-wifi-pm.rules"
  local rule_content="ACTION==\"add\", SUBSYSTEM==\"net\", KERNEL==\"wlan0\", RUN+=\"$iw_bin dev \$name set power_save off\""
  if [[ ! -f "$udev_rule" ]] || ! grep -Fqx "$rule_content" "$udev_rule"; then
    log "Writing persistent udev rule for wlan0 power_save off..."
    echo "$rule_content" > "$udev_rule"
  else
    log "Persistent Wi-Fi power management udev rule already present"
  fi
}

configure_sshd_qos() {
  # Prevent OpenSSH non-interactive (scp / ssh cmd) stalls on Pi Zero W brcmfmac Wi-Fi
  # caused by default IPQoS 'af21 cs1' DSCP markings being dropped by routers/Wi-Fi.
  local conf_dir="/etc/ssh/sshd_config.d"
  local conf_file="$conf_dir/99-pi-zero-wifi.conf"
  if [[ -d "$conf_dir" ]]; then
    if [[ ! -f "$conf_file" ]] || ! grep -Fq "IPQoS cs0 cs0" "$conf_file"; then
      log "Configuring sshd IPQoS cs0 cs0 to prevent scp/non-interactive SSH stalls on Wi-Fi..."
      printf '# Avoid brcmfmac/router DSCP cs1 packet drops on non-interactive SSH/SCP\nIPQoS cs0 cs0\n' > "$conf_file"
      chmod 644 "$conf_file"
      if sshd -t 2>/dev/null; then
        systemctl reload ssh 2>/dev/null || systemctl reload sshd 2>/dev/null || true
      else
        warn "sshd -t failed after writing $conf_file; removing it"
        rm -f "$conf_file"
      fi
    else
      log "sshd IPQoS cs0 cs0 already configured"
    fi
  fi
}

run_cmd() {
  local cmd_str
  cmd_str=$(printf '%q ' "$@")
  log "Running: ${cmd_str% }"
  "$@" 2>&1 | tee -a "$LOG_FILE"
  local cmd_rc=${PIPESTATUS[0]} tee_rc=${PIPESTATUS[1]}
  if [[ $cmd_rc -ne 0 ]]; then
    error "Command failed (exit $cmd_rc): ${cmd_str% }"
  fi
  if [[ $tee_rc -ne 0 ]]; then
    warn "Log write failed (exit $tee_rc) — output may be incomplete in $LOG_FILE"
  fi
}

# ============================================================================
# Phase 0: Hostname Configuration
# ============================================================================

phase0_hostname() {
  local start
  start=$(date +%s)
  log "=== Phase 0: Hostname Configuration ==="

  local current_hostname
  current_hostname=$(hostname)

  if [[ "$current_hostname" == "$PRINTER_HOSTNAME" ]]; then
    log "Hostname already set to '$PRINTER_HOSTNAME', skipping"
  else
    log "Setting hostname from '$current_hostname' to '$PRINTER_HOSTNAME'..."
    hostnamectl set-hostname "$PRINTER_HOSTNAME"

    # Update /etc/hosts: replace or add the 127.0.1.1 entry
    if grep -q "^127\.0\.1\.1" /etc/hosts; then
      sed -i "s/^127\.0\.1\.1.*/127.0.1.1\t$PRINTER_HOSTNAME/" /etc/hosts
    else
      echo -e "127.0.1.1\t$PRINTER_HOSTNAME" >> /etc/hosts
    fi

    log "Hostname set to '$PRINTER_HOSTNAME' ✓"
    log "Note: A reboot is needed for all services to see the new hostname"
  fi

  local elapsed=$(( $(date +%s) - start ))
  PHASE_RESULTS+=("  Phase 0 | Hostname Config      | $(format_duration $elapsed) | ✓")
}

# ============================================================================
# Phase 1: System Setup
# ============================================================================

phase1_system_setup() {
  local start
  start=$(date +%s)
  log "=== Phase 1: System Setup ==="
  
  log "Updating package manager..."
  run_cmd apt-get "${APT_OPTS[@]}" update
  
  log "Upgrading packages..."
  run_cmd apt-get "${APT_OPTS[@]}" upgrade -y
  
  log "Installing system dependencies..."
  run_cmd apt-get "${APT_OPTS[@]}" install -y \
    avahi-daemon \
    avahi-utils \
    curl \
    wget

  disable_wifi_power_save
  configure_sshd_qos

  local elapsed=$(( $(date +%s) - start ))
  log "Phase 1 complete: System setup finished ($(format_duration $elapsed))"
  PHASE_RESULTS+=("  Phase 1 | System Setup         | $(format_duration $elapsed) | ✓")
}

# ============================================================================
# Phase 2: CUPS Installation
# ============================================================================

phase2_cups_install() {
  local start
  start=$(date +%s)
  log "=== Phase 2: CUPS Installation ==="
  
  log "Installing CUPS..."
  run_cmd apt-get "${APT_OPTS[@]}" install -y cups

  log "Enabling CUPS service..."
  run_cmd systemctl enable cups
  
  log "Starting CUPS service..."
  run_cmd systemctl start cups
  
  # Wait for CUPS to start
  sleep 2
  
  log "Verifying CUPS is running..."
  if systemctl is-active --quiet cups; then
    log "CUPS service is running ✓"
  else
    error "CUPS service failed to start"
  fi
  
  log "Checking CUPS on port $CUPS_PORT..."
  if ss -tuln 2>/dev/null | grep -q ":$CUPS_PORT "; then
    log "CUPS is listening on port $CUPS_PORT ✓"
  else
    warn "CUPS may not be listening on port $CUPS_PORT"
  fi
  
  local elapsed=$(( $(date +%s) - start ))
  log "Phase 2 complete: CUPS installed and running ($(format_duration $elapsed))"
  PHASE_RESULTS+=("  Phase 2 | CUPS Installation    | $(format_duration $elapsed) | ✓")
}

# ============================================================================
# Phase 3: HP Driver Installation
# ============================================================================

phase3_hp_drivers() {
  local start
  start=$(date +%s)
  log "=== Phase 3: HP Driver Installation ==="
  
  log "Installing HPLIP (HP Linux Imaging and Printing)..."
  run_cmd apt-get "${APT_OPTS[@]}" install -y hplip
  
  log "Installing HP printer drivers..."
  run_cmd apt-get "${APT_OPTS[@]}" install -y printer-driver-hpcups printer-driver-postscript-hp
  
  log "Reloading CUPS to recognize new drivers..."
  run_cmd systemctl restart cups
  
  sleep 2
  
  log "Scanning for HP printers on network..."
  log "Looking for $PRINTER_MODEL..."
  
  # Try to discover printers
  if command -v hp-discover &> /dev/null; then
    log "Running HP discovery tool..."
    hp-discover -i 2>&1 | tee -a "$LOG_FILE" || warn "HP discovery found no printers on network"
  else
    warn "HP discovery tool not available"
  fi
  
  local elapsed=$(( $(date +%s) - start ))
  log "Phase 3 complete: HP drivers installed ($(format_duration $elapsed))"
  log "NOTE: Printer detection will be completed in Phase 4 configuration"
  PHASE_RESULTS+=("  Phase 3 | HP Driver Install    | $(format_duration $elapsed) | ✓")
}

install_tls_cert() {
  local admin_user="${1:-pi}"
  local script_dir cert_src="" key_src=""
  script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

  for candidate_dir in "$script_dir" "/home/$admin_user"; do
    if [[ -f "$candidate_dir/${PRINTER_HOSTNAME}.crt" && -f "$candidate_dir/${PRINTER_HOSTNAME}.key" ]]; then
      cert_src="$candidate_dir/${PRINTER_HOSTNAME}.crt"
      key_src="$candidate_dir/${PRINTER_HOSTNAME}.key"
      break
    fi
  done

  if [[ -z "$cert_src" || -z "$key_src" ]]; then
    log "No staged TLS cert found (${PRINTER_HOSTNAME}.crt/.key); CUPS will use its self-signed cert (run scripts/setup-tls.ps1 on Windows to install a trusted cert)"
    return 0
  fi

  log "Installing staged TLS certificate from $(dirname "$cert_src") into /etc/cups/ssl/..."
  mkdir -p /etc/cups/ssl
  local ts
  ts=$(date +%Y%m%d%H%M%S)
  for f in /etc/cups/ssl/*.crt /etc/cups/ssl/*.key; do
    if [[ -e "$f" && ! -L "$f" ]]; then
      cp -a "$f" "${f}.bak.${ts}"
    fi
  done

  install -o root -g lp -m 644 "$cert_src" "/etc/cups/ssl/${PRINTER_HOSTNAME}.crt"
  install -o root -g lp -m 640 "$key_src"  "/etc/cups/ssl/${PRINTER_HOSTNAME}.key"

  if [[ -n "$PI_IP" ]]; then
    ln -sf "/etc/cups/ssl/${PRINTER_HOSTNAME}.crt" "/etc/cups/ssl/${PI_IP}.crt"
    ln -sf "/etc/cups/ssl/${PRINTER_HOSTNAME}.key" "/etc/cups/ssl/${PI_IP}.key"
  fi
  ln -sf "/etc/cups/ssl/${PRINTER_HOSTNAME}.crt" "/etc/cups/ssl/${PRINTER_HOSTNAME}.local.crt"
  ln -sf "/etc/cups/ssl/${PRINTER_HOSTNAME}.key" "/etc/cups/ssl/${PRINTER_HOSTNAME}.local.key"

  rm -f "$key_src"
  log "Installed trusted TLS certificate for ${PRINTER_HOSTNAME}, ${PRINTER_HOSTNAME}.local, and ${PI_IP:-<ip>} ✓"
}

configure_printers() {
  log "Checking for USB HP printer to configure CUPS queues..."
  local usb_uri=""
  usb_uri=$(lpstat -v HPLaserJetM15a 2>/dev/null | awk '{print $NF}' || true)
  if [[ -z "$usb_uri" || "$usb_uri" != usb://* ]]; then
    usb_uri=$(lpinfo --include-schemes usb -v 2>/dev/null | awk '/usb:\/\// {print $2; exit}' || true)
  fi

  if [[ -z "$usb_uri" ]]; then
    warn "No USB printer currently detected. Plug in the printer and re-run setup.sh, or add manually with lpadmin."
    return 0
  fi

  log "Detected USB printer URI: $usb_uri"

  log "Configuring standard queue 'HPLaserJetM15a' (hpcups, for AirPrint/mobile/Linux)..."
  run_cmd lpadmin -p HPLaserJetM15a \
    -v "$usb_uri" \
    -m drv:///hpcups.drv/hp-laserjet_m14-m17.ppd \
    -E \
    -o printer-is-shared=true \
    -o printer-error-policy=retry-job \
    -D "HP LaserJet Pro M15a"

  log "Configuring raw queue 'HPLaserJetM15a_Raw' (fast Windows PDF printing, bypasses Pi CPU rasterization)..."
  run_cmd lpadmin -p HPLaserJetM15a_Raw \
    -v "$usb_uri" \
    -m raw \
    -E \
    -o printer-is-shared=true \
    -o printer-error-policy=retry-job \
    -D "HP LaserJet Pro M15a (Raw - Fast Windows)"

  if ! lpstat -d 2>/dev/null | grep -q "system default destination:"; then
    run_cmd lpadmin -d HPLaserJetM15a
  fi

  log "Configured printer queues ✓"
}

# ============================================================================
# Phase 4: CUPS Configuration
# ============================================================================

phase4_cups_config() {
  local start
  start=$(date +%s)
  log "=== Phase 4: CUPS Configuration ==="
  
  if [[ -z "$PI_IP" || -z "$NETWORK_SUBNET" ]]; then
    detect_network
  fi
  if [[ -z "$PI_IP" || -z "$NETWORK_SUBNET" ]]; then
    error "Could not detect PI_IP ('$PI_IP') or NETWORK_SUBNET ('$NETWORK_SUBNET') before patching cupsd.conf"
  fi

  # Backup original cupsd.conf (only on very first run)
  if [[ ! -f /etc/cups/cupsd.conf.bak ]]; then
    log "Backing up /etc/cups/cupsd.conf..."
    cp /etc/cups/cupsd.conf /etc/cups/cupsd.conf.bak
  fi

  log "Configuring CUPS for network access..."

  # Restore clean baseline and apply cupsctl flags BEFORE custom cupsd.conf edits
  # so cupsctl does not overwrite Port 631 / <Location> / policy directives.
  cp /etc/cups/cupsd.conf.bak /etc/cups/cupsd.conf
  run_cmd systemctl restart cups
  sleep 2

  log "Enabling printer sharing and web interface via cupsctl..."
  run_cmd cupsctl --share-printers --remote-any WebInterface=yes

  # Allow local network printing (uncomment and modify Listen directive)
  if ! grep -q "^Listen /run/cups/cups.sock" /etc/cups/cupsd.conf; then
    run_cmd sed -i '/^#Listen localhost:631/a Listen /run/cups/cups.sock' /etc/cups/cupsd.conf
  fi

  # Replace 'Listen localhost:631' with 'Port 631' so CUPS binds to all interfaces,
  # not just loopback — required for Windows and other network clients to connect.
  if grep -q "^Listen localhost:631" /etc/cups/cupsd.conf; then
    run_cmd sed -i 's/^Listen localhost:631/Port 631/' /etc/cups/cupsd.conf
  elif ! grep -q "^Port 631" /etc/cups/cupsd.conf; then
    run_cmd sed -i '/^#Listen localhost:631/a Port 631' /etc/cups/cupsd.conf
  fi

  # Patch existing <Location> blocks in-place and set headless reliability directives.
  # Uses Python3 to avoid fragile multi-line sed. Idempotent: skips if already present.
  log "Setting up network printing permissions and job policies..."
  NETWORK_SUBNET="$NETWORK_SUBNET" python3 - << 'PYEOF'
import os
import re

conf_path = '/etc/cups/cupsd.conf'
subnet    = os.environ['NETWORK_SUBNET']
targets   = ['/', '/admin', '/admin/conf', '/printers']
allow_lines = '  Allow localhost\n  Allow 127.0.0.1\n  Allow {}\n'.format(subnet)

with open(conf_path) as f:
    content = f.read()

def patch_location(content, path):
    escaped = re.escape(path)
    pattern = r'(<Location {}>[ \t]*\n)(.*?)(</Location>)'.format(escaped)
    def replacer(m):
        header, body, closing = m.group(1), m.group(2), m.group(3)
        if 'Allow {}'.format(subnet) in body:
            return m.group(0)  # already patched
        return header + body + allow_lines + closing
    return re.sub(pattern, replacer, content, flags=re.DOTALL)

for path in targets:
    content = patch_location(content, path)

def ensure_directive(content, key, value):
    pattern = r'^[ \t]*{}\b.*$'.format(re.escape(key))
    if re.search(pattern, content, flags=re.MULTILINE):
        return re.sub(pattern, '{} {}'.format(key, value), content, flags=re.MULTILINE)
    m = re.search(r'^<Location\b', content, flags=re.MULTILINE)
    line = '{} {}\n'.format(key, value)
    if m:
        return content[:m.start()] + line + content[m.start():]
    return content.rstrip('\n') + '\n' + line

# Remove unsupported DefaultErrorPolicy directive if present (CUPS 2.4+ sets ErrorPolicy per-printer)
content = re.sub(r'^[ \t]*DefaultErrorPolicy\b.*\n?', '', content, flags=re.MULTILINE)
content = ensure_directive(content, 'PreserveJobFiles', 'No')

with open(conf_path, 'w') as f:
    f.write(content)

print('cupsd.conf patched for network access')
PYEOF

  local admin_user="${SUDO_USER:-pi}"
  log "Adding user '$admin_user' to lpadmin group..."
  if id "$admin_user" &>/dev/null; then
    usermod -aG lpadmin "$admin_user"
  else
    warn "User '$admin_user' does not exist; skipping lpadmin group assignment"
  fi

  install_tls_cert "$admin_user"

  log "Validating CUPS configuration..."
  run_cmd cupsd -t

  log "Restarting CUPS with new configuration..."
  run_cmd systemctl restart cups

  sleep 2

  configure_printers

  local elapsed=$(( $(date +%s) - start ))
  log "Phase 4 complete: CUPS configured ($(format_duration $elapsed))"
  PHASE_RESULTS+=("  Phase 4 | CUPS Configuration   | $(format_duration $elapsed) | ✓")
}

# ============================================================================
# Phase 5: Web Dashboard Installation
# ============================================================================

DASHBOARD_INSTALL_DIR="/opt/print-server-dashboard"
DASHBOARD_CONFIG_DIR="/etc/print-server-dashboard"
DASHBOARD_SERVICE="print-server-dashboard"
DASHBOARD_GENERATED_PIN=""

phase5_dashboard_install() {
  local start
  start=$(date +%s)
  log "=== Phase 5: Web Dashboard Installation ==="

  local script_dir dashboard_src=""
  script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

  for candidate in "$script_dir/dashboard" "$script_dir/../dashboard"; do
    if [[ -f "$candidate/server.py" ]]; then
      dashboard_src="$candidate"
      break
    fi
  done

  if [[ -z "$dashboard_src" ]]; then
    warn "Dashboard source directory not found alongside setup.sh; skipping web dashboard install (use scripts/upload.sh to deploy dashboard/)"
    local elapsed=$(( $(date +%s) - start ))
    PHASE_RESULTS+=("  Phase 5 | Web Dashboard        | $(format_duration $elapsed) | skipped")
    return 0
  fi

  log "Installing dashboard files from $dashboard_src to $DASHBOARD_INSTALL_DIR..."
  mkdir -p "$DASHBOARD_INSTALL_DIR/static" "$DASHBOARD_CONFIG_DIR"
  chmod 750 "$DASHBOARD_CONFIG_DIR"

  install -m 755 "$dashboard_src/server.py" "$DASHBOARD_INSTALL_DIR/server.py"
  install -m 644 "$dashboard_src/auth.py" "$DASHBOARD_INSTALL_DIR/auth.py"
  install -m 644 "$dashboard_src/cups_manager.py" "$DASHBOARD_INSTALL_DIR/cups_manager.py"
  install -m 644 "$dashboard_src/system_metrics.py" "$DASHBOARD_INSTALL_DIR/system_metrics.py"
  install -m 644 "$dashboard_src/static/index.html" "$DASHBOARD_INSTALL_DIR/static/index.html"
  install -m 644 "$dashboard_src/static/styles.css" "$DASHBOARD_INSTALL_DIR/static/styles.css"
  install -m 644 "$dashboard_src/static/app.js" "$DASHBOARD_INSTALL_DIR/static/app.js"
  printf '%s\n' "$SCRIPT_VERSION" > "$DASHBOARD_INSTALL_DIR/VERSION"
  chmod 644 "$DASHBOARD_INSTALL_DIR/VERSION"

  # Initialize admin PIN/password if not already configured
  if [[ ! -f "$DASHBOARD_CONFIG_DIR/auth.json" ]]; then
    if [[ -n "${DASHBOARD_ADMIN_PASSWORD:-}" ]]; then
      log "Setting dashboard admin password from DASHBOARD_ADMIN_PASSWORD environment variable..."
      python3 "$DASHBOARD_INSTALL_DIR/server.py" --auth-file "$DASHBOARD_CONFIG_DIR/auth.json" --set-password "$DASHBOARD_ADMIN_PASSWORD"
    else
      DASHBOARD_GENERATED_PIN=$(python3 -c "import secrets; print(f'{secrets.randbelow(1000000):06d}')")
      python3 "$DASHBOARD_INSTALL_DIR/server.py" --auth-file "$DASHBOARD_CONFIG_DIR/auth.json" --set-password "$DASHBOARD_GENERATED_PIN"
      log "Generated initial 6-digit dashboard admin PIN (shown in summary; change anytime with --set-password)"
    fi
  else
    log "Existing dashboard admin auth config found at $DASHBOARD_CONFIG_DIR/auth.json, keeping it"
  fi

  log "Installing systemd service ($DASHBOARD_SERVICE)..."
  install -m 644 "$dashboard_src/print-server-dashboard.service" "/etc/systemd/system/${DASHBOARD_SERVICE}.service"
  run_cmd systemctl daemon-reload
  run_cmd systemctl enable "$DASHBOARD_SERVICE"
  run_cmd systemctl restart "$DASHBOARD_SERVICE"

  sleep 2
  if systemctl is-active --quiet "$DASHBOARD_SERVICE"; then
    log "Web dashboard service is running on https://${PI_IP:-localhost}/ ✓"
  else
    warn "Web dashboard service failed to start — check: sudo journalctl -u $DASHBOARD_SERVICE -n 30"
  fi

  local elapsed=$(( $(date +%s) - start ))
  log "Phase 5 complete: Web dashboard installed ($(format_duration $elapsed))"
  PHASE_RESULTS+=("  Phase 5 | Web Dashboard        | $(format_duration $elapsed) | ✓")
}

# ============================================================================
# Phase 6: Testing & Validation
# ============================================================================

phase6_testing() {
  local start
  start=$(date +%s)
  log "=== Phase 6: Testing & Validation ==="
  
  log "Checking CUPS daemon status..."
  run_cmd systemctl status cups
  
  log "Listing available devices..."
  local devices_out
  if devices_out=$(lpinfo -v 2>&1); then
    printf '%s\n' "$devices_out" | head -20 | tee -a "$LOG_FILE"
  else
    printf '%s\n' "$devices_out" | head -20 | tee -a "$LOG_FILE"
    warn "Could not list devices"
  fi

  log "Listing available HP models..."
  local models_out hp_models
  if models_out=$(lpinfo -m 2>&1); then
    hp_models=$(printf '%s\n' "$models_out" | grep -iE "hp|laserjet" | head -10 || true)
    if [[ -n "$hp_models" ]]; then
      printf '%s\n' "$hp_models" | tee -a "$LOG_FILE"
    else
      warn "No matching HP models found"
    fi
  else
    printf '%s\n' "$models_out" | head -10 | tee -a "$LOG_FILE"
    warn "Could not list models"
  fi
  
  log "Listing installed printers..."
  local printers_out
  if printers_out=$(lpstat -p -d 2>&1); then
    printf '%s\n' "$printers_out" | tee -a "$LOG_FILE"
  else
    printf '%s\n' "$printers_out" | tee -a "$LOG_FILE"
    log "No printers configured yet"
  fi
  
  log "Verifying CUPS is accessible..."
  if curl -s http://localhost:631/ > /dev/null 2>&1; then
    log "CUPS web interface is accessible at http://${PI_IP:-localhost}:631 ✓"
  else
    warn "Could not verify CUPS web interface"
  fi

  if systemctl is-active --quiet "$DASHBOARD_SERVICE" 2>/dev/null; then
    if curl -sk https://localhost/api/health > /dev/null 2>&1; then
      log "Web dashboard is accessible at https://${PI_IP:-localhost}/ ✓"
    else
      warn "Could not verify web dashboard health endpoint"
    fi
  fi
  
  local elapsed=$(( $(date +%s) - start ))
  log "Phase 6 complete: Testing finished ($(format_duration $elapsed))"
  PHASE_RESULTS+=("  Phase 6 | Testing & Validation | $(format_duration $elapsed) | ✓")
}

# ============================================================================
# Phase 7: Documentation & Summary
# ============================================================================

phase7_summary() {
  log "=== Phase 7: Setup Summary ==="

  local admin_user="${SUDO_USER:-pi}"
  local detected_usb_uri
  detected_usb_uri=$(lpinfo --include-schemes usb -v 2>/dev/null | awk '/usb:\/\// {print $2; exit}' || true)
  local usb_uri_example="${detected_usb_uri:-usb://HP/LaserJet%20M14-M17?serial=<serial>}"

  write_release_manifest

  log ""
  log "SETUP COMPLETE! (v$SCRIPT_VERSION, commit: $REPO_COMMIT)"
  log ""
  log "Web Dashboard (HTTPS on port 443, HTTP->HTTPS redirect on port 80):"
  log "  - URL: https://$PI_IP/ (or https://${PRINTER_HOSTNAME}.local/)"
  log "  - Change admin PIN: sudo python3 $DASHBOARD_INSTALL_DIR/server.py --set-password"
  if [[ -n "$DASHBOARD_GENERATED_PIN" ]]; then
    echo -e "${YELLOW}  - Initial Admin PIN (save this now): $DASHBOARD_GENERATED_PIN${NC}"
  fi
  log ""
  log "CUPS Information:"
  log "  - CUPS is running and configured for network printing"
  log "  - Web admin (remote): https://$PI_IP:631/admin (or http://$PI_IP:631)"
  log "  - Local IP: $PI_IP"
  log "  - Hostname: $PRINTER_HOSTNAME (reboot to fully propagate)"
  log "  - Network subnet allowed: $NETWORK_SUBNET"
  log "  - Admin user: $admin_user (member of lpadmin)"
  log ""
  log "Windows Printing (Fast Raw Queue — avoids Pi CPU PDF rasterization):"
  log "  - Run on Windows: .\\scripts\\add-windows-printer.ps1 -PiHost $PI_IP"
  log "  - Or add manually: http://$PI_IP:631/printers/HPLaserJetM15a_Raw (driver: HP LaserJet M14-M17 PCLmS)"
  log "  - AirPrint / iOS / Android / Linux use: http://$PI_IP:631/printers/HPLaserJetM15a"
  log ""
  log "Trusted HTTPS Certificate (optional, removes browser 'Not secure' warning):"
  log "  - Run on Windows: .\\scripts\\setup-tls.ps1 -PiHost $PI_IP"
  log ""
  log "For HP LaserJet Pro M15a (USB):"
  log "  - IMPORTANT: Use usb:// URI, NOT hp:// (HPLIP hp:// backend silently drops jobs)"
  log "  - Detect USB URI: lpinfo --include-schemes usb -v"
  log "  - Standard queue (AirPrint/mobile): sudo lpadmin -p HPLaserJetM15a -v '$usb_uri_example' -m drv:///hpcups.drv/hp-laserjet_m14-m17.ppd -E -o printer-is-shared=true -o printer-error-policy=retry-job"
  log "  - Raw queue (fast Windows PDFs):    sudo lpadmin -p HPLaserJetM15a_Raw -v '$usb_uri_example' -m raw -E -o printer-is-shared=true -o printer-error-policy=retry-job"
  log "  - Set default:                      sudo lpadmin -d HPLaserJetM15a"
  log "  - Test print:                       echo 'test' | lp -d HPLaserJetM15a"
  log ""
  log "Full log saved to: $LOG_FILE"
  log ""
}

# ============================================================================
# Main Execution
# ============================================================================

main() {
  if [[ "${1:-}" == "--version" || "${1:-}" == "-V" ]]; then
    resolve_repo_metadata
    echo "print-server setup.sh v$SCRIPT_VERSION (commit: $REPO_COMMIT)"
    exit 0
  fi

  echo "=========================================="
  echo "CUPS + HP Printer Setup for Pi Zero W (v$SCRIPT_VERSION)"
  echo "=========================================="
  echo ""
  
  check_root
  resolve_repo_metadata

  # Create log file immediately so it can be tailed from a second terminal
  mkdir -p "$(dirname "$LOG_FILE")"
  touch "$LOG_FILE"

  trap print_summary EXIT
  detect_network

  log "Starting setup process..."
  log "Script version: $SCRIPT_VERSION (commit: $REPO_COMMIT)"
  log "Printer model: $PRINTER_MODEL"
  log "Logging to: $LOG_FILE"
  log ""
  
  phase0_hostname
  log ""
  
  phase1_system_setup
  log ""
  
  phase2_cups_install
  log ""
  
  phase3_hp_drivers
  log ""
  
  phase4_cups_config
  log ""
  
  phase5_dashboard_install
  log ""

  phase6_testing
  log ""
  
  phase7_summary
}

main "$@"
