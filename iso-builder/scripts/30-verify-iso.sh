#!/usr/bin/env bash
# ============================================================
#  SnowFoxOS ISO builder — ISO verification (step 30)
#  1. size ≤ MAX_ISO_GB (FAT32-stick compatibility)
#  2. preseed on the image matches installer/preseed/snowfox.preseed
#  3. overlay tarball reachable at /simple-cdd/ (late_command source)
#  4. pool spot-check: every profile package has a .deb in the pool
#     (no-recommends closure — a miss here is a release blocker)
#  5. boot smoke test: SeaBIOS *and* OVMF reach the installer kernel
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
    /usr/share/OVMF/OVMF_CODE_4M.fd
    /usr/share/OVMF/OVMF_CODE.fd
    /usr/share/ovmf/OVMF.fd
)
OVMF=""
for f in "${OVMF_CANDIDATES[@]}"; do
    [[ -f "$f" ]] && { OVMF="$f"; break; }
done

EXPECT_SCRIPT="$TMP/boot-check.exp"
KVM_ARGS=()
[[ -w /dev/kvm ]] && KVM_ARGS=(-enable-kvm -cpu host)

cat > "$EXPECT_SCRIPT" <<'EXPECT'
# Overall budget (emulated runs without KVM boot far slower than a
# real machine, hence the CI override):
if {[info exists env(ISO_BUILDER_BOOT_TIMEOUT)]} {
    set overall $env(ISO_BUILDER_BOOT_TIMEOUT)
} else {
    set overall 420
}
set iso [lindex $argv 0]
set log [lindex $argv 1]
set shot [lindex $argv 2]
set extra [lrange $argv 3 end]
log_file -noappend $log
spawn qemu-system-x86_64 -m 2048 -no-reboot -nographic \
    -monitor tcp:127.0.0.1:4444,server,nowait \
    -cdrom $iso -boot d {*}$extra

# Phase 1: the bootloader must reach its prompt/menu.
set timeout $overall
expect {
    -re "ISOLINUX|boot:|GNU/GRUB|GRUB " { }
    timeout { puts "BOOT_TIMEOUT_BOOTLOADER"; exit 1 }
    eof { puts "BOOT_EOF"; exit 1 }
}

# Phase 2: the debian-installer boot menu (vesamenu) is part of the
# syslinux advanced menu system, which does not support the serial
# console at all (see syslinux wiki) — it renders on VGA only and
# reads only the PS/2 keyboard. The image auto-boots via BOOT_TIMEOUT,
# so no input is normally needed; as a fallback, Enter still goes
# through the QEMU monitor as real keyboard input until the kernel
# starts (later Enter presses are harmless kernel-console input).
set deadline [expr {[clock seconds] + $overall}]
set timeout 5
while {[clock seconds] < $deadline} {
    if {[catch {set mon [socket 127.0.0.1 4444]} err]} {
        send_log "\n[monitor] connect failed: $err\n"
    } else {
        fconfigure $mon -blocking 0
        after 300
        send_log "\n[monitor] greeting: [string map {\n { } \r { }} [read $mon]]\n"
        puts $mon "sendkey kp_enter"
        flush $mon
        after 300
        send_log "\n[monitor] reply: [string map {\n { } \r { }} [read $mon]]\n"
        close $mon
    }
    expect {
        -re "Loading /|Loading Linux|Linux version" { puts "BOOT_OK"; exit 0 }
        timeout { }
        eof { puts "BOOT_EOF"; exit 1 }
    }
}
puts "BOOT_TIMEOUT_KERNEL"
if {![catch {set mon [socket 127.0.0.1 4444]} err]} {
    fconfigure $mon -blocking 0
    after 300
    read $mon
    puts $mon "screendump $shot"
    flush $mon
    after 500
    read $mon
    close $mon
}
exit 1
EXPECT

if expect "$EXPECT_SCRIPT" "$ISO" "$TMP/boot-seabios.log" "$TMP/boot-seabios.ppm" "${KVM_ARGS[@]}" >/dev/null 2>&1; then
    ib_ok "SeaBIOS boot test passed"
else
    echo "--- SeaBIOS boot test output (last 80 lines) ---" >&2
    tail -n 80 "$TMP/boot-seabios.log" >&2 || true
    cp -f "$TMP/boot-seabios.log" "$TMP/boot-seabios.ppm" "$IB_OUTPUT_DIR/" 2>/dev/null || true
    ib_die "SeaBIOS boot test failed — full log and VGA screendump copied to $IB_OUTPUT_DIR"
fi

if [[ -z "$OVMF" ]]; then
    ib_warn "OVMF firmware not installed — skipping the UEFI boot test (package: ovmf)"
elif expect "$EXPECT_SCRIPT" "$ISO" "$TMP/boot-ovmf.log" "$TMP/boot-ovmf.ppm" "${KVM_ARGS[@]}" -bios "$OVMF" >/dev/null 2>&1; then
    ib_ok "OVMF (UEFI) boot test passed"
else
    echo "--- OVMF boot test output (last 80 lines) ---" >&2
    tail -n 80 "$TMP/boot-ovmf.log" >&2 || true
    cp -f "$TMP/boot-ovmf.log" "$TMP/boot-ovmf.ppm" "$IB_OUTPUT_DIR/" 2>/dev/null || true
    ib_die "OVMF (UEFI) boot test failed — full log and VGA screendump copied to $IB_OUTPUT_DIR"
fi

ib_ok "verification complete: $ISO"
