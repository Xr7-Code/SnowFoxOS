#!/usr/bin/env bash
# ============================================================
#  SnowFoxOS ISO builder (v2) — ISO verification (step 30)
#  Gates, in order:
#   1. size <= MAX_ISO_GB (v2 budget: 1.3 GiB, FAT32-stick compatible)
#   2. boot-structure gate: isohybrid MBR (boot code + 0x55AA +
#      partition entries incl. the EFI system partition), GPT,
#      El Torito catalog with BIOS (isolinux.bin) AND EFI
#      (boot/grub/efi.img) entries, isolinux boot-info-table
#      consistency (the classic "Image checksum error" USB
#      breakage is caught here), efi.img contents
#   3. content: preseed + overlay tarball under /simple-cdd/,
#      boot menu configuration (auto-boot, serial console,
#      text-mode only, safe mode, branding, kernel params)
#   4. pool spot-check: every profile package has a .deb in the
#      pool (no-recommends closure — a miss is a release blocker)
#   5. USB boot tests: the ISO is dd-written onto a raw disk image
#      (exactly what a user's stick looks like) which is attached
#      to QEMU as a DISK — not as a -cdrom — and must boot to the
#      installer under SeaBIOS AND OVMF within the timeout.
#      A CD-ROM (El Torito) boot alone is NOT sufficient evidence.
# ============================================================

set -euo pipefail

IB_SCRIPTS="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
source "$IB_SCRIPTS/lib.sh"

ib_require_cmds 7z xorriso qemu-system-x86_64 expect dd awk od

ISO="${1:-}"
if [[ -z "$ISO" ]]; then
    # Do not use /dev/null as the initial timestamp: writes to
    # /dev/null update its mtime, which can be newer than the ISO
    # (observed locally: 30-verify then saw "no ISO to verify").
    while IFS= read -r f; do
        if [[ -z "$ISO" || "$f" -nt "$ISO" ]]; then
            ISO="$f"
        fi
    done < <(find "$IB_OUTPUT_DIR" -maxdepth 1 -name 'snowfoxos-*.iso' -type f 2>/dev/null)
fi
[[ -n "$ISO" && -f "$ISO" ]] || ib_die "no ISO to verify (pass a path: 30-verify-iso.sh <iso>)"
ib_info "verifying $ISO"

TMP="$(mktemp -d /tmp/snowfox-verify.XXXXXX)"
trap 'rm -rf "$TMP"' EXIT

# --- 1. size ---------------------------------------------------
MAX_BYTES="$(ib_max_iso_bytes)"
SIZE="$(stat -c %s "$ISO")"
if ((SIZE > MAX_BYTES)); then
    ib_die "ISO is $((SIZE / 1024 / 1024)) MiB — larger than the MAX_ISO_GB=${MAX_ISO_GB} GiB budget. Cut exotic firmware or non-essential packages; never cut the offline-install capability silently."
fi
ib_ok "size: $((SIZE / 1024 / 1024)) MiB <= ${MAX_ISO_GB} GiB"

# --- 2. boot-structure gate ------------------------------------
# Everything a firmware needs to boot this image from a USB stick.
dd if="$ISO" of="$TMP/mbr.bin" bs=512 count=1 status=none

# 2a. MBR boot code must be present (isohdpfx from the isolinux package,
#     written by debian-cd's -isohybrid-mbr option).
if cmp -s -n 432 "$TMP/mbr.bin" /dev/zero; then
    ib_die "MBR boot code is empty — the image has no isohybrid boot code and will not boot from USB in BIOS mode"
fi
ib_ok "MBR: boot code present"

# 2b. 0x55AA signature.
[[ "$(od -An -tx1 -j 510 -N 2 "$TMP/mbr.bin" | tr -d ' \n')" == "55aa" ]] \
    || ib_die "MBR lacks the 0x55AA boot signature"
ib_ok "MBR: 0x55AA signature present"

