#!/usr/bin/env bash
# upload.sh — Deploy print server scripts and web dashboard to Raspberry Pi
# Usage: bash upload.sh [pi@host] [remote_dir]
#   e.g. bash upload.sh
#        bash upload.sh pi@192.168.68.109

set -e

PI="${1:-pi@printserver.local}"
REMOTE_DIR="${2:-~}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
VERSION_FILE="$REPO_ROOT/VERSION"
SCRIPT_VERSION=$(tr -d '[:space:]' < "$VERSION_FILE" 2>/dev/null || true)
SCRIPT_VERSION="${SCRIPT_VERSION:-unknown}"
REPO_COMMIT=$(git -C "$SCRIPT_DIR" rev-parse --short HEAD 2>/dev/null || echo "unknown")
DEPLOYED_AT=$(date -u +"%Y-%m-%dT%H:%M:%SZ")

echo "=========================================="
echo "  Deploy: print-server → $PI"
echo "  Version: $SCRIPT_VERSION (commit: $REPO_COMMIT)"
echo "=========================================="

TMP_STAGE=$(mktemp -d)
trap 'rm -rf "$TMP_STAGE"' EXIT

ITEMS=()

if [[ -f "$SCRIPT_DIR/setup.sh" ]]; then
  cp "$SCRIPT_DIR/setup.sh" "$TMP_STAGE/setup.sh"
  chmod +x "$TMP_STAGE/setup.sh"
  ITEMS+=("setup.sh")
  echo "[STAGE] setup.sh"
else
  echo "[ERROR] setup.sh not found at $SCRIPT_DIR/setup.sh" >&2
  exit 1
fi

if [[ -d "$REPO_ROOT/dashboard" ]]; then
  cp -r "$REPO_ROOT/dashboard" "$TMP_STAGE/dashboard"
  rm -rf "$TMP_STAGE/dashboard/__pycache__"
  ITEMS+=("dashboard")
  echo "[STAGE] dashboard/"
else
  echo "[SKIP]  dashboard/ — not found at $REPO_ROOT/dashboard"
fi

cat > "$TMP_STAGE/.print-server-build" << EOF
REPO_VERSION=$SCRIPT_VERSION
REPO_COMMIT=$REPO_COMMIT
DEPLOYED_AT=$DEPLOYED_AT
EOF
ITEMS+=(".print-server-build")
echo "[STAGE] .print-server-build"

BUNDLE_NAME="print-server-bundle.tar.gz"
(cd "$TMP_STAGE" && tar -czf "$BUNDLE_NAME" "${ITEMS[@]}")

echo "[COPY]  $BUNDLE_NAME → $PI:~/$BUNDLE_NAME"
# Use -O (legacy SCP) + IPQoS=cs0 to avoid OpenSSH bulk-transfer DSCP/SFTP stalls on Pi Zero W Wi-Fi
scp -O -o IPQoS=cs0 -o ConnectTimeout=15 "$TMP_STAGE/$BUNDLE_NAME" "$PI:$BUNDLE_NAME"

echo "[EXTRACT] Unpacking on $PI:$REMOTE_DIR..."
if [[ "$REMOTE_DIR" == "~" ]]; then
  REMOTE_CMD="rm -rf ~/dashboard && tar -xzf ~/$BUNDLE_NAME -C ~ && rm -f ~/$BUNDLE_NAME && chmod +x ~/setup.sh"
else
  REMOTE_CMD="mkdir -p '$REMOTE_DIR' && rm -rf '$REMOTE_DIR/dashboard' && tar -xzf ~/$BUNDLE_NAME -C '$REMOTE_DIR' && rm -f ~/$BUNDLE_NAME && chmod +x '$REMOTE_DIR/setup.sh'"
fi

ssh -o IPQoS=cs0 -o ConnectTimeout=15 "$PI" "$REMOTE_CMD"

echo "[OK]    Deployed setup.sh, dashboard/, and build metadata"
echo ""
echo "Done. To run on the Pi:"
echo "  ssh $PI"
echo "  sudo bash setup.sh"
