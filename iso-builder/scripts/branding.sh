#!/usr/bin/env bash
# ============================================================
#  SnowFoxOS ISO builder — installer branding + boot menu
#  Post-build surgery on a finished simple-cdd image:
#    1. GRUB menu theme + volume id (branding)
#    2. boot menu: text-mode install only (Graphical install removed)
#    3. kernel parameters: idempotent injection (preseed/profile/
#       serial console) — belt and braces for the debian-cd splice
#  Installed-system theming stays in lib/boot_screen.sh and
#  lib/system_setup.sh — this never touches the target system.
#
#  This step is functionally required (2 + 3), so every failure is
#  fatal. It always re-masters from a full tree extract and only
#  replaces the original on success. Disable with BRANDING=false
#  in build.conf for debugging only — the result then has the
#  stock d-i menu and may not preseed at all.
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
# prepare it for re-adding into the re-mastered image. /EFI/boot/
# grub.cfg sources /boot/grub/grub.cfg, so one change covers BIOS
# and UEFI menus.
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

# --- 2. Full tree extract (re-master basis) ----------------------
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
    || ib_die "$ISOHDPFX missing (isolinux package) — install isolinux on the build host"

TREE="$WORK/cdbuild"
rm -rf "$TREE"
mkdir -p "$TREE"
if ! xorriso -osirrox on -indev "$ISO" -extract / "$WORK/cdroot" >/dev/null 2>&1; then
    ib_die "cannot extract the ISO tree"
fi
# xorriso -extract preserves the ISO9660 directory permissions
# (r-xr-xr-x) — renames inside the tree need write permission on the
# parent directories.
chmod -R u+w "$WORK/cdroot"

RECORDED="$WORK/cdroot/.disk/mkisofs"
[[ -f "$RECORDED" ]] \
    || ib_die "ISO has no .disk/mkisofs record — cannot replay the master command"
REC="$(cat "$RECORDED")"
REC="${REC#*xorriso -as mkisofs }"

# The master merged boot1/ (BIOS isolinux files) into the ISO root;
# split them back out so the recorded sources resolve again.
if [[ "$REC" =~ boot1[[:space:]]+CD1[[:space:]]*$ ]] && [[ -d "$WORK/cdroot/isolinux" ]]; then
    mkdir -p "$TREE/boot1"
    mv "$WORK/cdroot/isolinux" "$TREE/boot1/isolinux"
fi
mv "$WORK/cdroot" "$TREE/CD1"

ISOLINUX_DIR="$TREE/boot1/isolinux"
[[ -d "$ISOLINUX_DIR" ]] || ISOLINUX_DIR="$TREE/CD1/isolinux"
[[ -d "$ISOLINUX_DIR" ]] || ib_die "no isolinux directory in the extracted tree"

