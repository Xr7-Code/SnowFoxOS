#!/usr/bin/env bash
# ============================================================
#  SnowFoxOS ISO builder (v2) — package list generator
#  Derives config/packages.base.list (installed into /target) and
#  config/packages.pool.list (POOL_ONLY: ISO pool only, staged as
#  profiles/snowfox.downloads) from the lib/ package arrays and
#  apt-get install calls. lib/ is the single source of truth;
#  these lists are never hand-maintained.
#
#  Usage:
#    scripts/gen-package-list.sh            write the lists
#    scripts/gen-package-list.sh --check    exit 1 if stale
# ============================================================

set -euo pipefail

# shellcheck source=lib.sh
# shellcheck disable=SC1091  # lib.sh path is resolved at runtime
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

CHECK_ONLY=false
[[ "${1:-}" == "--check" ]] && CHECK_ONLY=true

OUTPUT="$IB_CONFIG_DIR/packages.base.list"
POOL_OUTPUT="$IB_CONFIG_DIR/packages.pool.list"

# Modules that install packages on the ISO path. The module list
# comes from lib/phase.sh — the same function install.sh uses.
# dns_setup.sh is sourced by install.sh in every mode.
# shellcheck source=../../lib/phase.sh
# shellcheck disable=SC1091  # resolved from the repo root at runtime
source "$REPO_ROOT/lib/phase.sh"
MODULES=()
for m in $(phase_modules iso-base) $(phase_modules iso-gpu) dns_setup.sh; do
    [[ -f "$REPO_ROOT/lib/$m" ]] || ib_die "lib/$m (from phase_modules) does not exist"
    MODULES+=("$REPO_ROOT/lib/$m")
done

# --- Exclusions -----------------------------------------------
# Documented in iso-builder/README.md and docs/PACKAGES.md:
#   linux-xanmod-lts-x64v3  XanMod repo only; ISO offline path uses
#                           the stock Debian kernel (exit-75 rule)
#   clang lld llvm          ISO-path XanMod/DKMS build toolchain:
#                           the offline ISO boots the stock Debian
#                           kernel, so no kernel is ever compiled on
#                           the installed system during the offline
#                           install (iso-gpu defers to firstboot,
#                           which has network). Saves ~500 MB in the
#                           pool — decisive for the 1.3 GB budget.
#   clang-19 lld-19         not in bookworm; kernel_drivers.sh falls
#                           back to clang/lld
#   nvidia-detect           non-free, only needed at first boot (GPU step,
#                           network): picks the hardware-specific driver
#                           NVIDIA CUDA repo only (network-only path)
#   vlc gimp codium onlyoffice-desktopeditors
#                           ask_install defaults to "no"; installed
#                           later via `snowfox stash`
#   yt-dlp nodejs gum       full-phase only (default_apps.sh skips
#                           them on the ISO path)
#   bookworm-backports      suite name from a `-t` argument, not a
#                           package
EXCLUDE_RE='^(linux-xanmod-lts-x64v3|clang|lld|llvm|clang-19|lld-19|nvidia-detect|vlc|gimp|codium|onlyoffice-desktopeditors|yt-dlp|nodejs|gum|bookworm-backports)$'