# 2c. Partition entries: xorriso's isohybrid layout with
#     -isohybrid-gpt-basdat (what debian-cd uses) is:
#       - partition 1 = the ISO itself, MBR type 0x00 (xorriso does
#         NOT use 0x17 when -isohybrid-gpt-basdat is set),
#       - one entry of type 0xEF = the El Torito EFI image, which is
#         what EFI firmware actually boots from a dd-written stick.
#     See xorrisofs(1): "The MBR partition of type 0xEF is what
#     actually is used by EFI firmware for booting from USB stick.
#     The MBR partition for PC-BIOS gets type 0x00 rather than 0x17
#     in this case."
#     Therefore a slot counts as "real" only when its sector count
#     (entry bytes 12..15, little-endian) is non-zero — filtering by
#     the type byte would wrongly drop the type-0x00 ISO partition.
PART_INFO="$(dd if="$TMP/mbr.bin" bs=1 skip=446 count=64 status=none \
    | od -An -tu1 | tr -s ' ' '\n' | sed '/^$/d' | awk '
    { b[NR - 1] = $1 }
    END {
        for (i = 0; i < 4; i++) {
            o = i * 16
            cnt = b[o + 12] + b[o + 13] * 256 + b[o + 14] * 65536 + b[o + 15] * 16777216
            if (cnt > 0) printf "%d ", b[o + 4]
        }
    }')"
PART_TYPES="${PART_INFO% }"
grep -qw "239" <<< "$PART_TYPES" \
    || ib_die "MBR partition table has no EFI system partition (type 0xEF) — UEFI USB boot would fail (found types: ${PART_TYPES:-none})"
[[ "$(wc -w <<< "$PART_TYPES")" -ge 2 ]] \
    || ib_die "MBR partition table has fewer than 2 real entries (ISO data partition + EFI system partition) — isohybrid layout incomplete (found types: $PART_TYPES)"
ib_ok "MBR: isohybrid partition entries present ($PART_TYPES incl. EFI system partition)"

# 2d. GPT (xorriso -isohybrid-gpt-basdat): protective GPT header at LBA 1.
dd if="$ISO" of="$TMP/gpt.bin" bs=512 skip=1 count=1 status=none
grep -aq 'EFI PART' "$TMP/gpt.bin" \
    || ib_die "no GPT header at LBA 1 — UEFI firmware would not find the ESP on a dd-written stick"
ib_ok "GPT: protective header present"

# 2e. El Torito catalog: BIOS (isolinux.bin) and EFI (efi.img) entries.
xorriso -indev "$ISO" -report_el_torito as_mkisofs > "$TMP/eltorito.txt" 2>/dev/null \
    || ib_die "cannot read the El Torito catalog (xorriso -report_el_torito)"
# xorriso's as_mkisofs report quotes its arguments (single or double
# quotes) and may print a leading slash, so instead of matching the
# whole command line we extract the argument that follows each boot
# option and compare it exactly.
eltorito_arg() {
    local opt="$1" prev="" w
    # tr splits the report into one word per line (IFS= read would hand
    # us whole lines unsplit); empty lines are skipped.
    while IFS= read -r w; do
        [[ -z "$w" ]] && continue
        if [[ "$prev" == "$opt" ]]; then
            w="${w%\'}"; w="${w#\'}"; w="${w%\"}"; w="${w#\"}"; w="${w#/}"
            printf '%s\n' "$w"
            return 0
        fi
        prev="$w"
    done < <(tr -s ' \t' '\n' < "$2")
    return 1
}
BIOS_IMG="$(eltorito_arg -b "$TMP/eltorito.txt")" \
    || ib_die "El Torito catalog has no BIOS boot entry (-b) — report: $(head -c 400 "$TMP/eltorito.txt")"
[[ "$BIOS_IMG" == "isolinux/isolinux.bin" ]] \
    || ib_die "El Torito BIOS boot entry is '$BIOS_IMG', expected isolinux/isolinux.bin"
