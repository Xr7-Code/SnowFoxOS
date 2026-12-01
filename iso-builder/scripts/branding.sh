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
# GRUB processes `set theme` assignments in order — the original d-i
# line (deeper in the file) would override our prefix and bring back
# the stock Debian background. Remove every original theme assignment;
# the prefix is the only theme source now.
sed -i '/^[[:space:]]*\(set theme=\|export theme\)/d' "$WORK/grub.cfg"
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
# `menu default` MUST land inside the `label install` block. Appending
# it to the file end would attach it to the trailing `label menu`
# re-entry (vesamenu.c32 + config isolinux.cfg): the BIOS menu would
# then re-display itself forever on timeout instead of booting the
# installer — exactly the "menu stays, nothing happens" failure.
if [[ -f "$ISOLINUX_DIR/txt.cfg" ]] \
    && ! grep -Eq '^[[:space:]]*menu default' "$ISOLINUX_DIR/txt.cfg"; then
    awk '{print} /^label install$/ && !done {print "\tmenu default"; done=1}' \
        "$ISOLINUX_DIR/txt.cfg" > "$ISOLINUX_DIR/txt.cfg.new"
    mv "$ISOLINUX_DIR/txt.cfg.new" "$ISOLINUX_DIR/txt.cfg"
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

# --- 3c. BIOS boot menu text + safe-mode entry --------------------
# d-i's boot menus and F-key help screens say "Debian GNU/Linux"
# everywhere (menu title, welcome text, support hints). Rebrand them
# and add a safe-mode entry: official d-i troubleshooting (install
# guide 5.4.2/5.4.4) says kernel hangs from broken firmware call for
# boot parameters (acpi=off nomodeset) — real boards with ACPI BIOS
# errors need that one keypress away.
# Rebrand every TEXT file in the isolinux tree, whatever its
# extension. -I makes grep skip binaries (syslinux modules, PNGs, the
# boot catalog): their byte streams can carry vendor strings that
# never render in the boot menu, while every human-readable file must
# be Debian-free.
while IFS= read -r -d '' f; do
    sed -i -e 's|Debian GNU/Linux|SnowFoxOS|g' -e 's|Debian|SnowFoxOS|g' "$f"
done < <(grep -rIlZ 'Debian' "$ISOLINUX_DIR" 2>/dev/null || true)

REPO_URL="https://github.com/Xr7-Code/SnowFoxOS"
{
    printf '\x19\f'
    printf '                 Welcome to SnowFoxOS!                        F1\n\n'
    printf 'This is the SnowFoxOS installer.\n\n'
    printf 'HELP INDEX\n\n'
    printf '<F2>  Prerequisites for installing.\n'
    printf '<F3>  Boot methods.\n'
    printf '<F5>  Special boot parameters - overview.\n'
    printf 'If the boot hangs after the menu, pick "Install (safe mode)"\n'
    printf '(acpi=off nomodeset) or add parameters at the boot: prompt.\n'
    printf 'More help: %s\n' "$REPO_URL"
} > "$ISOLINUX_DIR/f1.txt"
{
    printf '\x19\f'
    printf 'SnowFoxOS is free software under the GNU GPL and comes with\n'
    printf 'ABSOLUTELY NO WARRANTY. Source:\n'
    printf '%s\n' "$REPO_URL"
} > "$ISOLINUX_DIR/f10.txt"
sed -i "s|http://www.debian.org/doc/|$REPO_URL|g" "$ISOLINUX_DIR"/*.txt 2>/dev/null || true

if grep -rnI 'Debian' "$ISOLINUX_DIR" >/dev/null 2>&1; then
    grep -rnI 'Debian' "$ISOLINUX_DIR" | head -n 20 >&2 || true
    ib_die "BIOS boot menu still contains Debian branding"
fi

TXT_CFG="$ISOLINUX_DIR/txt.cfg"
if [[ -f "$TXT_CFG" ]] && ! grep -q '^label installsafe' "$TXT_CFG"; then
    KERN="$(awk '/^label install$/{f=1} f&&/^[[:space:]]*kernel /{print $2; exit}' "$TXT_CFG")"
    INITRD="$(awk '/^label install$/{f=1} f&&/append /{for(i=1;i<=NF;i++) if($i ~ /^initrd=/) print $i; exit}' "$TXT_CFG")"
    [[ -n "$KERN" && -n "$INITRD" ]] \
        || ib_die "cannot derive kernel/initrd for the safe-mode entry from txt.cfg"
    {
        echo ''
        echo 'label installsafe'
        printf '\tmenu label ^Install (safe mode, ACPI off)\n'
        printf '\tkernel %s\n' "$KERN"
        printf '\tappend vga=normal %s acpi=off nomodeset --- quiet\n' "$INITRD"
    } >> "$TXT_CFG"
fi

GRUB_CFG="$WORK/out/boot/grub/grub.cfg"

if ! grep -q 'safe mode' "$GRUB_CFG"; then
    BLOCK="$(awk '/^menuentry/{f=1} f{print} f&&/^[[:space:]]*}/{exit}' "$GRUB_CFG")"
    [[ -n "$BLOCK" ]] || ib_die "no grub menuentry found for the safe-mode clone"
    SAFE="$(printf '%s\n' "$BLOCK" \
        | sed -e "1s|menuentry.*|menuentry 'Install (safe mode, ACPI off)' {|" \
              -e 's| vga=[0-9a-z]*| vga=normal|g' \
              -e 's|---|acpi=off nomodeset ---|')"
    awk -v safe="$SAFE" \
        '/^menuentry/{f=1} {print} f&&/^[[:space:]]*}/&&!done{print safe; done=1}' \
        "$GRUB_CFG" > "$GRUB_CFG.new"
    mv "$GRUB_CFG.new" "$GRUB_CFG"
fi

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