# --- 3. Boot menu: text-mode install only -------------------------
# d-i defaults to the Graphical install entry (gtk.cfg holds
# `menu default`; the first grub menuentry is GRUB's default). The
# text-mode installer's TUI is the supported path — remove every
# graphical entry from both boot menus.
sed -i -E '/^[[:space:]]*include[[:space:]].*gtk[^[:space:]]*\.cfg/d' \
    "$ISOLINUX_DIR"/*.cfg
rm -f "$ISOLINUX_DIR"/*gtk*.cfg
if grep -rEq '^[[:space:]]*include[[:space:]].*gtk' "$ISOLINUX_DIR"; then
    ib_die "leftover include of a removed graphical cfg in $ISOLINUX_DIR"
fi
if [[ -f "$ISOLINUX_DIR/txt.cfg" ]] \
    && ! grep -Eq '^[[:space:]]*menu default' "$ISOLINUX_DIR/txt.cfg"; then
    printf '\tmenu default\n' >> "$ISOLINUX_DIR/txt.cfg"
fi

# --- 3b. BIOS boot menu splash -----------------------------------
# The isolinux/vesamenu menu (BIOS boot, what most older laptops use)
# references its own splash.png from stdmenu.cfg — d-i's stock Debian
# background. Replace it with a 640x480 copy of the snowfox theme
# background so BIOS and UEFI menus show the same look.
SPLASH="$THEME_SRC/splash-640x480.png"
[[ -f "$SPLASH" ]] || ib_die "missing $SPLASH"
for dir in "$ISOLINUX_DIR" "$TREE/CD1/isolinux"; do
    if [[ -d "$dir" ]] && [[ -f "$dir/splash.png" ]]; then
        cp -f "$SPLASH" "$dir/splash.png"
    fi
done
if ! cmp -s "$SPLASH" "$ISOLINUX_DIR/splash.png"; then
    ib_die "isolinux splash replacement failed"
fi

GRUB_CFG="$WORK/out/boot/grub/grub.cfg"
sed -i "/menuentry .*Graphical install/,/^[[:space:]]*}/d" "$GRUB_CFG"
if grep -Eq "Graphical install" "$GRUB_CFG"; then
    ib_die "grub.cfg still offers the Graphical install"
fi

# --- 4. Kernel parameters (idempotent injection) -------------------
# simple-cdd exports KERNEL_PARAMS and debian-cd's boot-x86 splices
# it into every boot entry — but the CI images provably reached the
# ISO without it (no preseed, no serial console). Inject the same
# parameters ourselves, guarded per line, so the preseed, the snowfox
# profile and the serial console are always active.
# Localization (locale/keymap) is deliberately NOT injected: d-i must
# ask the standard Debian questions (language -> location -> keyboard).
# The answers flow into the installed system via lib/locale_setup.sh.
PARAMS="preseed/file=/cdrom/simple-cdd/default.preseed"
if [[ "${SERIAL_CONSOLE:-false}" == "true" ]]; then
    PARAMS+=" console=ttyS0,115200 console=tty0"
fi
PARAMS+=" simple-cdd/profiles=snowfox"

if [[ "${SERIAL_CONSOLE:-false}" == "true" ]]; then
    sed -i -e "/^[[:space:]]*append /{/---/{/console=ttyS0/! s|---|${PARAMS} ---|}}" \
        "$ISOLINUX_DIR"/*.cfg
fi
sed -i -e "/^[[:space:]]*linux /{/---/{/console=ttyS0/! s|---|${PARAMS} ---|}}" \
    "$GRUB_CFG"

# The grub theme/surgery only exists in $WORK/out — install it into
# the re-master tree (grub.cfg + theme files).
cp -a "$WORK/out/boot/grub/." "$TREE/CD1/boot/grub/"

# --- 5. Re-master with new volume id ------------------------------
REC="$(printf '%s\n' "$REC" | sed \
    -e "s|-V '[^']*'|-V '$VOLID'|" \
    -e "s|-o [^ ][^ ]*|-o $BRANDED|" \
    -e "s|-isohybrid-mbr [^ ][^ ]*|-isohybrid-mbr $ISOHDPFX|")"

(
    cd "$TREE"
    # shellcheck disable=SC2294,SC2086
    eval "xorriso -as mkisofs $REC"
) >"$WORK/remaster.log" 2>&1 \
    || { tail -n 40 "$WORK/remaster.log" >&2; ib_die "xorriso re-master failed"; }

# --- 6. Sanity: boot files, menu, params must survive --------------
(7z l -ba "$BRANDED" | awk '{print $NF}' | sort -u) > "$WORK/files.txt"
for f in boot/grub/grub.cfg simple-cdd/snowfox-overlay.tar.gz boot/grub/efi.img; do
    grep -Fx "$f" "$WORK/files.txt" >/dev/null \
        || ib_die "branding removed $f from the image"
done
grep -E '^(boot/)?isolinux/isolinux\.bin$' "$WORK/files.txt" >/dev/null \
    || ib_die "branding removed isolinux.bin from the image"

CHECK="$WORK/check"
mkdir -p "$CHECK/boot/grub"
(7z x -y -o"$CHECK" "$BRANDED" 'isolinux' boot/grub/grub.cfg >/dev/null) \
    || ib_die "cannot extract the boot configuration from the branded ISO"
if grep -rEq 'Graphical install' "$CHECK/isolinux" "$CHECK/boot/grub/grub.cfg"; then
    ib_die "Graphical install entries survived the re-master"
fi
if [[ "${SERIAL_CONSOLE:-false}" == "true" ]] \
    && ! grep -rqE '^[[:space:]]*append .*console=ttyS0' "$CHECK/isolinux"; then
    ib_die "isolinux boot entries lost console=ttyS0 in the re-master"
fi

mv -f "$BRANDED" "$ISO"
rm -rf "$WORK"
ib_ok "installer branding applied: $ISO"