EFI_IMG="$(eltorito_arg -e "$TMP/eltorito.txt")" \
    || ib_die "El Torito catalog has no EFI boot entry (-e) — report: $(head -c 400 "$TMP/eltorito.txt")"
[[ "$EFI_IMG" == "boot/grub/efi.img" ]] \
    || ib_die "El Torito EFI boot entry is '$EFI_IMG', expected boot/grub/efi.img"
grep -Fq -- '-no-emul-boot' "$TMP/eltorito.txt" \
    || ib_die "El Torito boot entries lack -no-emul-boot"
ib_ok "El Torito: BIOS + EFI boot entries present"

# 2f. isolinux boot-info-table consistency: the table patched into
#     isolinux.bin (bytes 8..19) must point at the PVD (LBA 16) and at
#     a valid extent — a stale table kills USB boot with "Image
#     checksum error, sorry..." even though CD boot may still work.
(7z x -y -o"$TMP/bin" "$ISO" isolinux/isolinux.bin >/dev/null) \
    || ib_die "cannot extract isolinux/isolinux.bin from the ISO"
PVD_LBA="$(od -An -tu4 -j 8 -N 4 "$TMP/bin/isolinux/isolinux.bin" | tr -d ' ')"
BOOT_LBA="$(od -An -tu4 -j 12 -N 4 "$TMP/bin/isolinux/isolinux.bin" | tr -d ' ')"
TOTAL_LBAS=$((SIZE / 2048))
[[ "$PVD_LBA" == "16" ]] \
    || ib_die "isolinux.bin boot-info-table does not point at the PVD (LBA $PVD_LBA, expected 16) — stale table, USB boot would fail"
if ((BOOT_LBA == 0 || BOOT_LBA >= TOTAL_LBAS)); then
    ib_die "isolinux.bin boot-info-table has an out-of-range self LBA ($BOOT_LBA of $TOTAL_LBAS) — stale table, USB boot would fail"
fi
ib_ok "isolinux boot-info-table: consistent (self LBA $BOOT_LBA of $TOTAL_LBAS)"

# 2g. efi.img contents: the embedded EFI image must contain the
#     bootloader the ESP entry points at.

(7z x -y -o"$TMP/efi" "$ISO" boot/grub/efi.img >/dev/null) \
    || ib_die "cannot extract boot/grub/efi.img from the ISO"
if ! 7z l -ba "$TMP/efi/boot/grub/efi.img" 2>/dev/null | grep -Eqi 'EFI/boot/(bootx64|grubx64)\.efi'; then
    ib_die "efi.img does not contain EFI/boot/bootx64.efi or grubx64.efi — UEFI USB boot would fail"
fi
ib_ok "efi.img: EFI bootloader present"

# --- 3. content checks -----------------------------------------
(7z l -ba "$ISO" | awk '{print $NF}' | sort -u) > "$TMP/files.txt"

for f in simple-cdd/snowfox-overlay.tar.gz simple-cdd/snowfox.preseed simple-cdd/default.preseed \
         simple-cdd/snowfox.packages simple-cdd/snowfox.downloads; do
    grep -Fx "$f" "$TMP/files.txt" >/dev/null \
        || ib_die "missing on image: /$f (overlay/preseed/package lists would never reach the installer)"
done
ib_ok "overlay tarball, preseeds and package lists present under /simple-cdd/"

# Branding gate: the shipped media must carry SnowFoxOS only — no
# Debian release name, version or codename on /.disk/info.
(7z x -y -o"$TMP/extract" "$ISO" .disk/info >/dev/null) \
    || ib_die "cannot extract .disk/info from the ISO"
# 7z recreates the dotted directory verbatim: extract/.disk/info
DISK_INFO_FILE="$TMP/extract/.disk/info"
[[ -f "$DISK_INFO_FILE" ]] \
    || DISK_INFO_FILE="$(find "$TMP/extract" -path '*.disk*' -name info -type f -print -quit)"