# Package names never contain quotes or shell punctuation. Any line
# carrying a double quote therefore belongs to log/warn text, not to
# a package list — such lines end the capture instead of contributing
# tokens (keeps prose like "falling back to Debian kernel" out).
extract_packages() {
    awk '
        # BASE_PACKAGES=( ... ) array block
        in_array && /^\)/ { in_array = 0; next }
        in_array {
            gsub(/#.*/, "")
            n = split($0, t, /[ \t]+/)
            for (i = 1; i <= n; i++) if (t[i] != "") print t[i]
            next
        }
        /^BASE_PACKAGES=\(/ { in_array = 1; sub(/^BASE_PACKAGES=\(/, ""); gsub(/#.*/, ""); n = split($0, t, /[ \t]+/); for (i = 1; i <= n; i++) if (t[i] != "") print t[i]; next }

        # inside an apt-get install continuation
        in_install && /\\$/ {
            if (/"/) { in_install = 0; next }
            sub(/.*apt-get install/, "")
            gsub(/\\$/, "")
            n = split($0, t, /[ \t]+/)
            for (i = 1; i <= n; i++) if (t[i] != "") print t[i]
            next
        }
        in_install {
            in_install = 0
            if (/"/) next
            sub(/.*apt-get install/, "")
            n = split($0, t, /[ \t]+/)
            for (i = 1; i <= n; i++) if (t[i] != "") print t[i]
            next
        }
        /apt-get install/ {
            sub(/.*apt-get install/, "")
            gsub(/#.*/, "")
            if (/"/) next
            in_install = /\\$/
            if (in_install) sub(/\\$/, "")
            n = split($0, t, /[ \t]+/)
            for (i = 1; i <= n; i++) if (t[i] != "") print t[i]
            next
        }
    ' "$@"
}

RAW="$(extract_packages "${MODULES[@]}")"

# --- Pool-only supplements -------------------------------------
# Packages that MUST be in the offline pool for d-i's grub-installer
# to finish on UEFI systems, but must NOT be installed into /target
# by simple-cdd: profiles/<profile>.packages is apt-installed into
# /target by simple-cdd-profiles, whereas profiles/<profile>.downloads
# only populates the ISO mirror. Keeping them in .packages pulled
# grub-efi-amd64-bin/shim-signed into /target; on BIOS installs
# grub-installer then aborts in `dpkg -P grub-efi-amd64-bin` because
# shim-signed depends on it. d-i's grub-installer apt-installs
# grub-efi-amd64 (UEFI) or grub-pc (BIOS) from the pool itself:
#   grub-efi-amd64-signed  signed grub image; grub-install refuses
#                          to write an unsigned grubx64.efi when
#                          Secure Boot is enabled
#   shim-signed            first-stage loader for Secure Boot
#   efibootmgr             only a Recommends of grub-efi-amd64-bin,
#                          so the mirror's dependency closure never
#                          pulls it in — grub-install needs the
#                          binary to write the NVRAM boot entry
POOL_ONLY=(efibootmgr grub-efi-amd64-signed shim-signed)

filter_packages() {
    while read -r pkg; do
        case "$pkg" in
            ''|-*|*\$*|*\"*|*\(*|*\)*|*\;*) continue ;;
            */*) continue ;;
            *:i386) continue ;;
            *:amd64) pkg="${pkg%%:amd64}" ;;
        esac
        [[ "$pkg" =~ ^(if|then|else|elif|fi|do|done|for|while|in|and|or|true|false)$ ]] && continue
        [[ "$pkg" =~ ^[a-z0-9][a-z0-9+._-]*$ ]] || continue
        [[ "$pkg" =~ $EXCLUDE_RE ]] && continue
        printf '%s\n' "$pkg"
    done | LC_ALL=C sort -u   # C collation: the committed list must byte-match on any host/locale
}

BASE_FILTERED="$(printf '%s\n' "$RAW" | filter_packages)"
POOL_FILTERED="$(printf '%s\n' "${POOL_ONLY[@]}" | filter_packages)"

BASE_HEADER="# Generated by iso-builder/scripts/gen-package-list.sh from lib/ (phase iso-base + iso-gpu). DO NOT EDIT."
POOL_HEADER="# Generated by iso-builder/scripts/gen-package-list.sh — POOL_ONLY UEFI bootloader supplements (staged as snowfox.downloads: ISO pool only, NOT installed into /target). DO NOT EDIT."
BASE_BODY="$(printf '%s\n' "$BASE_HEADER" "$BASE_FILTERED" | grep -v '^$')"
POOL_BODY="$(printf '%s\n' "$POOL_HEADER" "$POOL_FILTERED" | grep -v '^$')"

if $CHECK_ONLY; then
    if [[ ! -f "$OUTPUT" ]] || [[ "$BASE_BODY" != "$(grep -v '^$' "$OUTPUT")" ]]; then
        ib_err "packages.base.list is stale — run: bash iso-builder/scripts/gen-package-list.sh"
        exit 1
    fi
    if [[ ! -f "$POOL_OUTPUT" ]] || [[ "$POOL_BODY" != "$(grep -v '^$' "$POOL_OUTPUT")" ]]; then
        ib_err "packages.pool.list is stale — run: bash iso-builder/scripts/gen-package-list.sh"
        exit 1
    fi
    ib_ok "packages.base.list and packages.pool.list are up to date"
    exit 0
fi

printf '%s\n' "$BASE_BODY" > "$OUTPUT"
printf '%s\n' "$POOL_BODY" > "$POOL_OUTPUT"
ib_ok "wrote $OUTPUT ($({ grep -vc '^#' "$OUTPUT" || true; }) packages)"
ib_ok "wrote $POOL_OUTPUT ($({ grep -vc '^#' "$POOL_OUTPUT" || true; }) packages)"
