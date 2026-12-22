#!/usr/bin/env bash
# ============================================================
#  SnowFoxOS v4 — CLI: wallpaper
#  Copyright (c) 2026 Alexander Valentin Ludwig (Xr7-Code)
# ============================================================
#  Subcommands:
#    list                 list wallpapers in ~/Pictures/wallpapers
#    set <path>           set wallpaper via feh
#    auto <path>          derive a theme (incl. dark/light mode), activate it
#    (no subcommand)      rofi picker: list + "auto" entry
#
#  auto (§3):
#    1. resize image to <= 256 px on the long edge
#    2. extract 8 dominant colours WITH area weights (histogram)
#    3. pick bg = neutral colour with largest area share
#       → mode (dark/light) is derived from bg luminance, not the other way round
#    4. pick accent = most saturated colour with contrast >= 2.5 vs bg
#    5. tone bg and adjust fg/accents until they are readable (WCAG contrast)
#    6. map the accent to a Papirus folder colour
#    7. write ~/.config/snowfox/themes/wallfox.theme (same format as
#       nightfox/dayfox) and set the wallpaper
#    8. apply it exactly like `snowfox theme wallfox`
# ============================================================

if [[ -n "${_SNOWFOX_CLI_WALLPAPER_LOADED:-}" ]]; then return 0 2>/dev/null || true; fi
_SNOWFOX_CLI_WALLPAPER_LOADED=1

# Resolve theme_engine.sh whether installed or running from repo.
_wall_self_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
if [[ -r "$_wall_self_dir/lib/theme_engine.sh" ]]; then
    # shellcheck source=../lib/theme_engine.sh
    source "$_wall_self_dir/lib/theme_engine.sh"
elif [[ -r /usr/local/lib/snowfox/lib/theme_engine.sh ]]; then
    # shellcheck source=/dev/null
    source /usr/local/lib/snowfox/lib/theme_engine.sh
else
    err "theme_engine.sh not found (repo or /usr/local/lib/snowfox/lib)"
fi

WALL_DIR="${WALL_DIR:-$HOME/Pictures/wallpapers}"
WALL_CONF="${WALL_CONF:-$HOME/.config/snowfox/wallpaper.conf}"
WALL_THEME_NAME="wallfox"
WALL_THEME_PATH="${THEME_DIR:-$HOME/.config/snowfox/themes}/${WALL_THEME_NAME}.theme"

# ── Dispatcher ─────────────────────────────────────────────
cmd_wallpaper() {
    local sub="${1:-}"
    case "$sub" in
        ""|gui)        _wall_gui ;;
        list)          _wall_list ;;
        set)           _wall_set "${2:-}" ;;
        auto)          _wall_auto "${2:-}" ;;
        -h|--help)     _wall_usage ;;
        *)             err "usage: snowfox wallpaper <list|set|auto|gui>"; return 1 ;;
    esac
}

_wall_usage() {
    cat <<'EOF'
Usage: snowfox wallpaper [subcommand]

  (none) | gui   Rofi picker (wallpapers + "auto" toggle)
  list           list wallpapers in ~/Pictures/wallpapers
  set <path>     set the wallpaper via feh
  auto <path>    set wallpaper, write wallfox.theme from it and apply it
EOF
}

