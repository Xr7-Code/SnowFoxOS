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

# --- Host architecture ----------------------------------------
# The image targets amd64 and simple-cdd cannot cross-build: anything
# but x86_64 fails deep inside debootstrap with confusing errors.
HOST_ARCH="$(uname -m)"
case "$HOST_ARCH" in
    x86_64|amd64) ib_ok "host architecture: $HOST_ARCH" ;;
    *)
        check_fail "host architecture is $HOST_ARCH — the builder only builds amd64 images natively (run on an x86_64 machine, or in an x86_64 container/VM)"
        ;;
esac

# --- Host distribution -----------------------------------------
# The TARGET image is always Debian 12 (the mirror provides it), so the
# host release is not a hard requirement: simple-cdd on a Debian-family
# host (Debian 11/13, Ubuntu) works, other systems are untested. Warn,
# but let the builder decide — ISO_BUILDER_ALLOW_HOST=1 is kept as a
# no-op for compatibility with older CI setups.
if [[ -r /etc/os-release ]]; then
    # shellcheck disable=SC1091
    . /etc/os-release
    if [[ "${VERSION_ID:-}" == "12" && "${ID:-}" == "debian" ]]; then
        ib_ok "host is Debian 12 (Bookworm)"
    elif [[ "${ID_LIKE:-}" == *debian* || "${ID:-}" =~ ^(debian|ubuntu|devuan|kali|linuxmint)$ ]]; then
        ib_warn "host is ${PRETTY_NAME:-unknown}, not Debian 12 — Debian-family host, continuing (the built image is Debian 12 regardless; ISO_BUILDER_ALLOW_HOST=1 no longer needed)"
    else
        ib_warn "host is ${PRETTY_NAME:-unknown}, not Debian 12 — untested host, continuing (target image is Debian 12 regardless; override remains: ISO_BUILDER_ALLOW_HOST=1)"
    fi
else
    ib_warn "cannot read /etc/os-release — host distribution unknown, continuing"
fi

# --- Tools ------------------------------------------------------
# Split into BUILD tools (always required) and VERIFY tools (only
# needed by 30-verify-iso.sh — skipped entirely by --no-verify, and
# the boot tests alone by ISO_BUILDER_SKIP_BOOT_TESTS=1).
# Core build
ib_require_cmds curl rsync
# simple-cdd stack (debian-cd ships as /usr/share/debian-cd, pulled in
# by the simple-cdd package via its debian-cd dependency)
ib_require_cmds build-simple-cdd reprepro xorriso rsync genisoimage
# ISO pool assembly needs FAT tools: the preseed late_command copies the
# overlay from /cdrom (ISO9660), but efi.img and the ESP structures are
# FAT filesystems built by debian-cd via mtools/mkfs.msdos.
ib_require_cmds mcopy mkfs.msdos
# git only when this is actually a git checkout (a zip/tarball download
# builds fine without it — 10-prepare-overlay.sh copies the tree).
if git -C "$REPO_ROOT" rev-parse HEAD >/dev/null 2>&1; then
    ib_require_cmds git
fi
# gpg only when signing is configured.
if [[ -n "$GPG_KEY" ]]; then
    ib_require_cmds gpg
fi
# Verification / testing — only needed when the ISO will be verified.
if [[ "${ISO_BUILDER_NO_VERIFY:-0}" == "1" ]]; then
    ib_info "--no-verify: qemu/expect/7z/OVMF not required for this run"
else
    ib_require_cmds 7z xorriso
    if [[ "${ISO_BUILDER_SKIP_BOOT_TESTS:-0}" == "1" ]]; then
        ib_info "ISO_BUILDER_SKIP_BOOT_TESTS=1 — qemu/expect/OVMF not required for this run"
    else
        ib_require_cmds qemu-system-x86_64 expect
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
            if [[ -f "$f" && -s "$f" ]]; then OVMF_FOUND="$f"; break; fi
        done
        if [[ -n "$OVMF_FOUND" ]]; then
            ib_ok "OVMF firmware found: $OVMF_FOUND"
        else
            check_fail "OVMF firmware not found (package: ovmf) — needed for the UEFI USB boot test"
        fi
    fi
fi

# --- Disk space ------------------------------------------------
# First build downloads a partial Debian mirror (several GB).
# `|| true` guards the pipeline: df fails on a not-yet-existing output
# dir, and under `set -e -o pipefail` that would otherwise kill the
# script silently inside this assignment.
# A standalone run of this step happens before build.sh has created
# the output directory. Resolve the nearest existing parent so df can
# report the filesystem that will hold it (df on a missing path used
# to leave FREE_GB empty and fail the check with "unknown GB").
DISK_CHECK_DIR="$IB_OUTPUT_DIR"
while [[ ! -d "$DISK_CHECK_DIR" && "$DISK_CHECK_DIR" != "/" ]]; do
    DISK_CHECK_DIR="$(dirname "$DISK_CHECK_DIR")"
done
FREE_GB="$(df -BG --output=avail "$DISK_CHECK_DIR" 2>/dev/null | tail -n1 | tr -dc '0-9' || true)"
if [[ -n "$FREE_GB" ]] && ((FREE_GB >= 25)); then
    ib_ok "${FREE_GB} GB free on $(df --output=target "$DISK_CHECK_DIR" | tail -n1) (output: $IB_OUTPUT_DIR)"
else
    check_fail "less than 25 GB free on $DISK_CHECK_DIR for $IB_OUTPUT_DIR (${FREE_GB:-unknown} GB) — the partial mirror needs the space"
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