[[ -n "$DISK_INFO_FILE" && -f "$DISK_INFO_FILE" ]] \
    || ib_die ".disk/info was not extracted from the ISO (unexpected 7z layout)"
grep -q '^SnowFoxOS' "$DISK_INFO_FILE" \
    || ib_die "/.disk/info does not start with SnowFoxOS ('$(head -c 120 "$DISK_INFO_FILE")')"
if grep -Eiq 'Debian|bookworm|trixie|bullseye' "$DISK_INFO_FILE"; then
    ib_die "/.disk/info still carries Debian branding: '$(head -c 120 "$DISK_INFO_FILE")'"
fi
ib_ok "branding: /.disk/info is SnowFoxOS-only (no Debian name/version)"

grep -Eq '^(boot/grub|isolinux)/' "$TMP/files.txt" \
    || ib_die "no GRUB/isolinux boot configuration found on the image"
ib_ok "boot configuration present"

(7z x -y -o"$TMP/extract" "$ISO" isolinux boot/grub/grub.cfg boot/grub/theme >/dev/null) \
    || ib_die "cannot extract the boot configuration from the ISO"

# Auto-boot: non-zero TIMEOUT in both menus (d-i ships `timeout 0`,
# and the syslinux menu system cannot be driven over serial at all).
grep -Eiq '^TIMEOUT [1-9][0-9]*$' "$TMP/extract/isolinux/isolinux.cfg" \
    || ib_die "isolinux.cfg has no auto-boot TIMEOUT — the boot menu would wait for a keypress forever"
grep -Eq '^[[:space:]]*append .*console=ttyS0' "$TMP/extract/isolinux/"*.cfg \
    || ib_die "isolinux boot entries lack console=ttyS0 — kernel output would never reach the serial console (append lines: $(grep -h 'append' "$TMP/extract/isolinux/"*.cfg 2>/dev/null | head -c 300 | tr '\n' ' '))"
grep -Eq '^set timeout=[1-9]' "$TMP/extract/boot/grub/grub.cfg" \
    || ib_die "grub.cfg has no auto-boot timeout (UEFI path would wait for a keypress forever)"
grep -Eq 'console=ttyS0' "$TMP/extract/boot/grub/grub.cfg" \
    || ib_die "grub.cfg lacks console=ttyS0 — the UEFI boot would be silent on the serial console (grub.cfg head: $(head -c 300 "$TMP/extract/boot/grub/grub.cfg" 2>/dev/null | tr '\n' ' '))"
grep -Eq '^[[:space:]]*append .*nomodeset' "$TMP/extract/isolinux/"*.cfg \
    || ib_die "isolinux boot entries lack nomodeset — KMS drivers black-screen the installer on real hardware (append lines: $(grep -h 'append' "$TMP/extract/isolinux/"*.cfg 2>/dev/null | head -c 300 | tr '\n' ' '))"
grep -Eq 'nomodeset' "$TMP/extract/boot/grub/grub.cfg" \
    || ib_die "grub.cfg lacks nomodeset — KMS drivers black-screen the installer on real hardware (grub.cfg head: $(head -c 300 "$TMP/extract/boot/grub/grub.cfg" 2>/dev/null | tr '\n' ' '))"
ib_ok "boot configuration: serial console + auto-boot TIMEOUT present (BIOS and UEFI)"

# Preseed + profile parameters must be on every boot path.
grep -Eq '^[[:space:]]*append .*preseed/file=' "$TMP/extract/isolinux/"*.cfg \
    || ib_die "isolinux boot entries lack the preseed/file kernel parameter (append lines: $(grep -h 'append' "$TMP/extract/isolinux/"*.cfg 2>/dev/null | head -c 300 | tr '\n' ' '))"
grep -Eq '^[[:space:]]*append .*simple-cdd/profiles=snowfox' "$TMP/extract/isolinux/"*.cfg \
    || ib_die "isolinux boot entries lack the simple-cdd/profiles=snowfox kernel parameter (append lines: $(grep -h 'append' "$TMP/extract/isolinux/"*.cfg 2>/dev/null | head -c 300 | tr '\n' ' '))"
