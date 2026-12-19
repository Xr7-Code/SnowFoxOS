#!/usr/bin/env bash
# ============================================================
#  SnowFoxOS v4 — QEMU install test for the built ISO
#  Copyright (c) 2026 Alexander Valentin Ludwig (Xr7-Code)
# ============================================================
#  Usage:
#    tests/qemu-install-test.sh --smoke
#    tests/qemu-install-test.sh --offline
#    tests/qemu-install-test.sh --online
#    tests/qemu-install-test.sh --offline --usb --iso <path> [--headless]
#    tests/qemu-install-test.sh --partman-probe [--iso <path>]
#
#  --smoke    automated boot check only (SeaBIOS + OVMF, headless)
#  --offline  full install without network (install.sh phases run
#             from the local pool; iso-gpu defers to firstboot)
#  --online   full install with user-mode networking
#  --partman-probe  drive MANUAL partitioning (SeaBIOS + OVMF, headless):
#             select the disk, create a partition table, verify the
#             overview returns. Does NOT write changes to disk — a
#             dedicated FRESH disk image is created for every run.
#
#  --usb      dd the ISO onto a raw disk image (exactly what a
#             user's USB stick looks like after
#             `dd if=snowfoxos.iso of=/dev/sdX`) and attach it as
#             a DISK in QEMU. This tests the real USB boot path
#             (isohybrid MBR / GPT+ESP), unlike the default
#             --cdrom mode which exercises only the El Torito
#             path. Works with --smoke, --offline and --online.
#
#  HEADLESS=1 drives d-i via tests/expect-install.exp over the
#  serial console (needs the ISO built with SERIAL_CONSOLE=true,
#  which iso-builder/config/build.conf defaults to).
#
#  Requires: qemu-system-x86_64, qemu-utils, expect, ovmf (smoke)
# ============================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
WORK_DIR="${WORK_DIR:-$REPO_ROOT/tests/.qemu}"
DISK_FILE="$WORK_DIR/snowfox-test.qcow2"
USB_FILE="$WORK_DIR/snowfox-stick.img"
DISK_SIZE="20G"
RAM="${RAM:-4096}"
CPUS="${CPUS:-2}"
LOG="$WORK_DIR/qemu-serial.log"

MODE=""
ISO=""
FIRMWARE=""
USB=false
while (($#)); do
    case "$1" in
        --smoke|--offline|--online|--partman-probe) MODE="${1#--}" ;;
        --usb) USB=true ;;
        --cdrom) USB=false ;;
        --iso) [[ -n "${2:-}" ]] || { echo "--iso needs a path" >&2; exit 1; }; ISO="$2"; shift ;;
        --iso=*) ISO="${1#*=}" ;;
        --seabios) FIRMWARE="seabios" ;;
        --ovmf) FIRMWARE="ovmf" ;;
        *) echo "usage: $0 --smoke|--offline|--online [--usb] [--iso <path>] [--seabios|--ovmf]" >&2; exit 1 ;;
    esac
    shift
done
[[ -n "$MODE" ]] || { echo "usage: $0 --smoke|--offline|--online|--partman-probe [--usb] [--iso <path>] [--seabios|--ovmf]" >&2; exit 1; }

# Default ISO: newest build from iso-builder/output
if [[ -z "$ISO" ]]; then
    ISO=""
    # Do not use /dev/null as the initial timestamp: writes to
    # /dev/null update its mtime, which can be newer than the ISO.
    while IFS= read -r f; do
        if [[ -z "$ISO" || "$f" -nt "$ISO" ]]; then
            ISO="$f"
        fi
    done < <(find "$REPO_ROOT/iso-builder/output" -maxdepth 1 -name 'snowfoxos-*.iso' -type f 2>/dev/null)
fi
[[ -n "$ISO" && -f "$ISO" ]] || {
    echo "no ISO found — build one first: bash iso-builder/build.sh" >&2
    exit 1
}
echo "=== SnowFoxOS v4 — QEMU install test ($MODE$( $USB && echo ', usb-stick' )) ==="
echo "ISO: $ISO"

mkdir -p "$WORK_DIR"

# --- USB stick image (dd-written raw disk) -----------------------
if $USB; then
    ISO_SIZE="$(stat -c %s "$ISO")"
    echo "→ preparing USB stick image ($(( (ISO_SIZE + 16 * 1024 * 1024) / 1024 / 1024 )) MiB, ISO dd-written)…"
    rm -f "$USB_FILE"
    truncate -s $((ISO_SIZE + 16 * 1024 * 1024)) "$USB_FILE"
    dd if="$ISO" of="$USB_FILE" bs=4M conv=notrunc status=none
