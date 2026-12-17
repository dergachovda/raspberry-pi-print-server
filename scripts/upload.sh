#!/usr/bin/env bash
# upload.sh — Deploy print server scripts to Raspberry Pi
# Usage: bash upload.sh [pi@host]
#   e.g. bash upload.sh
#        bash upload.sh pi@192.168.68.200

set -e

PI="${1:-pi@printserver.local}"
REMOTE_DIR="${2:-~}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
VERSION_FILE="$SCRIPT_DIR/../VERSION"
SCRIPT_VERSION=$(tr -d '[:space:]' < "$VERSION_FILE" 2>/dev/null || true)
SCRIPT_VERSION="${SCRIPT_VERSION:-unknown}"
REPO_COMMIT=$(git -C "$SCRIPT_DIR" rev-parse --short HEAD 2>/dev/null || echo "unknown")
DEPLOYED_AT=$(date -u +"%Y-%m-%dT%H:%M:%SZ")

echo "=========================================="
echo "  Deploy: print-server scripts → $PI"
echo "  Version: $SCRIPT_VERSION (commit: $REPO_COMMIT)"
echo "=========================================="

FILES=(
  "setup.sh"
)

for f in "${FILES[@]}"; do
  src="$SCRIPT_DIR/$f"
  if [[ ! -f "$src" ]]; then
    echo "[SKIP] $f — not found at $src"
    continue
  fi
  echo "[COPY] $f → $PI:$REMOTE_DIR/$f"
  if [[ "$REMOTE_DIR" == "~" ]]; then
    scp "$src" "$PI:$f"
  else
    scp "$src" "$PI:$REMOTE_DIR/$f"
  fi
  ssh "$PI" "chmod +x $REMOTE_DIR/$f"
  echo "[OK]   $f deployed"
done

echo "[META] Writing build metadata → $PI:$REMOTE_DIR/.print-server-build"
ssh "$PI" "cat > $REMOTE_DIR/.print-server-build << 'EOF'
REPO_VERSION=$SCRIPT_VERSION
REPO_COMMIT=$REPO_COMMIT
DEPLOYED_AT=$DEPLOYED_AT
EOF"

echo ""
echo "Done. To run on the Pi:"
echo "  ssh $PI"
echo "  sudo bash setup.sh"