# ── list ───────────────────────────────────────────────────
_wall_list() {
    header "snowfox wallpaper"
    [[ -d "$WALL_DIR" ]] || { info "no wallpapers in $WALL_DIR"; return 0; }
    local f
    for f in "$WALL_DIR"/*.jpg "$WALL_DIR"/*.jpeg "$WALL_DIR"/*.png "$WALL_DIR"/*.webp; do
        [[ -e "$f" ]] || continue
        row "$(basename "$f")" ""
    done
    info "snowfox wallpaper auto <file>   derive theme from image"
    info "snowfox wallpaper set <file>    set wallpaper only"
}

# ── set ────────────────────────────────────────────────────
_wall_set() {
    local img="${1:-}"
    [[ -z "$img" ]] && { err "usage: snowfox wallpaper set <path>"; return 1; }
    if [[ ! -f "$img" ]]; then
        if [[ -f "$WALL_DIR/$img" ]]; then
            img="$WALL_DIR/$img"
        else
            err "not found: $img"
            return 1
        fi
    fi

    if ! command -v feh >/dev/null 2>&1; then
        err "feh not installed"
        return 1
    fi

    if feh --bg-fill "$img"; then
        _wall_log_source "$img"
        ok "wallpaper set: $img"
    else
        err "feh failed"
        return 1
    fi
}

# ── gui (rofi) ─────────────────────────────────────────────
_wall_gui() {
    if ! command -v rofi >/dev/null 2>&1; then
        err "rofi not installed"
        return 1
    fi
    if [[ ! -d "$WALL_DIR" ]]; then
        err "no wallpapers in $WALL_DIR"
        return 1
    fi

    local -a entries=()
    local f
    for f in "$WALL_DIR"/*.jpg "$WALL_DIR"/*.jpeg "$WALL_DIR"/*.png "$WALL_DIR"/*.webp; do
        [[ -e "$f" ]] || continue
        entries+=("$(basename "$f")")
    done
    [[ ${#entries[@]} -eq 0 ]] && { info "no wallpapers found"; return 0; }

    local choice
    choice=$(printf 'auto\n%s\n' "$(printf '%s\n' "${entries[@]}")" \
             | rofi -dmenu -p "wallpaper" -no-custom)
    [[ -z "$choice" ]] && return 0

    if [[ "$choice" == "auto" ]]; then
        local current=""
        [[ -f "$WALL_CONF" ]] && current="$(sed -n 's/^source=//p' "$WALL_CONF" | tail -n1)"
        if [[ -n "$current" && -f "$current" ]]; then
            _wall_gui_auto "$current"
        else
            local pick
            pick=$(printf '%s\n' "${entries[@]}" | rofi -dmenu -p "auto from")
            [[ -z "$pick" ]] && return 0
            _wall_gui_auto "$WALL_DIR/$pick"
        fi
        return
    fi

    _wall_set "$WALL_DIR/$choice"
}

# Rofi has no terminal, so sudo could not ask for the password and the folder
# icons would keep their old colour. In that case run the very same command
# in a terminal window.
_wall_gui_auto() {
    local img="$1"
    if [[ ! -t 0 ]] && command -v papirus-folders >/dev/null 2>&1 \
       && command -v kitty >/dev/null 2>&1 && ! sudo -n true 2>/dev/null; then
        kitty --title "SnowFox wallpaper theme" -e bash -c \
            'snowfox wallpaper auto "$1" || read -rp "failed - press Enter to close"' \
            _ "$img"
        return
    fi
    _wall_auto "$img"
}

# ── auto ───────────────────────────────────────────────────
_wall_auto() {
    local src="${1:-}"
    [[ -z "$src" ]] && { err "usage: snowfox wallpaper auto <path>"; return 1; }
    [[ -f "$src" ]] || { err "not found: $src"; return 1; }

    if ! command -v convert >/dev/null 2>&1; then
        err "ImageMagick (convert) not installed"
        return 1
    fi
    if [[ -z "${THEME_DIR:-}" ]] || ! declare -F cmd_theme >/dev/null 2>&1; then
        err "theme engine not loaded"
        return 1
    fi

    header "snowfox wallpaper auto"

    local tmp
    tmp="$(mktemp --suffix=.png)"
    if ! convert "$src" -resize '256x256>' "$tmp" 2>/dev/null; then
        rm -f "$tmp"
        err "convert resize failed"
        return 1
    fi

    # ── Farben + Flächenanteile (Histogramm) extrahieren ──
    # convert … -colors 8 -format %c histogram:info:-
    # Ausgabezeilen z.B.: "  12345: ( 12, 34, 56) #0C2238 srgb(12,34,56)"
    local -a colours=() weights=()
    local line count hex
    while IFS= read -r line; do
        # Anteil (erste Zahl vor ':')
        count="$(sed -E 's/^[[:space:]]*([0-9]+):.*/\1/' <<<"$line")"
        [[ "$count" =~ ^[0-9]+$ ]] || continue
        # Hex
        hex="$(grep -oE '#[0-9A-Fa-f]{6}' <<<"$line" | head -n1)"
        [[ -n "$hex" ]] || continue
        colours+=("${hex^^}")
        weights+=("$count")
    done < <(convert "$tmp" -colors 8 -format %c histogram:info:- 2>/dev/null)
    rm -f "$tmp"

    if [[ ${#colours[@]} -eq 0 ]]; then
        err "no colours extracted from $src"
        return 1
    fi

    info "extracted ${#colours[@]} colours (with area weights)"
    local i
    for i in "${!colours[@]}"; do
        local c="${colours[$i]}" w="${weights[$i]}"
        printf '  %s  w=%-6s %s\n' "$c" "$w" "$(printf '\033[38;2;%d;%d;%dm████\033[0m' \
            "$((16#${c:1:2}))" "$((16#${c:3:2}))" "$((16#${c:5:2}))")"
    done

    # ── 1. bg = neutraler Kandidat mit größtem Flächenanteil ──
    # Neutral = Sättigung < 40. Fallback: alle Farben.
    local bg=""
    bg="$(_wall_pick_bg "${colours[@]}" -- "${weights[@]}")"
    if [[ -z "$bg" ]]; then
        bg="$(_wall_pick_bg "${colours[@]}" -- "${weights[@]}" --all)"
    fi
    if [[ -z "$bg" ]]; then
        # letzter Fallback: dunkelster/hellster je nach Mittelwert
        local mean
        mean="$(_wall_mean_rel_luma "${colours[@]}")"
        if (( mean < 128 )); then bg="#111318"; else bg="#F4F4F6"; fi
        warn "no neutral colour found — using fallback bg $bg"
    fi

    # ── 2. Mode aus bg-Luminanz ableiten (NICHT umgekehrt!) ──
    # Skala 0..1000. 180 ≈ Punkt, ab dem dunkler Text besser lesbar ist.
    local bg_luma mode
    bg_luma="$(_wall_rel_luma "$bg")"
    if (( bg_luma < 180 )); then mode="dark"; else mode="light"; fi
    info "bg=$bg (rel-luma=$bg_luma) → mode=$mode"

    # ── 3. accent = gesättigtester Kandidat mit Kontrast >= 2.5 ──
    local accent=""
    local -a sorted
    mapfile -t sorted < <(_wall_sort_by_saturation "${colours[@]}")
    local cand cr
    for cand in "${sorted[@]}"; do
        [[ "$cand" == "$bg" ]] && continue
        cr="$(_wall_contrast "$cand" "$bg")"
        if (( cr >= 250 )); then
            accent="$cand"; break
        fi
    done
    # Zweiter Pass: nur Sättigung, wenn kein Kandidat 2.5 erreicht
    if [[ -z "$accent" ]]; then
        for cand in "${sorted[@]}"; do
            [[ "$cand" == "$bg" ]] && continue
            accent="$cand"; break
        done
    fi
    if [[ -z "$accent" ]]; then
        accent="${THEME_ACCENT:-#9B59B6}"
        warn "no accent candidate — using active accent ($accent)"
    fi
    info "accent=$accent"

    # ── 4. Lesbare Palette + Ordnerfarbe berechnen ─────────
    local -A p=()
    local key val
    while IFS='=' read -r key val; do
        p[$key]="$val"
    done < <(_wall_palette "$bg" "$accent" "$mode")
    [[ -n "${p[bg]:-}" && -n "${p[icon_color]:-}" ]] || { err "palette generation failed"; return 1; }

    # ── 5. Theme im Standard-Format schreiben ──────────────
    _wall_write_theme "$src" "$mode" || { err "cannot write $WALL_THEME_PATH"; return 1; }
    rm -f "$THEME_DIR/wallpaper-auto.theme"     # old generator output
    ok "theme written: $WALL_THEME_PATH (mode=$mode, folders=${p[icon_color]})"

    # ── 6. Wallpaper setzen, Theme wie im Terminal anwenden ─
    _wall_set "$src" || warn "wallpaper not set, applying theme anyway"
    cmd_theme "$WALL_THEME_NAME" || return 1

    _wall_log_source "$src" "$mode"
    return 0
}

# Writes the generated palette in the same format as nightfox/dayfox.
# Reads the caller's associative array p.
_wall_write_theme() {
    local src="$1" mode="$2" dark=true icons="Papirus-Dark"
    # ANSI colours of nightfox (dark) / dayfox (light)
    local c1="#BF616A" c2="#A3BE8C" c3="#EBCB8B" c4="#81A1C1" c6="#88C0D0"
    local c9="#D07A7F" c10="#B1C89A" c11="#E4CE91" c12="#93B5CC" c14="#9BCAD8"
    local c0="${p[bg2]}" c8="${p[fg_dim]}"
    if [[ "$mode" == "light" ]]; then
        dark=false; icons="Papirus-Light"
        c1="#A63D3D" c2="#4F7A3A" c3="#8A6D1F" c4="#4A6A8A" c6="#3D7A7A"
        c9=$c1 c10=$c2 c11=$c3 c12=$c4 c14=$c6
        c0="${p[fg]}"
    fi

    mkdir -p "$(dirname "$WALL_THEME_PATH")" || return 1
    cat > "$WALL_THEME_PATH" <<EOF
# SnowFoxOS theme: ${WALL_THEME_NAME}
# Generated from: ${src##*/} (overwritten by 'snowfox wallpaper auto')
dark = ${dark}

accent       = ${p[accent]}
accent2      = ${p[accent2]}
accent3      = ${p[accent3]}
accent_fg    = ${p[accent_fg]}
accent2_fg   = ${p[accent2_fg]}
accent3_fg   = ${p[accent3_fg]}
bg           = ${p[bg]}
bg2          = ${p[bg2]}
fg           = ${p[fg]}
fg_dim       = ${p[fg_dim]}

# Icon theme
icon_color   = ${p[icon_color]}
icon_theme   = ${icons}

term.color0  = ${c0}
term.color1  = ${c1}
term.color2  = ${c2}
term.color3  = ${c3}
term.color4  = ${c4}
term.color5  = ${p[accent]}
term.color6  = ${c6}
term.color7  = ${p[fg]}
term.color8  = ${c8}
term.color9  = ${c9}
term.color10 = ${c10}
term.color11 = ${c11}
term.color12 = ${c12}
term.color13 = ${p[accent]}
term.color14 = ${c14}
term.color15 = ${p[fg]}
term.bg      = ${p[bg]}
term.fg      = ${p[fg]}
term.cursor  = ${p[accent]}
EOF
}

# ── bg-Auswahl: neutral + größter Flächenanteil ────────────
# Usage: _wall_pick_bg <colours...> -- <weights...> [--all]
#   Farben und Gewichte sind durch "--" getrennt (gleiche Reihenfolge).
#   --all überspringt den Neutral-Filter.
_wall_pick_bg() {
    local -a cols=() ws=()
    local seen_sep=0 all=0
    local a
    for a in "$@"; do
        if [[ "$a" == "--" ]]; then seen_sep=1; continue; fi
        if [[ "$a" == "--all" ]]; then all=1; continue; fi
        if (( seen_sep )); then ws+=("$a"); else cols+=("$a"); fi
    done

    local best="" best_w=-1
    local i c w sat
    for i in "${!cols[@]}"; do
        c="${cols[$i]}"; w="${ws[$i]:-0}"
        if (( ! all )); then
            sat="$(_wall_saturation "$c")"
            (( sat >= 40 )) && continue
        fi
        if (( w > best_w )); then best="$c"; best_w=$w; fi
    done
    printf '%s\n' "$best"
}

# ── helpers ────────────────────────────────────────────────
_wall_sort_by_saturation() {
    local c
    for c in "$@"; do
        printf '%s\t%d\n' "$c" "$(_wall_saturation "$c")"
    done | sort -k2 -nr | cut -f1
}

_wall_mean_rel_luma() {
    local n=$# sum=0 c
    (( n == 0 )) && { echo 0; return; }
    for c in "$@"; do sum=$(( sum + $(_wall_rel_luma "$c") )); done
    echo $(( sum / n ))
}

_wall_saturation() {
    local c="$1"
    local r=$((16#${c:1:2})) g=$((16#${c:3:2})) b=$((16#${c:5:2}))
    local max=$r min=$r
    (( g > max )) && max=$g
    (( g < min )) && min=$g
    (( b > max )) && max=$b
    (( b < min )) && min=$b
    echo $(( max - min ))
}

_wall_contrast() {   # WCAG contrast ratio * 100
    local la lb t
    la="$(_wall_rel_luma "$1")"
    lb="$(_wall_rel_luma "$2")"
    (( la < lb )) && { t=$la; la=$lb; lb=$t; }
    echo $(( (la + 50) * 100 / (lb + 50) ))
}

_wall_rel_luma() {   # relative luminance 0..1000
    local c="$1"
    awk -v r=$((16#${c:1:2})) -v g=$((16#${c:3:2})) -v b=$((16#${c:5:2})) '
    function lin(v) { v /= 255; return v <= 0.04045 ? v/12.92 : ((v+0.055)/1.055)^2.4 }
    BEGIN { printf "%d\n", 1000 * (0.2126*lin(r) + 0.7152*lin(g) + 0.0722*lin(b)) + 0.5 }'
}

# Usage: _wall_palette <raw bg> <raw accent> <dark|light>  →  key=#RRGGBB lines
_wall_palette() {
    awk -v rawbg="$1" -v rawac="$2" -v mode="$3" '
    function hv(h, i) { return index("0123456789abcdef", tolower(substr(h,i,1))) - 1 }
    function byte(h, i) { return hv(h,i)*16 + hv(h,i+1) }
    # sets global H (0..360), S, L (0..1), C (chroma 0..255)
    function hsl(hex,   r,g,b,mx,mn,d) {
        r = byte(hex,2)/255; g = byte(hex,4)/255; b = byte(hex,6)/255
        mx = r; if (g > mx) mx = g; if (b > mx) mx = b
        mn = r; if (g < mn) mn = g; if (b < mn) mn = b
        d = mx - mn; L = (mx+mn)/2; C = d*255; H = 0; S = 0
        if (d > 0) {
            S = L > 0.5 ? d/(2-mx-mn) : d/(mx+mn)
            if (mx == r)      H = (g-b)/d + (g < b ? 6 : 0)
            else if (mx == g) H = (b-r)/d + 2
            else              H = (r-g)/d + 4
            H *= 60
        }
    }
    function chan(p,q,t) {
        if (t < 0) t += 1; if (t > 1) t -= 1
        if (t < 1/6) return p + (q-p)*6*t
        if (t < 1/2) return q
        if (t < 2/3) return p + (q-p)*(2/3-t)*6
        return p
    }
    function hex(h,s,l,   q,p) {
        h = ((h % 360) + 360) % 360 / 360
        if (l < 0) l = 0; if (l > 1) l = 1
        q = l < 0.5 ? l*(1+s) : l+s-l*s; p = 2*l-q
        return sprintf("#%02X%02X%02X", int(chan(p,q,h+1/3)*255+0.5), int(chan(p,q,h)*255+0.5), int(chan(p,q,h-1/3)*255+0.5))
    }
    function lin(v) { v /= 255; return v <= 0.04045 ? v/12.92 : ((v+0.055)/1.055)^2.4 }
    function lum(x) { return 0.2126*lin(byte(x,2)) + 0.7152*lin(byte(x,4)) + 0.0722*lin(byte(x,6)) }
    function cr(a,b,   x,y,t) { x = lum(a); y = lum(b); if (x < y) { t=x; x=y; y=t } return (x+0.05)/(y+0.05) }
    # move lightness in direction dir until contrast vs "against" >= want
    function readable(h,s,l,against,want,dir,   c,i) {
        c = hex(h,s,l)
        for (i = 0; i < 100 && cr(c,against) < want; i++) { l += dir*0.01; c = hex(h,s,l) }
        return c
    }
    function on(x) { return cr(x,"#000000") >= cr(x,"#FFFFFF") ? "#000000" : "#FFFFFF" }
    function clamp(v,lo,hi) { return v < lo ? lo : (v > hi ? hi : v) }
    # Folder colour ranges (hue in degrees). "purple" is not a Papirus colour.
    function folder(x) {
        hsl(x)
        if (L < 0.12) return "black"
        if (L > 0.92) return "white"
        if (C < 30) return L < 0.35 ? "black" : (L > 0.75 ? "white" : "grey")
        if (H >= 345 || H < 12) return L > 0.68 ? "pink" : "red"
        if (H < 40)  return (L < 0.45 || S < 0.45) ? "brown" : "orange"
        if (H < 66)  return L < 0.35 ? "brown" : "yellow"
        if (H < 165) return "green"
        if (H < 200) return "cyan"
        if (H < 245) return "blue"
        if (H < 275) return "violet"
        if (H < 315) return "magenta"
        return "pink"
    }
    BEGIN {
        dark = (mode == "dark"); up = dark ? 1 : -1

        hsl(rawbg); bh = H; bs = S < 0.30 ? S : 0.30
        bl = dark ? clamp(L, 0.07, 0.12) : clamp(L, 0.93, 0.96)
        bg  = hex(bh, bs, bl)
        bg2 = hex(bh, bs, bl + (dark ? 0.04 : -0.05))
        ts = bs < 0.20 ? bs : 0.20
        fg = hex(bh, ts, dark ? 0.92 : 0.14)
        dim = readable(bh, ts, dark ? 0.60 : 0.42, bg2, 4.5, up)

        hsl(rawac); ah = H; as = S; al = L
        ac  = readable(ah, as, al, bg, 4.5, up)
        ac2 = readable(ah-15, as, al*0.85, bg, 4.5, up)
        # accent3 is the GTK hover/popover background: fg must stay readable on it
        ac3 = readable(ah+15, as, al, fg, 4.5, -up)

        icon = folder(rawac)
        if (dark && icon == "black")  icon = "grey"
        if (!dark && icon == "white") icon = "grey"

        print "bg=" bg;  print "bg2=" bg2; print "fg=" fg; print "fg_dim=" dim
        print "accent=" ac; print "accent2=" ac2; print "accent3=" ac3
        print "accent_fg=" on(ac); print "accent2_fg=" on(ac2); print "accent3_fg=" on(ac3)
        print "icon_color=" icon
    }'
}

_wall_log_source() {
    local src="$1" mode="${2:-}"
    mkdir -p "$(dirname "$WALL_CONF")"
    {
        echo "# SnowFoxOS wallpaper log"
        echo "# Rewritten on every successful set/auto"
        echo "source=$src"
        [[ -n "$mode" ]] && echo "mode=$mode"
        echo "timestamp=$(date -Iseconds)"
        if [[ -f "$WALL_THEME_PATH" ]]; then
            echo "auto_theme=$WALL_THEME_PATH"
        fi
    } > "$WALL_CONF"
}