fi

# --- disk (install modes) ---------------------------------------
if [[ "$MODE" != "smoke" ]]; then
    if [[ "$MODE" == "partman-probe" ]]; then
        # The probe confirms the "new empty partition table" dialog,
        # which writes a partition table to the disk. Each firmware
        # run therefore needs a FRESH, unpartitioned disk image —
        # never reuse the cached one or the disk from the first
        # firmware pass.
        PROBE_DISK_BASE="$WORK_DIR/snowfox-probe"
    elif [[ ! -f "$DISK_FILE" ]]; then
        echo "→ creating $DISK_SIZE qcow2 disk…"
        qemu-img create -f qcow2 "$DISK_FILE" "$DISK_SIZE"
    else
        echo "→ disk cached: $DISK_FILE (delete to start fresh)"
    fi
fi

# --- network mode -----------------------------------------------
case "$MODE" in
    offline)
        NET_ARGS=(-nic none)
        echo "→ OFFLINE mode: no network in guest"
        ;;
    online)
        NET_ARGS=(-nic "user,model=virtio-net-pci")
        echo "→ ONLINE mode: user-mode network in guest"
        ;;
    *)
        NET_ARGS=()
        ;;
esac

# --- firmware -----------------------------------------------------
# Combined firmware images only — the -bios option cannot boot the
# CODE-only flash parts (/usr/share/OVMF/OVMF_CODE*.fd), and several
# of the .ms.fd files in the ovmf package are zero bytes.
OVMF=""
for f in /usr/share/ovmf/OVMF.fd /usr/share/qemu/OVMF.fd /usr/share/OVMF/OVMF.fd; do
    [[ -f "$f" && -s "$f" ]] && { OVMF="$f"; break; }
done

FIRMWARE_ARGS=()
if [[ "$FIRMWARE" == "ovmf" ]]; then
    [[ -n "$OVMF" ]] || { echo "OVMF firmware not found (package: ovmf)" >&2; exit 1; }
    FIRMWARE_ARGS=(-bios "$OVMF")
    echo "→ firmware: OVMF ($OVMF)"
else
    echo "→ firmware: SeaBIOS (default)"
fi

KVM_ARGS=()
[[ -w /dev/kvm ]] && KVM_ARGS=(-enable-kvm -cpu host)

# --- boot media ---------------------------------------------------
# --usb (default for proving the real stick path): the dd-written raw
#       image attached as a DISK, booting from it (-boot c).
# default (--cdrom): the ISO attached as CD-ROM (-boot once=d) —
#       exercises only the El Torito path, NOT the USB path.
if $USB; then
    BOOT_MEDIA_ARGS=(-drive "file=$USB_FILE,format=raw,media=disk" -boot c)
else
    BOOT_MEDIA_ARGS=(-cdrom "$ISO" -boot once=d)
fi

# --- partman probe: manual partitioning round-trip ----------------
if [[ "$MODE" == "partman-probe" ]]; then
    for fw in seabios ovmf; do
        FW_ARGS=()
        [[ "$fw" == "ovmf" ]] && { [[ -n "$OVMF" ]] || { echo "skip: no OVMF installed" >&2; continue; }; FW_ARGS=(-bios "$OVMF"); }
        # Fresh unpartitioned disk for every firmware run.
        DISK_FILE="${PROBE_DISK_BASE}-${fw}.qcow2"
        rm -f "$DISK_FILE"
        echo "→ creating fresh $DISK_SIZE probe disk ($fw)…"
        qemu-img create -f qcow2 "$DISK_FILE" "$DISK_SIZE" >/dev/null
        LOG_FW="$WORK_DIR/partman-probe-$fw.log"
        echo "→ partman probe ($fw): manual partitioning round-trip on the serial console…"
        if expect "$SCRIPT_DIR/expect-install.exp" \
                --partman-probe "$LOG_FW" \
                -- qemu-system-x86_64 -m 2048 -no-reboot -nographic \
                    -drive "file=$DISK_FILE,format=qcow2,if=virtio" \
                    -cdrom "$ISO" -boot once=d \
                    "${FW_ARGS[@]}" "${KVM_ARGS[@]}"; then
            echo "→ partman probe ($fw): OK"
        else
            echo "→ partman probe ($fw): FAILED — log: $LOG_FW" >&2
            exit 1
        fi
    done
    echo "=== partman probe passed ==="
    exit 0
fi

