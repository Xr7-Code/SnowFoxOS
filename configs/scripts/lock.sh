#!/usr/bin/env bash
# ============================================================
#   SnowFoxOS v4 — Lock Screen
#   Only invoked manually via $mod+l (i3). No timer, no media
#   checks, no fullscreen detection — those belong to the
#   caller, not the lock screen itself.
# ============================================================

WALLPAPER=$(grep -oP "(?<=--bg-fill ').*(?=')" ~/.fehbg 2>/dev/null || true)
LOCK_IMG="/tmp/snowfox-lock.png"

# Background color of the active theme (fallback: nightfox)
BG=$(sed -n 's/^bg=//p' ~/.config/snowfox/palette.conf 2>/dev/null | head -n1)
[[ "$BG" =~ ^#[0-9A-Fa-f]{6}$ ]] || BG="#15161A"

if [[ -n "$WALLPAPER" && -f "$WALLPAPER" ]]; then
    convert "$WALLPAPER" \
        -scale 1920x1080! \
        -blur 0x8 \
        -fill "$BG" \
        -colorize 30 \
        "$LOCK_IMG"
else
    convert -size 1920x1080 xc:"$BG" "$LOCK_IMG"
fi

i3lock -i "$LOCK_IMG" --nofork
rm -f "$LOCK_IMG"

