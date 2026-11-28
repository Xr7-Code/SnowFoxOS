#!/usr/bin/env bash
# SnowFoxOS — Power Menu via Rofi
# NF v3 Icons:
#   nf-md-power    (U+F0425) → 󰐥
#   nf-md-restart  (U+F0453) → 󰑓
#   nf-md-logout   (U+F0343) → 󰍃
#   nf-md-sleep    (U+F04B2) → 󰒲
#   nf-md-lock     (U+F033E) → 󰌾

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
if [[ "$NO_ICONS" == true ]]; then
    ROFI_EXTRA_ARGS+=(-no-show-icons)
    PROMPT="Power"
    OPTIONS="Shutdown\nReboot\nLogout\nSuspend\nLock"
else
    PROMPT="󰐥 Power"
    OPTIONS="󰐥  Shutdown\n󰑓  Reboot\n󰍃  Logout\n󰒲  Suspend\n󰌾  Lock"
fi

CHOICE=$(echo -e "$OPTIONS" | \
    rofi -dmenu \
    "${ROFI_EXTRA_ARGS[@]}" \
    -p "$PROMPT" \
    -theme ~/.config/rofi/config.rasi \
    -width 250 \
    -lines 5)

case "$CHOICE" in
    *Shutdown)  systemctl poweroff ;;
    *Reboot)    systemctl reboot ;;
    *Logout)    i3-msg exit ;;
    *Suspend)   systemctl suspend ;;
    *Lock)      ~/.config/scripts/lock.sh ;;
esac