# --- smoke: automated boot check ---------------------------------
if [[ "$MODE" == "smoke" ]]; then
    for fw in seabios ovmf; do
        FW_ARGS=()
        [[ "$fw" == "ovmf" ]] && { [[ -n "$OVMF" ]] || { echo "skip: no OVMF installed" >&2; continue; }; FW_ARGS=(-bios "$OVMF"); }
        LOG_FW="$WORK_DIR/boot-$fw$([[ $USB == true ]] && echo '-usb').log"
        MEDIA_LABEL="cdrom"
        $USB && MEDIA_LABEL="usb-stick"
        echo "→ boot test ($fw, $MEDIA_LABEL): waiting for the installer kernel on the serial console…"
        if expect "$SCRIPT_DIR/expect-install.exp" \
                --smoke "$LOG_FW" \
                -- qemu-system-x86_64 -m 2048 -no-reboot -nographic \
                    "${BOOT_MEDIA_ARGS[@]}" "${FW_ARGS[@]}" "${KVM_ARGS[@]}"; then
            echo "→ boot test ($fw, $MEDIA_LABEL): OK"
        else
            echo "→ boot test ($fw, $MEDIA_LABEL): FAILED — log: $LOG_FW" >&2
            exit 1
        fi
    done
    echo "=== smoke test passed ==="
    exit 0
fi

# --- full install -------------------------------------------------
QEMU_ARGS=(
    qemu-system-x86_64
    -m "$RAM" -smp "$CPUS"
    -drive "file=$DISK_FILE,format=qcow2,if=virtio"
    "${BOOT_MEDIA_ARGS[@]}"
    "${NET_ARGS[@]}"
    "${FIRMWARE_ARGS[@]}"
    "${KVM_ARGS[@]}"
)
# Headless (CI): no display at all. Without this, QEMU on a machine
# without a GUI stack falls back to VNC and the serial console is NOT
# attached to stdio — expect sees nothing and the run dies with
# BOOT_TIMEOUT ("module ui-ui-gtk not found / VNC server running").
if [[ "${HEADLESS:-0}" == "1" ]]; then
    QEMU_ARGS+=(-no-reboot -nographic)
fi

if [[ "${HEADLESS:-0}" == "1" ]]; then
    # Direct boot: extract the installer kernel+initrd from the ISO and
    # load them via -kernel/-initrd. This lets us preseed locale/keymap/
    # network via kernel params (the serial language list only offers
    # C/English, and keystrokes arriving while a dialog is still drawing
    # get lost — both made the interactive language step unreliable).
    # The dd-written stick stays attached as a disk: d-i finds the media
    # (pool + overlay) on it exactly like a real install. The isolinux/
    # GRUB boot paths themselves are proven by the verify step's USB
    # boot tests.
    echo "→ HEADLESS: extracting installer kernel/initrd for direct boot…"
    EXTRACT="$WORK_DIR/direct-boot"
    rm -rf "$EXTRACT"
    mkdir -p "$EXTRACT"
    (7z x -y -o"$EXTRACT" "$ISO" install.amd/vmlinuz install.amd/initrd.gz >/dev/null) \
        || { echo "cannot extract install.amd/{vmlinuz,initrd.gz} from $ISO" >&2; exit 1; }
    echo "→ HEADLESS: d-i driven by expect over the serial console…"
    INSTALL_RC=0
    expect "$SCRIPT_DIR/expect-install.exp" --install "$LOG" -- "${QEMU_ARGS[@]}" \
        -kernel "$EXTRACT/install.amd/vmlinuz" \
        -initrd "$EXTRACT/install.amd/initrd.gz" \
        -append "preseed/file=/cdrom/simple-cdd/default.preseed simple-cdd/profiles=snowfox nomodeset debian-installer/locale=en_US console-keymaps-at/keymap=us netcfg/enable=false console=ttyS0,115200" \
        || INSTALL_RC=$?
else
    echo "→ starting QEMU window (Ctrl+A X to quit); drive d-i manually:"
    echo "    language de · keyboard de · user snowfox · password test1234 ·"
    echo "    guided partitioning (the preseed handles everything else)"
    echo ""
    "${QEMU_ARGS[@]}" -vga qxl -display gtk
    INSTALL_RC=0
    echo ""
    echo "Manual verification after first boot:"
    echo "    i3 on TTY1 · snowfox st · resolvectl status (DoT) · sudo ufw status ·"
    echo "    offline: cat /var/lib/snowfox/firstboot-pending (must exist until first online boot)"
fi
exit "$INSTALL_RC"
