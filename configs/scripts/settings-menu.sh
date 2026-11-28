#!/usr/bin/env bash
# ============================================================
#   SnowFoxOS v4 — Settings Menu (Rofi)
#   Single entry point for the system menu. Every item is a
#   standalone action; nothing calls back into snowfox CLI
#   except where the CLI is the right tool.
# ============================================================

NO_ICONS=false
while [[ $# -gt 0 ]]; do
    case "$1" in
        --no-icons|-no-icons|-n)
            NO_ICONS=true
            shift
            ;;
        *)
            shift
            ;;
    esac
done

ROFI_EXTRA_ARGS=()
SCRIPT_EXTRA_ARGS=()
if [[ "$NO_ICONS" == true ]]; then
    ROFI_EXTRA_ARGS+=(-no-show-icons)
    SCRIPT_EXTRA_ARGS+=(--no-icons)
    PROMPT="Settings"
    OPTIONS=(
        "Wallpaper"
        "Theme"
        "Display"
        "Network"
        "Bluetooth"
        "Lock"
        "Power"
        "snowfox settings"
    )
else
    PROMPT="󰒓  Settings"
    OPTIONS=(
        "󰸉  Wallpaper"
        "󰔎  Theme"
        "󰍹  Display"
        "󰖩  Network"
        "󰂯  Bluetooth"
        "󰌾  Lock"
        "󰐥  Power"
        "󰒓  snowfox settings"
    )
fi

CHOICE=$(printf "%s\n" "${OPTIONS[@]}" \
    | rofi -dmenu \
        "${ROFI_EXTRA_ARGS[@]}" \
        -p "$PROMPT" \
        -theme ~/.config/rofi/config.rasi \
        -width 320 \
        -lines 8)

[[ -z "$CHOICE" ]] && exit 0

case "$CHOICE" in
    *Wallpaper)
        snowfox wallpaper gui
        ;;
    *Theme)
        snowfox theme gui
        ;;
    *Display)
        ~/.config/scripts/display.sh "${SCRIPT_EXTRA_ARGS[@]}"
        ;;
    *Network)
        ~/.config/scripts/network.sh
        ;;
    *Bluetooth)
        if bluetoothctl show 2>/dev/null | grep -q "Powered: yes"; then
            bluetoothctl power off
            notify-send "󰂲 Bluetooth" "disabled"
        else
            bluetoothctl power on
            notify-send "󰂯 Bluetooth" "enabled"
        fi
        ;;
    *Lock)
        ~/.config/scripts/lock.sh
        ;;
    *Power)
        ~/.config/scripts/powermenu.sh "${SCRIPT_EXTRA_ARGS[@]}"
        ;;
    *"snowfox settings")
        kitty -e snowfox set
        ;;
esac