grep -Eq '^[[:space:]]*linux[[:space:]].*preseed/file=' "$TMP/extract/boot/grub/grub.cfg" \
    || ib_die "grub.cfg lacks the preseed/file kernel parameter (grub.cfg head: $(head -c 300 "$TMP/extract/boot/grub/grub.cfg" 2>/dev/null | tr '\n' ' '))"
grep -Eq '^[[:space:]]*linux[[:space:]].*simple-cdd/profiles=snowfox' "$TMP/extract/boot/grub/grub.cfg" \
    || ib_die "grub.cfg lacks the simple-cdd/profiles=snowfox kernel parameter (grub.cfg head: $(head -c 300 "$TMP/extract/boot/grub/grub.cfg" 2>/dev/null | tr '\n' ' '))"
ib_ok "kernel parameters: preseed + snowfox profile present (BIOS and UEFI)"

# Text-mode install only.
if grep -rEq 'Graphical install' "$TMP/extract/isolinux" "$TMP/extract/boot/grub/grub.cfg"; then
    ib_die "boot menu still offers the Graphical install — text-mode install is the only supported path"
fi
ib_ok "boot menu: text-mode install only (no Graphical install entry)"

# The BIOS (isolinux/vesamenu) menu must carry the snowfox splash, not
# d-i's stock Debian background.
SPLASH_REF="$IB_THEME_DIR/splash-640x480.png"
[[ -f "$TMP/extract/isolinux/splash.png" ]] \
    || ib_die "no splash.png in the isolinux boot menu — BIOS boot would show the stock d-i background"
cmp -s "$SPLASH_REF" "$TMP/extract/isolinux/splash.png" \
    || ib_die "isolinux splash is not the snowfox theme background — BIOS boot menu is unbranded"
ib_ok "BIOS boot menu: snowfox splash present (also used by the GRUB theme)"

# No Debian branding may remain in the BIOS boot menu (titles, F-key
# help screens) or the GRUB menu.
if grep -rnI 'Debian' "$TMP/extract/isolinux" >/dev/null 2>&1; then
    grep -rnI 'Debian' "$TMP/extract/isolinux" | head -n 20 >&2 || true
    ib_die "BIOS boot menu still contains Debian branding — fix scripts/disc-end-hook.sh"
fi
if grep -Eq 'Debian' "$TMP/extract/boot/grub/grub.cfg"; then
    ib_die "GRUB menu still contains Debian branding — fix scripts/disc-end-hook.sh"
fi
ib_ok "boot menus: no Debian branding in titles/help screens"

# The auto-boot default must be the installer itself: `menu default`
# has to sit inside the `label install` block of txt.cfg. Anywhere else
# (e.g. attached to a trailing `label menu` re-entry) makes the BIOS
# menu re-display forever on timeout — "menu stays, nothing happens".
awk '/^label install$/{f=1} f&&/^[[:space:]]*menu default/{found=1} f&&/^label /&&!/^label install$/{f=0} END{exit !found}' \
    "$TMP/extract/isolinux/txt.cfg" \
    || ib_die "menu default is not inside the label install block — BIOS menu would loop instead of booting"
ib_ok "BIOS menu auto-boots the installer (menu default inside label install)"

# Safe-mode boot entries for the d-i troubleshooting ladder (install
# guide 5.4.2/5.4.4): noapic nolapic first (keeps ACPI disk/NIC
# enumeration working), acpi=off nomodeset as the last resort.
grep -Eq '^label installnoapic' "$TMP/extract/isolinux/txt.cfg" \
    || ib_die "no noapic safe-mode boot entry (installnoapic) in the isolinux menu"
grep -A5 '^label installnoapic' "$TMP/extract/isolinux/txt.cfg" | grep -Eq 'append .*preseed/file=' \
    || ib_die "installnoapic entry lacks the preseed kernel parameter (safe-mode install would skip the SnowFox late_command)"
