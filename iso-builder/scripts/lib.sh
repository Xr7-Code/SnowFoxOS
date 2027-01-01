#!/usr/bin/env bash
# ============================================================
#  SnowFoxOS ISO builder (v2) — shared library
#  Sourced by every script in this directory. Provides config
#  loading, path variables and log helpers. Not executable.
# ============================================================

# Source-guard
if [[ -n "${_SNOWFOX_ISO_LIB_LOADED:-}" ]]; then
    return 0 2>/dev/null
fi
_SNOWFOX_ISO_LIB_LOADED=1

IB_SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
IB_ROOT="$(cd "$IB_SCRIPT_DIR/.." && pwd)"
REPO_ROOT="$(cd "$IB_ROOT/.." && pwd)"

# Overridable for hosts where the repo directory sits on a small
# filesystem (CI runners): the partial mirror needs ~25 GB.
IB_OUTPUT_DIR="${ISO_BUILDER_OUTPUT_DIR:-$IB_ROOT/output}"

# shellcheck disable=SC2034  # consumed by the step scripts
IB_CONFIG="$IB_ROOT/config/build.conf"
# shellcheck disable=SC2034  # consumed by gen-package-list.sh
IB_CONFIG_DIR="$IB_ROOT/config"
# shellcheck disable=SC2034  # consumed by the step scripts
# Installer menu theme (BIOS splash / GRUB menu background)
IB_THEME_DIR="$IB_CONFIG_DIR/branding/snowfox-theme"
# (IB_OUTPUT_DIR is set above, env-overridable)
# shellcheck disable=SC2034  # consumed by 20-build-iso.sh
IB_OVERLAY_DIR="$IB_ROOT/overlay"
# Generated simple-cdd workspace inputs (profiles + conf), v2 layout
# shellcheck disable=SC2034  # consumed by 20-build-iso.sh
IB_PROFILES_DIR="$IB_ROOT/profiles"
# shellcheck disable=SC2034  # consumed by 20-build-iso.sh
IB_WORK_DIR="$IB_OUTPUT_DIR/build"

# --- Load build.conf -----------------------------------------
if [[ ! -r "$IB_CONFIG" ]]; then
    echo "iso-builder: missing $IB_CONFIG" >&2
    exit 1
fi
# Snapshot env-provided overrides BEFORE sourcing: build.conf assigns
# unconditionally, but an explicitly exported variable must win (CI uses
# this to pick the firstboot browser).
_ENV_FIRSTBOOT_BROWSER="${FIRSTBOOT_INSTALL_BROWSER:-}"
# shellcheck disable=SC1090  # build.conf is a plain config file, resolved at runtime
source "$IB_CONFIG"

# --- Defaults for optional settings --------------------------
DIST="${DIST:-bookworm}"
ARCH="${ARCH:-amd64}"
DEBIAN_MIRROR="${DEBIAN_MIRROR:-http://deb.debian.org/debian/}"
SECURITY_MIRROR="${SECURITY_MIRROR:-http://security.debian.org/debian-security/}"
MIRROR_COMPONENTS="${MIRROR_COMPONENTS:-main contrib non-free non-free-firmware}"
ISO_VERSION="${ISO_VERSION:-}"
DISKTYPE="${DISKTYPE:-DVD}"
SERIAL_CONSOLE="${SERIAL_CONSOLE:-true}"
# Size budget in GiB (fractional values allowed, e.g. 1.3)
MAX_ISO_GB="${MAX_ISO_GB:-1.3}"
# Master switch for the tree-level branding hook (disc-end-hook.sh).
# false = stock d-i menus, debugging only.
BRANDING="${BRANDING:-true}"
FIRSTBOOT_INSTALL_BROWSER="${_ENV_FIRSTBOOT_BROWSER:-${FIRSTBOOT_INSTALL_BROWSER:-none}}"
GPG_KEY="${GPG_KEY:-}"
# ISO metadata, applied PRE-ASSEMBLY by the DISC_END_HOOK (disc-end-hook.sh,
# section 4b): debian-cd's start_new_disc unconditionally overwrites
# DISKINFO/VOLID with Debian defaults, so the hook rewrites
#   /.disk/info, README.diskdefines, $TDIR/$CODENAME/$DISKNUM.diskinfo
# and $TDIR/$CODENAME/$DISKNUM.volid (read by make_image for -A/-V)
# before xorriso assembles the image.
#   DISKINFO -> /.disk/info on the image and the boot-menu titles
#   VOLID    -> the ISO9660 volume id (max 32 chars)
# Empty = derived from the repo VERSION file below.
DISKINFO="${DISKINFO:-}"
VOLID="${VOLID:-}"

