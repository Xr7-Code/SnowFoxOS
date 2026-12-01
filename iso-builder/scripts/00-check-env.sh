#!/usr/bin/env bash
# ============================================================
#  SnowFoxOS ISO builder (v2) — environment check (step 00)
#  Verifies the build host: Debian 12, required tools, OVMF
#  firmware, disk space and network. Run before every build
#  via build.sh.
# ============================================================

set -euo pipefail

# shellcheck source=lib.sh
# shellcheck disable=SC1091  # lib.sh path is resolved at runtime
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

FAILURES=0
check_fail() {
    ib_err "$1"
    FAILURES=$((FAILURES + 1))
}

echo "=== SnowFoxOS ISO builder (v2) — environment check ==="
echo "repo:    $REPO_ROOT"
echo "dist:    $DIST ($ARCH)"
echo "mirror:  $DEBIAN_MIRROR"
echo "budget:  MAX_ISO_GB=$MAX_ISO_GB"
echo ""

# --- simple-cdd refuses to run as root -----------------------
if [[ "$(id -u)" -eq 0 ]]; then
    check_fail "build-simple-cdd refuses to run as root — run 'bash iso-builder/build.sh' as a regular user (sudo is not needed for the build itself)"
fi

# --- Host distribution: Debian 12 (Bookworm) ------------------
# The d-i components and the simple-cdd tooling are matched to
# Bookworm; other host releases are untested.
if [[ -r /etc/os-release ]]; then
    # shellcheck disable=SC1091
    . /etc/os-release
    if [[ "${VERSION_ID:-}" == "12" && "${ID:-}" == "debian" ]]; then
        ib_ok "host is Debian 12 (Bookworm)"
    else
        ib_warn "host is ${PRETTY_NAME:-unknown}, not Debian 12"
        if [[ "${ISO_BUILDER_ALLOW_HOST:-0}" == "1" ]]; then
            ib_warn "ISO_BUILDER_ALLOW_HOST=1 set — continuing despite host mismatch"
        else
            check_fail "build host must be Debian 12 (override: ISO_BUILDER_ALLOW_HOST=1)"
        fi
    fi
else
    check_fail "cannot read /etc/os-release"
fi

# --- Tools ----------------------------------------------------
# Core build
ib_require_cmds git curl gpg
# simple-cdd stack (debian-cd ships as /usr/share/debian-cd, pulled in
# by the simple-cdd package via its debian-cd dependency)
ib_require_cmds build-simple-cdd reprepro xorriso rsync genisoimage
# ISO pool assembly needs FAT tools: the preseed late_command copies the
# overlay from /cdrom (ISO9660), but efi.img and the ESP structures are
# FAT filesystems built by debian-cd via mtools/mkfs.msdos.
ib_require_cmds mcopy mkfs.msdos
# Verification / testing
ib_require_cmds shellcheck qemu-system-x86_64 qemu-img expect 7z
if ((FAILURES > 0)); then
    ib_die "environment check failed — install the missing packages (see iso-builder/README.md, section 'Build host')"
fi
ib_ok "all required tools present"

# OVMF firmware for the UEFI USB boot test.
# Combined firmware images only — the -bios option cannot boot the
# CODE-only flash parts (/usr/share/OVMF/OVMF_CODE*.fd), and several
# of the .ms.fd files in the ovmf package are zero bytes.
OVMF_CANDIDATES=(
    /usr/share/ovmf/OVMF.fd
    /usr/share/qemu/OVMF.fd
    /usr/share/OVMF/OVMF.fd
)
OVMF_FOUND=""
for f in "${OVMF_CANDIDATES[@]}"; do
    [[ -f "$f" && -s "$f" ]] && { OVMF_FOUND="$f"; break; }
done
if [[ -n "$OVMF_FOUND" ]]; then
    ib_ok "OVMF firmware found: $OVMF_FOUND"
else
    check_fail "OVMF firmware not found (package: ovmf) — needed for the UEFI USB boot test"
fi

# --- Disk space ------------------------------------------------
# First build downloads a partial Debian mirror (several GB).
FREE_GB="$(df -BG --output=avail "$IB_OUTPUT_DIR" 2>/dev/null | tail -n1 | tr -dc '0-9')"
if [[ -n "$FREE_GB" ]] && ((FREE_GB >= 25)); then
    ib_ok "${FREE_GB} GB free on $(df --output=target "$IB_OUTPUT_DIR" | tail -n1)"
else
    check_fail "less than 25 GB free on $IB_OUTPUT_DIR (${FREE_GB:-unknown} GB) — the partial mirror needs the space"
fi

# --- Network ----------------------------------------------------
if curl -fsS --head --max-time 15 "${DEBIAN_MIRROR}dists/${DIST}/Release" >/dev/null 2>&1; then
    ib_ok "mirror reachable: $DEBIAN_MIRROR"
else
    check_fail "cannot reach ${DEBIAN_MIRROR}dists/${DIST}/Release"
fi

# --- Theme assets (pre-assembly branding) -----------------------
[[ -f "$IB_THEME_DIR/splash-640x480.png" ]] \
    || check_fail "missing $IB_THEME_DIR/splash-640x480.png — the disc-end hook and the verify gate need it"

if ((FAILURES > 0)); then
    ib_die "environment check failed with $FAILURES problem(s)"
fi

ib_ok "environment check passed"