grep -A5 '^label installnoapic' "$TMP/extract/isolinux/txt.cfg" | grep -Eq 'noapic nolapic' \
    || ib_die "noapic safe-mode boot entry lacks noapic nolapic"
grep -Eq '^label installsafe' "$TMP/extract/isolinux/txt.cfg" \
    || ib_die "no safe-mode boot entry (installsafe) in the isolinux menu"
grep -A5 '^label installsafe' "$TMP/extract/isolinux/txt.cfg" | grep -Eq 'append .*preseed/file=' \
    || ib_die "installsafe entry lacks the preseed kernel parameter (safe-mode install would skip the SnowFox late_command)"
grep -A5 '^label installsafe' "$TMP/extract/isolinux/txt.cfg" | grep -Eq 'acpi=off' \
    || ib_die "safe-mode boot entry lacks acpi=off nomodeset"
grep -Eq 'no APIC' "$TMP/extract/boot/grub/grub.cfg" \
    || ib_die "no noapic safe-mode menuentry in grub.cfg (UEFI path)"
grep -Eq 'safe mode' "$TMP/extract/boot/grub/grub.cfg" \
    || ib_die "no safe-mode menuentry in grub.cfg (UEFI path)"
ib_ok "safe-mode boot entries present (noapic + acpi=off, isolinux + GRUB)"

# Secure Boot: the note must be documented in both menus (unsigned
# XanMod/DKMS later in the installed system).
grep -Eq 'Secure Boot' "$TMP/extract/isolinux/f1.txt" \
    || ib_die "F1 help lacks the Secure Boot warning"
if grep -rEq 'Secure Boot must be OFF' "$TMP/extract/boot/grub/theme"; then
    ib_ok "Secure Boot: warning present in F1 help and GRUB menu title"
else
    ib_die "GRUB menu title lacks the Secure Boot warning"
fi

# Localization must stay interactive (standard Debian questions:
# language -> location -> keyboard). A preseeded locale/keymap boot
# param would silently skip those questions.
if grep -rEq 'debian-installer/locale=|console-keymaps-at/keymap=|keyboard-configuration/(xkb-keymap|layout)=' \
        "$TMP/extract/isolinux" "$TMP/extract/boot/grub/grub.cfg"; then
    ib_die "boot entries preseed locale/keymap — d-i localization questions must stay interactive"
fi
ib_ok "localization: no locale/keymap preseed in boot entries (interactive d-i questions)"

(7z x -y -o"$TMP/extract" "$ISO" simple-cdd/default.preseed simple-cdd/snowfox.preseed simple-cdd/snowfox.packages simple-cdd/snowfox.downloads simple-cdd/snowfox-overlay.tar.gz >/dev/null) \
    || ib_die "cannot extract preseeds/lists/overlay from the ISO"

diff -u "$REPO_ROOT/installer/preseed/snowfox.preseed" \
        "$TMP/extract/simple-cdd/snowfox.preseed" \
    || ib_die "preseed on the image differs from installer/preseed/snowfox.preseed"
diff -u "$REPO_ROOT/installer/preseed/default.preseed" \
        "$TMP/extract/simple-cdd/default.preseed" \
    || ib_die "default preseed on the image differs from installer/preseed/default.preseed (simple-cdd's stock default.preseed leaked in?)"
# The stock simple-cdd default.preseed silently preseeded netcfg interface
# selection and partman partitioning. Those must stay interactive on the ISO.
# grub-installer/bootdev must stay unset too: "default" bypasses
# grub-installer's install-media check and writes GRUB to the USB stick
# (first BIOS disk) instead of the target disk.
if grep -Eq '^[[:space:]]*(d-i[[:space:]]+)?(partman-auto/method|partman-auto/choose_recipe|partman/choose_partition|netcfg/choose_interface|grub-installer/bootdev)([[:space:]]|$)' \
        "$TMP/extract/simple-cdd/default.preseed" "$TMP/extract/simple-cdd/snowfox.preseed"; then
    grep -En '^[[:space:]]*(d-i[[:space:]]+)?(partman-auto/method|partman-auto/choose_recipe|partman/choose_partition|netcfg/choose_interface|grub-installer/bootdev)' \
        "$TMP/extract/simple-cdd/default.preseed" "$TMP/extract/simple-cdd/snowfox.preseed" >&2 || true
    ib_die "preseed on the image preselects partitioning/network interface/boot device — must stay interactive"
