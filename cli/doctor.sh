#!/usr/bin/env bash
# ============================================================
#  SnowFoxOS v4 — CLI: doctor
#  Diagnostics (RAM, drivers, configs)
# ============================================================

if [[ -n "${_SNOWFOX_CLI_DOCTOR_LOADED:-}" ]]; then return 0 2>/dev/null || true; fi
_SNOWFOX_CLI_DOCTOR_LOADED=1

cmd_doctor() {
    case "${1:-}" in
        hw|hardware|laptop) _doctor_hardware; return 0 ;;
        "") ;;
        *) err "usage: snowfox doctor [hw]"; return "${SNOWFOX_EXIT_ERROR:-1}" ;;
    esac
    header "snowfox doctor"

    if [[ -r /proc/meminfo ]]; then
        local total avail
        total=$(awk '/MemTotal/ {print $2}' /proc/meminfo)
        avail=$(awk '/MemAvailable/ {print $2}' /proc/meminfo)
        row "Memory" "$(human_bytes $(( (total-avail) * 1024 ))) used / $(human_bytes $((total * 1024))) total"
    fi

    if command -v lspci >/dev/null 2>&1; then
        local nvidia amd intel
        nvidia=$(lspci 2>/dev/null | grep -ic nvidia)
        amd=$(lspci 2>/dev/null | grep -ic amd)
        intel=$(lspci 2>/dev/null | grep -ic intel)
        row_dot "NVIDIA" "$([[ $nvidia -gt 0 ]] && echo ok || echo warn)" "$([[ $nvidia -gt 0 ]] && echo detected || echo absent)"
        row_dot "AMD"    "$([[ $amd -gt 0 ]] && echo ok || echo warn)"    "$([[ $amd -gt 0 ]] && echo detected || echo absent)"
        row_dot "Intel"  "$([[ $intel -gt 0 ]] && echo ok || echo warn)"  "$([[ $intel -gt 0 ]] && echo detected || echo absent)"
    fi

    local -a confs=(
        "$HOME/.config/i3/config"
        "$HOME/.config/polybar/config.ini"
        "$HOME/.config/rofi/config.rasi"
        "$HOME/.config/kitty/kitty.conf"
        "$HOME/.config/dunst/dunstrc"
        "$HOME/.config/picom.conf"
        "$HOME/.config/snowfox/palette.conf"
    )
    local c
    for c in "${confs[@]}"; do
        local name
        name=$(basename "$c")
        if [[ -r "$c" ]]; then
            row_dot "$name" ok "present"
        else
            row_dot "$name" warn "missing"
        fi
    done

    local svc
    for svc in foxdock polybar picom dunst; do
        if pgrep -x "$svc" >/dev/null 2>&1; then
            row_dot "$svc" ok "running"
        else
            row_dot "$svc" warn "not running"
        fi
    done

    if _is_laptop 2>/dev/null; then
        printf '\n'
        info "laptop detected — details: snowfox doctor hw"
    fi
}

