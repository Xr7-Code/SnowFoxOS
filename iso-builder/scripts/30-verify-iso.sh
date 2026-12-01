#!/usr/bin/env bash
# ============================================================
#  SnowFoxOS ISO builder — ISO verification (step 30)
#  1. size ≤ MAX_ISO_GB (FAT32-stick compatibility)
#  2. preseed on the image matches installer/preseed/snowfox.preseed
#  3. overlay tarball reachable at /simple-cdd/ (late_command source)
#  4. pool spot-check: every profile package has a .deb in the pool
#     (no-recommends closure — a miss here is a release blocker)
#  5. boot smoke test: SeaBIOS *and* OVMF reach the bootloader banner
#     (deep install testing — partman, locales, full installs — happens
#     on real hardware; see iso-builder/README.md)
# ============================================================

set -euo pipefail

IB_SCRIPTS="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
source "$IB_SCRIPTS/lib.sh"

ib_require_cmds 7z qemu-system-x86_64 expect

ISO="${1:-}"
if [[ -z "$ISO" ]]; then
    while IFS= read -r f; do
        [[ "$f" -nt "${ISO:-/dev/null}" ]] && ISO="$f"
    done < <(find "$IB_OUTPUT_DIR" -maxdepth 1 -name 'snowfoxos-*.iso' -type f 2>/dev/null)
fi
[[ -n "$ISO" && -f "$ISO" ]] || ib_die "no ISO to verify (pass a path: 30-verify-iso.sh <iso>)"
ib_info "verifying $ISO"

TMP="$(mktemp -d /tmp/snowfox-verify.XXXXXX)"
trap 'rm -rf "$TMP"' EXIT

# --- 1. size ---------------------------------------------------
MAX_BYTES=$((MAX_ISO_GB * 1024 * 1024 * 1024))
SIZE="$(stat -c %s "$ISO")"
if ((SIZE > MAX_BYTES)); then
    ib_die "ISO is $((SIZE / 1024 / 1024)) MiB — larger than MAX_ISO_GB=${MAX_ISO_GB} GiB"
fi
ib_ok "size: $((SIZE / 1024 / 1024)) MiB ≤ ${MAX_ISO_GB} GiB"

# --- 2. + 3. content checks ------------------------------------
(7z l -ba "$ISO" | awk '{print $NF}' | sort -u) > "$TMP/files.txt"

for f in simple-cdd/snowfox-overlay.tar.gz simple-cdd/snowfox.preseed; do
    grep -Fx "$f" "$TMP/files.txt" >/dev/null \
        || ib_die "missing on image: /$f (overlay/preseed would never reach the installer)"
done
ib_ok "overlay tarball and preseed present under /simple-cdd/"

grep -Eq '^(boot/grub|boot/isolinux|isolinux)/' "$TMP/files.txt" \
    || ib_die "no GRUB/isolinux boot configuration found on the image"
ib_ok "boot configuration present"

(7z x -y -o"$TMP/extract" "$ISO" 'isolinux' boot/grub/grub.cfg >/dev/null) \
    || ib_die "cannot extract the boot configuration from the ISO"

# The boot menu must auto-boot the default entry: d-i ships `timeout 0`
# (wait forever), and the syslinux advanced menu system cannot be driven
# over serial at all — an ISO without a TIMEOUT needs a keypress from a
# keyboard the boot test (and any headless machine) does not have.
grep -Eiq '^TIMEOUT [1-9][0-9]*$' "$TMP/extract/isolinux/isolinux.cfg" \
    || ib_die "isolinux.cfg has no auto-boot TIMEOUT — the boot menu would wait for a keypress forever"
grep -Eq '^[[:space:]]*append .*console=ttyS0' "$TMP/extract/isolinux/"*.cfg \
    || ib_die "isolinux boot entries lack console=ttyS0 — kernel output would never reach the serial console"
grep -Eq '^set timeout=[1-9]' "$TMP/extract/boot/grub/grub.cfg" \
    || ib_die "grub.cfg has no auto-boot timeout (UEFI path would wait for a keypress forever)"
grep -Eq 'console=ttyS0' "$TMP/extract/boot/grub/grub.cfg" \
    || ib_die "grub.cfg lacks console=ttyS0 — the UEFI boot would be silent on the serial console"
ib_ok "boot configuration: serial console + auto-boot TIMEOUT present (BIOS and UEFI)"

# The text-mode installer's TUI is the supported path — the boot menu
# must not offer the Graphical install (d-i defaults to it: gtk.cfg
# holds `menu default`, and the first grub menuentry is GRUB's default).
if grep -rEq 'Graphical install' "$TMP/extract/isolinux" "$TMP/extract/boot/grub/grub.cfg"; then
    ib_die "boot menu still offers the Graphical install — text-mode install is the only supported path"
