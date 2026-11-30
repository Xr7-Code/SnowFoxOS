#!/usr/bin/env bash
# ============================================================
#  SnowFoxOS ISO builder — installer branding helper
#  Applies the *installer's own* branding (GRUB menu theme,
#  volume id) to a finished simple-cdd image via xorriso.
#  Installed-system theming stays in lib/boot_screen.sh and
#  lib/system_setup.sh — this never touches the target system.
#
#  Conservative by design: every step writes to a new ISO first
#  and only replaces the original on success; on any failure the
#  build keeps the unbranded image (which boots identically).
#  Disable with BRANDING=false in build.conf.
# ============================================================

set -euo pipefail

IB_SCRIPTS="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
source "$IB_SCRIPTS/lib.sh"

ib_require_cmds xorriso 7z

ISO="${1:?usage: branding.sh <iso>}"
VERSION="$(ib_iso_version)"
VOLID="SNOWFOXOS_$(printf '%s' "$VERSION" | tr -cd '[:alnum:]')"
THEME_SRC="$IB_CONFIG_DIR/branding/snowfox-theme"
BRAND_TMP="$IB_OUTPUT_DIR/.branding"

[[ -f "$THEME_SRC/theme.txt" ]] || ib_die "missing $THEME_SRC/theme.txt"
[[ -f "$THEME_SRC/background.png" ]] || ib_die "missing $THEME_SRC/background.png"

ib_info "applying installer branding: volid=$VOLID, GRUB theme"

# --- 1. GRUB menu theme -----------------------------------------
# Extract the installer grub.cfg, point it at the snowfox theme and
# re-add both into the re-mastered image. /EFI/boot/grub.cfg sources
# /boot/grub/grub.cfg, so one change covers BIOS and UEFI menus.
WORK="$BRAND_TMP"
rm -rf "$WORK"
mkdir -p "$WORK/out/boot/grub"

xorriso -osirrox on -indev "$ISO" \
    -extract /boot/grub/grub.cfg "$WORK/grub.cfg" >/dev/null 2>&1 \
    || ib_die "cannot extract boot/grub/grub.cfg from the ISO"

THEME_PREFIX="# SnowFoxOS installer branding
set theme=/boot/grub/themes/snowfox/theme.txt
export theme"
{ echo "$THEME_PREFIX"; cat "$WORK/grub.cfg"; } > "$WORK/out/boot/grub/grub.cfg"

mkdir -p "$WORK/out/boot/grub/themes"
cp -a "$THEME_SRC" "$WORK/out/boot/grub/themes/snowfox"

# --- 2. Re-master with new volume id -----------------------------
# xorriso modify mode with -boot_image any keep copies isolinux.bin
# verbatim, including its boot info table (bytes 8-63: own extent
# LBA, length, checksum). The boot file lands at a different extent
# in the re-mastered image, so isolinux loads garbage and dies with
# "Image checksum error, sorry...". Instead, extract the full tree
# and replay the ORIGINAL master command: debian-cd records it in
# /.disk/mkisofs, and its -boot-info-table option re-patches
# isolinux.bin (plus isohybrid MBR and EFI boot) for the new layout.
BRANDED="$WORK/snowfoxos-branded.iso"
ISOHDPFX="/usr/lib/ISOLINUX/isohdpfx.bin"
[[ -f "$ISOHDPFX" ]] \
    || ib_die "$ISOHDPFX missing (isolinux package) — keeping the unbranded ISO"

TREE="$WORK/cdbuild"
rm -rf "$TREE"
mkdir -p "$TREE"
if ! xorriso -osirrox on -indev "$ISO" -extract / "$WORK/cdroot" >/dev/null 2>&1; then
    ib_die "cannot extract the ISO tree — keeping the unbranded ISO"
fi
RECORDED="$WORK/cdroot/.disk/mkisofs"
[[ -f "$RECORDED" ]] \
    || ib_die "ISO has no .disk/mkisofs record — keeping the unbranded ISO"
REC="$(cat "$RECORDED")"
REC="${REC#*xorriso -as mkisofs }"

# The master merged boot1/ (BIOS isolinux files) into the ISO root;
# split them back out so the recorded sources resolve again.
if [[ "$REC" =~ boot1[[:space:]]+CD1[[:space:]]*$ ]] && [[ -d "$WORK/cdroot/isolinux" ]]; then
    mkdir -p "$TREE/boot1"
    mv "$WORK/cdroot/isolinux" "$TREE/boot1/isolinux"
fi
mv "$WORK/cdroot" "$TREE/CD1"

REC="$(printf '%s\n' "$REC" | sed \
    -e "s|-V '[^']*'|-V '$VOLID'|" \
    -e "s|-o [^ ][^ ]*|-o $BRANDED|" \
    -e "s|-isohybrid-mbr [^ ][^ ]*|-isohybrid-mbr $ISOHDPFX|")"

(
    cd "$TREE"
    # shellcheck disable=SC2294,SC2086
    eval "xorriso -as mkisofs $REC"
) >"$WORK/remaster.log" 2>&1 \
    || { tail -n 40 "$WORK/remaster.log" >&2; ib_die "xorriso re-master failed — keeping the unbranded ISO"; }

# --- 3. Sanity: boot files and overlay must survive --------------
(7z l -ba "$BRANDED" | awk '{print $NF}' | sort -u) > "$WORK/files.txt"
for f in boot/grub/grub.cfg simple-cdd/snowfox-overlay.tar.gz boot/grub/efi.img; do
    grep -Fx "$f" "$WORK/files.txt" >/dev/null \
        || ib_die "branding removed $f from the image — keeping the unbranded ISO"
done
grep -E '^(boot/)?isolinux/isolinux\.bin$' "$WORK/files.txt" >/dev/null \
    || ib_die "branding removed isolinux.bin from the image — keeping the unbranded ISO"

mv -f "$BRANDED" "$ISO"
rm -rf "$WORK"
ib_ok "installer branding applied: $ISO"