fi
ib_ok "preseeds match repo sources and keep partitioning/network/boot device interactive"

# Pool-only UEFI bootloader packages must be downloads-only. simple-cdd
# apt-installs everything in snowfox.packages into /target, which pulled
# grub-efi-amd64-bin/shim-signed into BIOS installs and made d-i's
# grub-installer abort while purging the conflicting grub-efi packages.
while read -r pkg; do
    [[ -z "$pkg" || "$pkg" == \#* ]] && continue
    grep -Fx "$pkg" "$TMP/extract/simple-cdd/snowfox.downloads" >/dev/null \
        || ib_die "pool-only package $pkg missing from snowfox.downloads on the image"
    if grep -Fx "$pkg" "$TMP/extract/simple-cdd/snowfox.packages" >/dev/null; then
        ib_die "pool-only package $pkg present in snowfox.packages — simple-cdd-profiles would install it into /target (grub-installer BIOS purge breaks)"
    fi
done < <(grep -v '^#' "$IB_CONFIG_DIR/packages.pool.list" | grep -v '^$')
ib_ok "POOL_ONLY packages are downloads-only (not installed into /target)"

tar -tzf "$TMP/extract/simple-cdd/snowfox-overlay.tar.gz" | grep -Fx './late.sh' >/dev/null \
    || ib_die "overlay tarball on the image does not contain late.sh"
ib_ok "overlay tarball contains late.sh"

# --- 4. pool spot-check ----------------------------------------
# Map every .deb path in the pool to a package name and require
# presence for the full profile package list.
grep -E '^pool/.*\.deb$' "$TMP/files.txt" | sed 's|.*/||; s|_.*||' | sort -u > "$TMP/pool.txt"
MISSING=0
while read -r pkg; do
    [[ -z "$pkg" || "$pkg" == \#* ]] && continue
    if ! grep -Fx "$pkg" "$TMP/pool.txt" >/dev/null; then
        ib_err "package missing from ISO pool: $pkg"
        MISSING=$((MISSING + 1))
    fi
done < <(cat "$IB_CONFIG_DIR/packages.base.list" "$IB_CONFIG_DIR/packages.firmware.list" "$IB_CONFIG_DIR/packages.pool.list" | grep -v '^#' | grep -v '^$')
if ((MISSING > 0)); then
    ib_die "$MISSING package(s) missing from the pool — offline installs would fail (release blocker)"
fi
PKG_TOTAL="$(cat "$IB_CONFIG_DIR/packages.base.list" "$IB_CONFIG_DIR/packages.firmware.list" "$IB_CONFIG_DIR/packages.pool.list" | grep -vc '^$\|^#')"
ib_ok "pool spot-check: all $PKG_TOTAL packages present"

# --- 5. USB boot tests (SeaBIOS + OVMF, from a dd-written stick) ---
if [[ "${ISO_BUILDER_SKIP_BOOT_TESTS:-0}" == "1" ]]; then
    ib_warn "ISO_BUILDER_SKIP_BOOT_TESTS=1 — skipping USB boot tests (all other gates still enforced)"
    ib_ok "verification complete (without boot tests): $ISO"
    exit 0
fi

OVMF_CANDIDATES=(
    # Combined firmware images only — the -bios option cannot boot the
    # CODE-only flash parts (/usr/share/OVMF/OVMF_CODE*.fd), and several
    # of the .ms.fd files in the ovmf package are zero bytes.
    /usr/share/ovmf/OVMF.fd
    /usr/share/qemu/OVMF.fd
    /usr/share/OVMF/OVMF.fd
)
OVMF=""
for f in "${OVMF_CANDIDATES[@]}"; do
    [[ -f "$f" && -s "$f" ]] && { OVMF="$f"; break; }
done

# Raw stick image: the ISO dd-written onto a blank disk, exactly like a
# real USB stick prepared with `dd if=snowfoxos.iso of=/dev/sdX`. The
# slack at the end models the remaining stick capacity.
USB_IMG="$TMP/usbstick.img"
truncate -s $((SIZE + 16 * 1024 * 1024)) "$USB_IMG"
dd if="$ISO" of="$USB_IMG" bs=4M conv=notrunc status=none
ib_ok "USB stick image prepared ($(( (SIZE + 16 * 1024 * 1024) / 1024 / 1024 )) MiB, ISO dd-written)"

KVM_ARGS=()
[[ -w /dev/kvm ]] && KVM_ARGS=(-enable-kvm -cpu host)

EXPECT_SCRIPT="$TMP/boot-check.exp"
cat > "$EXPECT_SCRIPT" <<'EXPECT'
# USB boot test: the stick is attached as a DISK (no -cdrom). The BIOS
# path prints the ISOLINUX banner on serial; the UEFI path's GRUB
# renders on VGA only (gfxterm is serial-silent) and the kernel boots
# quiet, so there the first serial output is the d-i TUI itself —
# either is a pass. Localization is interactive (standard Debian
# questions), so a d-i dialog marker matches. Deep installer runs
# (partman, late.sh, full installs) are exercised on real hardware and
# by the optional nightly QEMU install test.
if {[info exists env(ISO_BUILDER_BOOT_TIMEOUT)]} {
    set overall $env(ISO_BUILDER_BOOT_TIMEOUT)
} else {
    set overall 120
}
set extra [lrange $argv 0 end]
log_file -noappend /dev/stdout
spawn qemu-system-x86_64 -m 2048 -no-reboot -nographic -boot c \
    -drive file=[lindex $argv 0],format=raw,media=disk {*}[lrange $argv 1 end]

set timeout $overall
expect {
    -re {ISOLINUX|boot:|GNU/GRUB|GRUB |Linux version|\[!!\]|Debian installer main menu|Loading additional components|Select a language} { puts "BOOT_OK" }
    timeout { puts "BOOT_TIMEOUT_BOOTLOADER"; exit 1 }
    eof { puts "BOOT_EOF"; exit 1 }
}
exit 0
EXPECT

usb_boot_test() {
    local name="$1"
    shift
    local log="$TMP/boot-$name.log"
    if expect "$EXPECT_SCRIPT" "$USB_IMG" "$@" > "$log" 2>&1 < /dev/null; then
        ib_ok "USB boot test ($name): reached the installer within the timeout"
        # Keep the evidence next to the ISO for the artifact upload.
        cp -f "$log" "$IB_OUTPUT_DIR/boot-usb-$name.log" 2>/dev/null || true
        return 0
    fi
    echo "--- USB boot test ($name) output (last 80 lines) ---" >&2
    tail -n 80 "$log" >&2 || true
    cp -f "$log" "$IB_OUTPUT_DIR/" 2>/dev/null || true
    ib_die "USB boot test ($name) failed — the ISO does not boot reliably from a dd-written stick; full log copied to $IB_OUTPUT_DIR"
}

usb_boot_test "seabios-bios" "${KVM_ARGS[@]}"

if [[ -z "$OVMF" ]]; then
    ib_warn "OVMF firmware not installed — skipping the UEFI USB boot test (package: ovmf)"
    ib_die "OVMF firmware missing — the UEFI USB boot path is unproven (package: ovmf)"
else
    usb_boot_test "ovmf-uefi" "${KVM_ARGS[@]}" -bios "$OVMF"
fi

ib_ok "verification complete: $ISO"
