#!/usr/bin/env bash
# ============================================================
#  SnowFoxOS v4 — QEMU install test for the built ISO
#  Copyright (c) 2026 Alexander Valentin Ludwig (Xr7-Code)
# ============================================================
#  Usage:
#    tests/qemu-install-test.sh --smoke
#    tests/qemu-install-test.sh --offline
#    tests/qemu-install-test.sh --online
#    tests/qemu-install-test.sh --offline --iso <path> [--headless]
#
#  --smoke    automated boot check only (SeaBIOS + OVMF, headless)
#  --offline  full install without network (install.sh phases run
#             from the local pool; iso-gpu defers to firstboot)
#  --online   full install with user-mode networking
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
DISK_SIZE="20G"
RAM="${RAM:-4096}"
CPUS="${CPUS:-2}"
LOG="$WORK_DIR/qemu-serial.log"

MODE=""
ISO=""
FIRMWARE=""
while (($#)); do
    case "$1" in
        --smoke|--offline|--online) MODE="${1#--}" ;;
        --iso) [[ -n "${2:-}" ]] || { echo "--iso needs a path" >&2; exit 1; }; ISO="$2"; shift ;;
        --iso=*) ISO="${1#*=}" ;;
        --seabios) FIRMWARE="seabios" ;;
        --ovmf) FIRMWARE="ovmf" ;;
        *) echo "usage: $0 --smoke|--offline|--online [--iso <path>] [--seabios|--ovmf]" >&2; exit 1 ;;
    esac
    shift
done
[[ -n "$MODE" ]] || { echo "usage: $0 --smoke|--offline|--online [--iso <path>] [--seabios|--ovmf]" >&2; exit 1; }

# Default ISO: newest build from iso-builder/output
if [[ -z "$ISO" ]]; then
    ISO=""
    while IFS= read -r f; do
        [[ "$f" -nt "${ISO:-/dev/null}" ]] && ISO="$f"
    done < <(find "$REPO_ROOT/iso-builder/output" -maxdepth 1 -name 'snowfoxos-*.iso' -type f 2>/dev/null)
fi
[[ -n "$ISO" && -f "$ISO" ]] || {
    echo "no ISO found — build one first: ./iso-builder/build.sh" >&2
    exit 1
}
echo "=== SnowFoxOS v4 — QEMU install test ($MODE) ==="
echo "ISO: $ISO"

mkdir -p "$WORK_DIR"

# --- disk (install modes) ---------------------------------------
if [[ "$MODE" != "smoke" ]]; then
    if [[ ! -f "$DISK_FILE" ]]; then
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
OVMF=""
for f in /usr/share/OVMF/OVMF_CODE_4M.fd /usr/share/OVMF/OVMF_CODE.fd /usr/share/ovmf/OVMF.fd; do
    [[ -f "$f" ]] && { OVMF="$f"; break; }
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

# --- smoke: automated boot check ---------------------------------
if [[ "$MODE" == "smoke" ]]; then
    for fw in seabios ovmf; do
        FW_ARGS=()
        [[ "$fw" == "ovmf" ]] && { [[ -n "$OVMF" ]] || { echo "skip: no OVMF installed" >&2; continue; }; FW_ARGS=(-bios "$OVMF"); }
        LOG_FW="$WORK_DIR/boot-$fw.log"
        echo "→ boot test ($fw): waiting for the installer kernel on the serial console…"
        if expect "$SCRIPT_DIR/expect-install.exp" \
                --smoke "$LOG_FW" \
                -- qemu-system-x86_64 -m 2048 -no-reboot -nographic \
                    -cdrom "$ISO" -boot d "${FW_ARGS[@]}" "${KVM_ARGS[@]}"; then
            echo "→ boot test ($fw): OK"
        else
            echo "→ boot test ($fw): FAILED — log: $LOG_FW" >&2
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
    -cdrom "$ISO"
    -boot once=d
    "${NET_ARGS[@]}"
    "${FIRMWARE_ARGS[@]}"
    "${KVM_ARGS[@]}"
)

if [[ "${HEADLESS:-0}" == "1" ]]; then
    echo "→ HEADLESS: d-i driven by expect over the serial console…"
    INSTALL_RC=0
    expect "$SCRIPT_DIR/expect-install.exp" --install "$LOG" -- "${QEMU_ARGS[@]}" || INSTALL_RC=$?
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