fi
ib_ok "boot menu: text-mode install only (no Graphical install entry)"

# The BIOS (isolinux/vesamenu) menu must carry the snowfox splash, not
# d-i's stock Debian background.
(7z x -y -o"$TMP/extract" "$ISO" 'isolinux/splash.png' 'boot/isolinux/splash.png' >/dev/null 2>&1) \
    || true
SPLASH_REF="$REPO_ROOT/iso-builder/config/branding/snowfox-theme/splash-640x480.png"
SPLASH_ISO="$(find "$TMP/extract" -name splash.png -path '*isolinux*' -print -quit)"
[[ -n "$SPLASH_ISO" ]] \
    || ib_die "no splash.png in the isolinux boot menu — BIOS boot would show the stock d-i background"
cmp -s "$SPLASH_REF" "$SPLASH_ISO" \
    || ib_die "isolinux splash is not the snowfox theme background — BIOS boot menu is unbranded"
ib_ok "BIOS boot menu: snowfox splash present"

# No Debian branding may remain in the BIOS boot menu (titles, F-key
# help screens) or the GRUB menu. Kernel parameter names are lowercase
# and unaffected.
# -I skips binaries (syslinux modules, PNGs): vendor strings in their
# byte streams never render in the boot menu. Every TEXT file in the
# BIOS boot menu must be Debian-free.
if grep -rnI 'Debian' "$TMP/extract/isolinux" >/dev/null 2>&1; then
    grep -rnI 'Debian' "$TMP/extract/isolinux" | head -n 20 >&2 || true
    ib_die "BIOS boot menu still contains Debian branding — rebrand in branding.sh"
fi
if grep -Eq 'Debian' "$TMP/extract/boot/grub/grub.cfg"; then
    ib_die "GRUB menu still contains Debian branding — rebrand in branding.sh"
fi
ib_ok "boot menus: no Debian branding in titles/help screens"

# The auto-boot default must be the installer itself: `menu default`
# has to sit inside the `label install` block of txt.cfg. Anywhere else
# (e.g. attached to the trailing `label menu` re-entry) makes the BIOS
# menu re-display forever on timeout — "menu stays, nothing happens".
awk '/^label install$/{f=1} f&&/^[[:space:]]*menu default/{found=1} f&&/^label /&&!/^label install$/{f=0} END{exit !found}' \
    "$TMP/extract/isolinux/txt.cfg" \
    || ib_die "menu default is not inside the label install block — BIOS menu would loop instead of booting"
ib_ok "BIOS menu auto-boots the installer (menu default inside label install)"

# The GRUB theme must be ours only — a later `set theme=` line would
# override the snowfox theme and bring back the stock Debian background.
[[ "$(grep -c '^[[:space:]]*set theme=' "$TMP/extract/boot/grub/grub.cfg")" -eq 1 ]] \
    || ib_die "grub.cfg theme assignment is not unique — the d-i theme would override the snowfox theme"
grep -Eq '^[[:space:]]*set theme=/boot/grub/themes/snowfox/theme.txt' "$TMP/extract/boot/grub/grub.cfg" \
    || ib_die "grub.cfg does not reference the snowfox theme"
ib_ok "GRUB menu: snowfox theme is the only theme assignment"

# The safe-mode boot entry (acpi=off nomodeset) for boards with broken
# ACPI firmware — d-i install guide 5.4.2/5.4.4 workarounds.
grep -Eq '^label installsafe' "$TMP/extract/isolinux/txt.cfg" \
    || ib_die "no safe-mode boot entry (installsafe) in the isolinux menu"
grep -Eq 'acpi=off nomodeset' "$TMP/extract/isolinux/txt.cfg" \
    || ib_die "safe-mode boot entry lacks acpi=off nomodeset"
grep -Eq "safe mode" "$TMP/extract/boot/grub/grub.cfg" \
    || ib_die "no safe-mode menuentry in grub.cfg (UEFI path)"
ib_ok "safe-mode boot entry present (isolinux + GRUB)"

# Localization must stay interactive (standard Debian questions:
# language -> location -> keyboard). A preseeded locale/keymap boot
# param would silently skip those questions.
if grep -rEq 'debian-installer/locale=|console-keymaps-at/keymap=|keyboard-configuration/(xkb-keymap|layout)=' \
        "$TMP/extract/isolinux" "$TMP/extract/boot/grub/grub.cfg"; then
    ib_die "boot entries preseed locale/keymap — d-i localization questions must stay interactive"
fi
ib_ok "localization: no locale/keymap preseed in boot entries (interactive d-i questions)"

