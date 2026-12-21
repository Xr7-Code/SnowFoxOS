#!/usr/bin/env bash
# SnowFoxOS — Polybar audio module (custom/script, event driven)
#
# Replaces polybar's internal/pulseaudio, which deadlocks against pipewire-pulse
# (bar freezes after a volume change or click). This script talks to WirePlumber
# via wpctl and listens for changes with `pactl subscribe`, so a hiccup in the
# audio server can never block the bar's main loop.
#
# Usage:  audio.sh                    (tail mode, prints a line per change)
#         audio.sh toggle|up|down|open
#
# The muted color is read from the generated [colors] block of the polybar
# config (passing "${colors.alert}" as an argument breaks: polybar hands the
# literal text to /bin/sh, which fails with "Bad substitution").
ALERT="$(awk -F'[ =]+' '/^\[colors\]/{c=1;next} /^\[/{c=0} c && $1=="alert"{print $2; exit}' \
    "${XDG_CONFIG_HOME:-$HOME/.config}/polybar/config.ini" 2>/dev/null)"
[[ "$ALERT" =~ ^#[0-9A-Fa-f]{6,8}$ ]] || ALERT="#ff5555"
SINK="@DEFAULT_AUDIO_SINK@"

case "${1:-}" in
    toggle) timeout 2 wpctl set-mute "$SINK" toggle;                 exit 0 ;;
    up)     timeout 2 wpctl set-volume -l 1.0 "$SINK" 5%+;           exit 0 ;;
    down)   timeout 2 wpctl set-volume "$SINK" 5%-;                  exit 0 ;;
    open)   exec pavucontrol ;;
esac

print_state() {
    local out vol icon
    out="$(timeout 2 wpctl get-volume "$SINK" 2>/dev/null)" || out=""
    if [[ -z "$out" ]]; then
        echo "󰖁 n/a"
        return
    fi
    if [[ "$out" == *MUTED* ]]; then
        echo "%{F${ALERT}}󰝟 muted%{F-}"
        return
    fi
    vol="$(awk '{printf "%d", $2 * 100 + 0.5}' <<<"$out")"
    if   (( vol < 34 )); then icon="󰕿"
    elif (( vol < 67 )); then icon="󰖀"
    else                      icon="󰕾"
    fi
    echo "${icon} ${vol}%"
}

kill_tree() {
    local c
    for c in $(pgrep -P "$1" 2>/dev/null); do kill_tree "$c"; done
    [[ "$1" != "$$" ]] && kill "$1" 2>/dev/null
    return 0
}
cleanup() { trap - EXIT TERM INT; kill_tree $$; exit 0; }
trap cleanup EXIT TERM INT

print_state
while true; do
    # Re-render on any sink/server event; debounce bursts (key repeat).
    while read -r _; do
        read -r -t 0.05 -N 100000 _ 2>/dev/null || true
        print_state
    done < <(exec pactl subscribe 2>/dev/null | grep --line-buffered -E "sink|server")
    # pactl exited (audio server restarted) -> wait and reconnect
    sleep 2
    print_state
done