case "$DISKTYPE" in
    CD|DVD) ;;
    *)
        echo "iso-builder: invalid DISKTYPE '$DISKTYPE' in build.conf (expected CD or DVD)" >&2
        exit 1
        ;;
esac
case "$FIRSTBOOT_INSTALL_BROWSER" in
    none|zen) ;;
    *)
        echo "iso-builder: invalid FIRSTBOOT_INSTALL_BROWSER '$FIRSTBOOT_INSTALL_BROWSER' in build.conf (expected none or zen)" >&2
        exit 1
        ;;
esac

# --- Logging -------------------------------------------------
ib_info() { echo "[iso-builder] $*"; }
ib_ok()   { echo "[iso-builder] OK: $*"; }
ib_warn() { echo "[iso-builder] WARN: $*"; }
ib_err()  { echo "[iso-builder] ERROR: $*" >&2; }

ib_die() {
    ib_err "$*"
    exit 1
}

# --- Helpers -------------------------------------------------
# ISO version: build.conf override, otherwise the repo VERSION file
# (single source of truth, same rule as lib/utils.sh:get_version).
ib_iso_version() {
    if [[ -n "$ISO_VERSION" ]]; then
        printf '%s\n' "$ISO_VERSION"
        return 0
    fi
    local v
    v="$(head -n1 "$REPO_ROOT/VERSION" 2>/dev/null | tr -d '[:space:]')"
    [[ -n "$v" ]] || v="0.0.0-unknown"
    printf '%s\n' "$v"
}

# ISO9660 volume id (max 32 chars): SNOWFOXOS_<version>, sanitized.
ib_volid() {
    if [[ -n "$VOLID" ]]; then
        printf '%s\n' "$VOLID"
        return 0
    fi
    local v
    v="$(ib_iso_version | tr '[:lower:]' '[:upper:]' | tr -cd 'A-Z0-9._-')"
    printf 'SNOWFOXOS_%s' "${v:-UNKNOWN}" | cut -c1-32
}

# /.disk/info on the image (also feeds the boot-menu titles: debian-cd
# derives the top-level menu title distro name from DISKINFO's first word).
# Deliberately NO Debian release name/number: the shipped image carries
# SnowFoxOS branding only (the installer underneath is stock Debian d-i,
# but that must not show on the media).
ib_diskinfo() {
    if [[ -n "$DISKINFO" ]]; then
        printf '%s\n' "$DISKINFO"
        return 0
    fi
    printf 'SnowFoxOS %s amd64 installer' "$(ib_iso_version)"
}

# MAX_ISO_GB may be fractional (1.3): compute the byte budget with awk,
# bash arithmetic cannot handle floats.
ib_max_iso_bytes() {
    awk -v g="$MAX_ISO_GB" 'BEGIN { printf "%d", g * 1024 * 1024 * 1024 }'
}

# Exit if any of the given commands is missing.
ib_require_cmds() {
    local missing=() cmd
    for cmd in "$@"; do
        command -v "$cmd" >/dev/null 2>&1 || missing+=("$cmd")
    done
    if ((${#missing[@]} > 0)); then
        ib_die "missing required tools: ${missing[*]} (see iso-builder/README.md, section 'Build host')"
    fi
}

# Copy installer/overlay into $IB_OVERLAY_DIR/snowfox (assembled tree).
# Callers must have created $IB_OVERLAY_DIR first.
ib_assemble_overlay_dir() {
    local dest="$IB_OVERLAY_DIR/snowfox"
    [[ -d "$REPO_ROOT/installer/overlay" ]] \
        || ib_die "installer/overlay not found — the ISO overlay is the runtime payload of the image"
    rm -rf "$dest"
    mkdir -p "$dest"
    cp -a "$REPO_ROOT/installer/overlay/." "$dest/"
}

# Print the first usable OVMF image. Combined images only: -bios cannot boot
# the CODE-only flash parts, and some .ms.fd files are zero bytes.
ib_find_ovmf() {
    local f
    for f in /usr/share/ovmf/OVMF.fd /usr/share/qemu/OVMF.fd /usr/share/OVMF/OVMF.fd; do
        [[ -f "$f" && -s "$f" ]] && { printf '%s\n' "$f"; return 0; }
    done
    return 1
}
