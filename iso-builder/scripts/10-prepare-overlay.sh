#!/usr/bin/env bash
# ============================================================
#  SnowFoxOS ISO builder (v2) — overlay preparation (step 10)
#  Assembles the runtime payload that ships on the ISO:
#    overlay/snowfox-overlay.tar.gz
#      ├── late.sh, 10-..40-*.sh, firstboot/   (from installer/overlay)
#      ├── build-stamp                          (commit, date, version)
#      └── repo/                                (pristine git archive HEAD)
#  The tarball is listed in profiles/snowfox.extra so simple-cdd
#  places it at /simple-cdd/ on the image (= /cdrom/simple-cdd/
#  in the installer environment).
# ============================================================

set -euo pipefail

# shellcheck source=lib.sh
# shellcheck disable=SC1091  # lib.sh path is resolved at runtime
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

ib_require_cmds git tar gzip

mkdir -p "$IB_OVERLAY_DIR"
ib_assemble_overlay_dir

OVERLAY_CONTENT="$IB_OVERLAY_DIR/snowfox"
TARBALL="$IB_OVERLAY_DIR/snowfox-overlay.tar.gz"

# --- build-stamp: commit, date, ISO version, browser policy ---
VERSION="$(ib_iso_version)"
COMMIT="$(git -C "$REPO_ROOT" rev-parse HEAD)"
BUILD_DATE="$(date -Iseconds)"

{
    echo "commit=$COMMIT"
    echo "date=$BUILD_DATE"
    echo "version=$VERSION"
    echo "browser=$FIRSTBOOT_INSTALL_BROWSER"
} > "$OVERLAY_CONTENT/build-stamp"

# --- pristine repo snapshot -----------------------------------
rm -rf "$OVERLAY_CONTENT/repo"
mkdir -p "$OVERLAY_CONTENT/repo"
git -C "$REPO_ROOT" archive HEAD | tar -x -C "$OVERLAY_CONTENT/repo"
echo "repo snapshot: $(find "$OVERLAY_CONTENT/repo" -type f | wc -l) files from $COMMIT"

# --- sanity: the overlay scripts the late_command needs -------
for f in late.sh 10-apt-policy.sh 20-base.sh 30-gpu.sh 40-firstboot.sh firstboot/firstboot.sh; do
    [[ -f "$OVERLAY_CONTENT/$f" ]] || ib_die "overlay incomplete: installer/overlay/$f missing"
done

# --- pack ------------------------------------------------------
rm -f "$TARBALL"
tar -czf "$TARBALL" -C "$OVERLAY_CONTENT" .

ib_ok "overlay tarball: $TARBALL ($(du -h "$TARBALL" | cut -f1), version $VERSION)"
