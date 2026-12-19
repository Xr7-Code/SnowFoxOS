#!/usr/bin/env bash
# ============================================================
#  SnowFoxOS v4 — ISO overlay step 20: base install
# ============================================================

set -euo pipefail

LOG="/var/log/snowfox-install.log"
exec >> "$LOG" 2>&1

echo ""
echo "=== 20-base.sh $(date -Iseconds) ==="

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$HERE/repo"

# 1. Copy the embedded repo to /opt/snowfox-src
install -d -m 0755 /opt
rm -rf /opt/snowfox-src
cp -a "$REPO" /opt/snowfox-src
# Defensive: install.sh refuses to run unless the tree is root-owned and
# not group/world-writable. Do not rely on the tarball's archived owner.
chown -R root:root /opt/snowfox-src
chmod -R go-w /opt/snowfox-src
echo "[20] repo snapshot at /opt/snowfox-src"

# 1b. Stage the pinned downloads bundled into the ISO (Nerd Font, Bibata,
#     fastfetch) so this offline install does not depend on the network.
#     They stay in /opt/snowfox-assets until first-boot setup is complete.
if [[ -d "$HERE/assets" ]]; then
    install -d -m 0755 /opt/snowfox-assets
    cp -a "$HERE/assets/." /opt/snowfox-assets/
    chown -R root:root /opt/snowfox-assets
    echo "[20] bundled assets: $(ls /opt/snowfox-assets | tr '\n' ' ')"
else
    echo "[20] no bundled assets in overlay (will be downloaded when online)"
fi
export SNOWFOX_ASSET_CACHE="/opt/snowfox-assets"

# 2. Run the base phase
export SCRIPT_DIR="/opt/snowfox-src"
export SNOWFOX_PHASE="iso-base"
export SNOWFOX_DEFAULTS="true"

cd /opt/snowfox-src
bash install.sh --phase iso-base --defaults
echo "[20] iso-base complete"