(7z x -y -o"$TMP/extract" "$ISO" simple-cdd/snowfox.preseed simple-cdd/snowfox-overlay.tar.gz >/dev/null) \
    || ib_die "cannot extract preseed/overlay from the ISO"

diff -u "$REPO_ROOT/installer/preseed/snowfox.preseed" \
        "$TMP/extract/simple-cdd/snowfox.preseed" \
    || ib_die "preseed on the image differs from installer/preseed/snowfox.preseed"
ib_ok "preseed matches the repo source"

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
done < <(cat "$IB_CONFIG_DIR/packages.base.list" "$IB_CONFIG_DIR/packages.firmware.list" | grep -v '^#' | grep -v '^$')
if ((MISSING > 0)); then
    ib_die "$MISSING package(s) missing from the pool — offline installs would fail (release blocker)"
fi
PKG_TOTAL="$(cat "$IB_CONFIG_DIR/packages.base.list" "$IB_CONFIG_DIR/packages.firmware.list" | grep -vc '^$\|^#')"
ib_ok "pool spot-check: all $PKG_TOTAL packages present"

# --- 5. boot smoke test ----------------------------------------
if [[ "${ISO_BUILDER_SKIP_BOOT_TESTS:-0}" == "1" ]]; then
    ib_warn "ISO_BUILDER_SKIP_BOOT_TESTS=1 — skipping boot smoke tests (size + pool checks still enforced)"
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

EXPECT_SCRIPT="$TMP/boot-check.exp"
KVM_ARGS=()
[[ -w /dev/kvm ]] && KVM_ARGS=(-enable-kvm -cpu host)

cat > "$EXPECT_SCRIPT" <<'EXPECT'
# Smoke test only: the boot must reach the installer on the serial
# console. The BIOS path prints the ISOLINUX banner on serial; the
# UEFI path's GRUB renders on VGA only (gfxterm is serial-silent) and
# the kernel boots quiet, so there the first serial output is the
# d-i TUI itself — either is a pass. Localization is interactive
# (standard Debian questions), so the first d-i dialog is
# "[!!] Select a language" — the [!!] dialog marker matches every
# d-i question dialog. Deep installer runs (partman, late.sh, full
# installs) are exercised on real hardware.
if {[info exists env(ISO_BUILDER_BOOT_TIMEOUT)]} {
    set overall $env(ISO_BUILDER_BOOT_TIMEOUT)
} else {
    set overall 120
}
set iso [lindex $argv 0]
set log [lindex $argv 1]
set extra [lrange $argv 2 end]
log_file -noappend $log
spawn qemu-system-x86_64 -m 2048 -no-reboot -nographic \
    -cdrom $iso -boot d {*}$extra

set timeout $overall
expect {
    -re {ISOLINUX|boot:|GNU/GRUB|GRUB |Linux version|\[!!\]|Debian installer main menu|Loading additional components|Select a language} { puts "BOOT_OK" }
    timeout { puts "BOOT_TIMEOUT_BOOTLOADER"; exit 1 }
    eof { puts "BOOT_EOF"; exit 1 }
}
exit 0
EXPECT

if expect "$EXPECT_SCRIPT" "$ISO" "$TMP/boot-seabios.log" "${KVM_ARGS[@]}" >/dev/null 2>&1; then
    ib_ok "SeaBIOS boot smoke test passed"
else
    echo "--- SeaBIOS boot smoke test output (last 80 lines) ---" >&2
    tail -n 80 "$TMP/boot-seabios.log" >&2 || true
    cp -f "$TMP/boot-seabios.log" "$IB_OUTPUT_DIR/" 2>/dev/null || true
    ib_die "SeaBIOS boot smoke test failed — full log copied to $IB_OUTPUT_DIR"
fi

if [[ -z "$OVMF" ]]; then
    ib_warn "OVMF firmware not installed — skipping the UEFI boot smoke test (package: ovmf)"
elif expect "$EXPECT_SCRIPT" "$ISO" "$TMP/boot-ovmf.log" "${KVM_ARGS[@]}" -bios "$OVMF" >/dev/null 2>&1; then
    ib_ok "OVMF (UEFI) boot smoke test passed"
else
    echo "--- OVMF boot smoke test output (last 80 lines) ---" >&2
    tail -n 80 "$TMP/boot-ovmf.log" >&2 || true
    cp -f "$TMP/boot-ovmf.log" "$IB_OUTPUT_DIR/" 2>/dev/null || true
    ib_die "OVMF (UEFI) boot smoke test failed — full log copied to $IB_OUTPUT_DIR"
fi

ib_ok "verification complete: $ISO"