# Hardware / laptop check: every row says what works, what is missing and why
# it may matter. Read-only; safe to run on any machine.
_doctor_hardware() {
    header "snowfox doctor hw"
    local v

    v="$(cat /sys/class/dmi/id/sys_vendor 2>/dev/null) $(cat /sys/class/dmi/id/product_name 2>/dev/null)"
    row "Machine" "${v// /  }"
    row "CPU"     "$(awk -F': ' '/model name/ {print $2; exit}' /proc/cpuinfo 2>/dev/null)"

    section "Power"
    local bat found=0
    for bat in /sys/class/power_supply/BAT*; do
        [[ -d "$bat" ]] || continue
        found=1
        local cap st full design health=""
        cap="$(cat "$bat/capacity" 2>/dev/null)"; st="$(cat "$bat/status" 2>/dev/null)"
        full="$(cat "$bat/energy_full" "$bat/charge_full" 2>/dev/null | head -1)"
        design="$(cat "$bat/energy_full_design" "$bat/charge_full_design" 2>/dev/null | head -1)"
        [[ "$full" =~ ^[0-9]+$ && "$design" =~ ^[0-9]+$ && "$design" -gt 0 ]] && health=" · health $(( full * 100 / design ))%"
        row_dot "$(basename "$bat")" ok "${cap:-?}% ${st:-unknown}${health}"
    done
    (( found )) || row_dot "Battery" off "none (desktop or not reported by firmware)"
    local ac
    ac="$(cat /sys/class/power_supply/A{C,DP}*/online 2>/dev/null | head -1)"
    [[ -n "$ac" ]] && row_dot "AC adapter" ok "$([[ $ac == 1 ]] && echo connected || echo unplugged)"

    if grep -qw mem /sys/power/state 2>/dev/null; then
        row_dot "Suspend" ok "supported ($(sed 's/.*\[\(.*\)\].*/\1/' /sys/power/mem_sleep 2>/dev/null || echo mem))"
    else
        row_dot "Suspend" warn "not offered by the kernel"
    fi
    if [[ -e /proc/acpi/button/lid/LID0/state || -e /proc/acpi/button/lid/LID/state ]]; then
        row_dot "Lid switch" ok "$(cat /proc/acpi/button/lid/*/state 2>/dev/null | head -1 | awk '{print $2}')"
    fi

    section "Display & input"
    if compgen -G "/sys/class/backlight/*" >/dev/null; then
        local bl; bl="$(ls /sys/class/backlight | head -1)"
        local blf="/sys/class/backlight/$bl/brightness" blv
        blv="$(cat "$blf")/$(cat /sys/class/backlight/$bl/max_brightness)"
        if [[ -w "$blf" ]]; then
            row_dot "Backlight" ok "$bl ($blv)"
        else
            row_dot "Backlight" warn "$bl ($blv) not writable for $(id -un): group video + udev rule needed"
        fi
    else
        row_dot "Backlight" off "no controllable backlight"
    fi
    if grep -qiE 'touchpad|trackpad|synaptics|elan' /proc/bus/input/devices 2>/dev/null; then
        row_dot "Touchpad" ok "detected"
    else
        row_dot "Touchpad" off "not detected"
    fi
    if grep -qi 'keyboard' /proc/bus/input/devices 2>/dev/null; then row_dot "Keyboard" ok "detected"; fi
    if compgen -G "/dev/video*" >/dev/null; then row_dot "Webcam" ok "$(ls /dev/video* | head -1)"; else row_dot "Webcam" off "none"; fi

    section "Wireless"
    local wl
    wl="$(ls /sys/class/net 2>/dev/null | grep -E '^(wl|wlan)' | head -1)"
    if [[ -n "$wl" ]]; then
        row_dot "Wi-Fi" ok "$wl ($(cat /sys/class/net/$wl/operstate 2>/dev/null))"
    else
        if _is_laptop 2>/dev/null; then
            row_dot "Wi-Fi" err "no wireless interface (driver or firmware missing?)"
        else
            row_dot "Wi-Fi" off "no wireless interface"
        fi
    fi
    if command -v rfkill >/dev/null 2>&1; then
        local r
        for r in wlan bluetooth; do
            if rfkill list "$r" 2>/dev/null | grep -qi "Hard blocked: yes"; then row_dot "rfkill $r" err "hard blocked (switch/Fn key)"
            elif rfkill list "$r" 2>/dev/null | grep -qi "Soft blocked: yes"; then row_dot "rfkill $r" warn "soft blocked (snowfox air off)"
            elif rfkill list "$r" 2>/dev/null | grep -q .; then row_dot "rfkill $r" ok "enabled"
            else row_dot "rfkill $r" off "no device"; fi
        done
    fi

    section "Audio"
    if command -v pactl >/dev/null 2>&1 && pactl get-default-sink >/dev/null 2>&1 \
       && [[ "$(pactl get-default-sink 2>/dev/null)" != *auto_null* ]]; then
        row_dot "Output" ok "$(pactl get-default-sink 2>/dev/null | cut -c1-48)"
    else
        if grep -qi 'sof' /proc/asound/cards 2>/dev/null || ! grep -q . /proc/asound/cards 2>/dev/null; then
            row_dot "Output" err "no sound card: SOF firmware? sudo apt install firmware-sof-signed alsa-ucm-conf"
        else
            row_dot "Output" err "no real output device (WirePlumber/PipeWire running?)"
        fi
    fi

    section "Firmware & power saving"
    local missing
    missing="$(journalctl -k -b --no-pager 2>/dev/null | grep -i 'firmware' | grep -iE 'failed|missing|not found' | head -n 3)"
    if [[ -n "$missing" ]]; then
        row_dot "Firmware" warn "missing blobs, see: journalctl -k | grep -i firmware"
    else
        row_dot "Firmware" ok "no load errors (or kernel log not readable)"
    fi
    if grep -q 'pcie_aspm.policy=performance' /proc/cmdline 2>/dev/null; then
        row_dot "Power saving" ok "off (performance policy)"
    else
        row_dot "Power saving" warn "kernel defaults (see apply_boot_params)"
    fi
    # oneshot unit: "active" only with RemainAfterExit, so ask whether it is enabled
    if systemctl is-enabled --quiet snowfox-no-powersave 2>/dev/null; then
        row_dot "no-powersave" ok "service enabled"
    else
        row_dot "no-powersave" warn "service not enabled"
    fi
}
