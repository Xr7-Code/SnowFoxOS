#!/usr/bin/env bash
# ============================================================
#  SnowFoxOS ISO builder — shared library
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
# (IB_OUTPUT_DIR is set above, env-overridable)
# shellcheck disable=SC2034  # consumed by the step scripts
IB_OVERLAY_DIR="$IB_ROOT/overlay"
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
LOCALE="${LOCALE:-en_US.UTF-8}"
KEYBOARD="${KEYBOARD:-de}"
ISO_VERSION="${ISO_VERSION:-}"
DISKTYPE="${DISKTYPE:-DVD}"
MAX_ISO_GB="${MAX_ISO_GB:-4}"
FIRSTBOOT_INSTALL_BROWSER="${_ENV_FIRSTBOOT_BROWSER:-${FIRSTBOOT_INSTALL_BROWSER:-none}}"
GPG_KEY="${GPG_KEY:-}"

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
ib_warn() { echo "[iso-builder] WARN: $*" >&2; }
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
