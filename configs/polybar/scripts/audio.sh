#!/usr/bin/env bash
# SnowFoxOS — Polybar audio module (custom/script, event driven)
#
# Replaces polybar's internal/pulseaudio, which deadlocks against pipewire-pulse
# (bar freezes after a volume change or click). This script talks to the audio server
# via pactl (wpctl as fallback) and listens for changes with `pactl subscribe`, so a hiccup in the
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
# polybar may start without a full login environment
export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
export PATH="/usr/local/bin:/usr/bin:/bin:$PATH"

# pactl is the primary backend: it speaks the PulseAudio protocol, so it works
# on stock Debian with PipeWire (pipewire-pulse) and with plain PulseAudio.
# wpctl (WirePlumber) is only a fallback.
_pactl() { timeout 2 pactl "$@" 2>/dev/null; }

audio_toggle() {
    _pactl set-sink-mute @DEFAULT_SINK@ toggle \
        || timeout 2 wpctl set-mute @DEFAULT_AUDIO_SINK@ toggle
}
audio_step() {   # up | down
    local cur
    if [[ "$1" == up ]]; then
        cur="$(_pactl get-sink-volume @DEFAULT_SINK@ | grep -o '[0-9]*%' | head -1 | tr -d %)"
        # stop at 100 %
        if [[ -n "$cur" ]] && (( cur >= 96 )); then _pactl set-sink-volume @DEFAULT_SINK@ 100%; return; fi
        _pactl set-sink-volume @DEFAULT_SINK@ +5% \
            || timeout 2 wpctl set-volume -l 1.0 @DEFAULT_AUDIO_SINK@ 5%+
    else
        _pactl set-sink-volume @DEFAULT_SINK@ -5% \
            || timeout 2 wpctl set-volume @DEFAULT_AUDIO_SINK@ 5%-
    fi
}

# Sets VOL (integer percent) and MUTED (yes/no); returns 1 if no backend works.
read_state() {
    local out
    VOL=""; MUTED="no"
    out="$(_pactl get-sink-volume @DEFAULT_SINK@)"
    if [[ -n "$out" ]]; then
        VOL="$(grep -o '[0-9]*%' <<<"$out" | head -1 | tr -d %)"
        [[ "$(_pactl get-sink-mute @DEFAULT_SINK@)" == *yes* ]] && MUTED="yes"
    fi
    if [[ -z "$VOL" ]]; then
        out="$(timeout 2 wpctl get-volume @DEFAULT_AUDIO_SINK@ 2>/dev/null)"
        [[ -n "$out" ]] || return 1
        VOL="$(awk '{printf "%d", $2 * 100 + 0.5}' <<<"$out")"
        [[ "$out" == *MUTED* ]] && MUTED="yes"
    fi
    [[ "$VOL" =~ ^[0-9]+$ ]]
}

case "${1:-}" in
    toggle) audio_toggle; exit 0 ;;
    up)     audio_step up; exit 0 ;;
    down)   audio_step down; exit 0 ;;
    open)   exec pavucontrol ;;
    debug)
        echo "user=$(id -un) XDG_RUNTIME_DIR=$XDG_RUNTIME_DIR"
        for c in pactl wpctl pavucontrol; do printf '%s: %s\n' "$c" "$(command -v $c || echo MISSING)"; done
        echo "--- pactl info"; timeout 3 pactl info 2>&1 | grep -E "Server (Name|String)|Default Sink|error|fail" 
        echo "--- pactl get-sink-volume"; timeout 3 pactl get-sink-volume @DEFAULT_SINK@ 2>&1
        echo "--- pactl get-sink-mute";   timeout 3 pactl get-sink-mute @DEFAULT_SINK@ 2>&1
        echo "--- wpctl status (sinks)";  timeout 3 wpctl status 2>&1 | sed -n '/Sinks:/,/Sources:/p'
        echo "--- result"; if read_state; then echo "VOL=$VOL MUTED=$MUTED"; else echo "no backend works"; fi
        exit 0 ;;
esac

print_state() {
    local icon
    if ! read_state; then
        echo "󰖁 n/a"
        return
    fi
    if [[ "$MUTED" == yes ]]; then
        echo "%{F${ALERT}}󰝟 muted%{F-}"
        return
    fi
    if   (( VOL < 34 )); then icon="󰕿"
    elif (( VOL < 67 )); then icon="󰖀"
    else                      icon="󰕾"
    fi
    echo "${icon} ${VOL}%"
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
