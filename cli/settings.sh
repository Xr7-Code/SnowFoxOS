#!/usr/bin/env bash
# ============================================================
#  SnowFoxOS v4 — CLI: settings
#  set / bt / kb / lang / region / tz / user / def
# ============================================================

if [[ -n "${_SNOWFOX_CLI_SETTINGS_LOADED:-}" ]]; then return 0 2>/dev/null || true; fi
_SNOWFOX_CLI_SETTINGS_LOADED=1

_SETTINGS_CONF="${HOME}/.config/snowfox/settings.conf"

_require_root() {
    local cmd="${1:-this command}"
    if [[ $EUID -ne 0 ]]; then
        err "must be run as root (try: sudo snowfox $cmd)"
        return 1
    fi
}

# ─── Picker: rofi when a GUI session exists, terminal menu otherwise ──────
# Usage: printf '%s\n' opt1 opt2 … | _pick "<prompt>"  → echoes the choice.
_pick() {
    local prompt="$1"
    local -a opts=()
    local l
    while IFS= read -r l; do
        [[ -n "$l" ]] && opts+=("$l")
    done
    [[ ${#opts[@]} -eq 0 ]] && return 1

    if command -v rofi >/dev/null 2>&1 && [[ -n "${DISPLAY:-}" ]]; then
        printf '%s\n' "${opts[@]}" | rofi -dmenu -p "$prompt"
        return 0
    fi

    [[ -t 0 ]] || return 1
    local i=1 ans
    header "snowfox $prompt"
    for l in "${opts[@]}"; do
        printf '  %2d) %s\n' "$i" "$l"
        i=$(( i + 1 ))
    done
    if read -rp "  select [1-${#opts[@]}] (empty = cancel): " ans </dev/tty 2>/dev/null; then
        if [[ "$ans" =~ ^[0-9]+$ ]] && (( ans >= 1 && ans <= ${#opts[@]} )); then
            printf '%s' "${opts[$((ans - 1))]}"
            return 0
        fi
    fi
    return 1
}

cmd_settings() {
    local sub="${1:-}"
    case "$sub" in
        gui) _settings_gui ;;
        "")  _settings_terminal ;;
        *)   _settings_terminal ;;
    esac
}

_settings_terminal() {
    header "snowfox set"
    local bt kb lang tz user
    bt=$(bluetoothctl show 2>/dev/null | grep -q 'Powered: yes' && echo on || echo off)
    kb=$(grep -oP 'XKBLAYOUT="\K[^"]+' /etc/default/keyboard 2>/dev/null || echo unknown)
    lang="${LANG:-unknown}"
    tz=$(timedatectl show -p Timezone --value 2>/dev/null || echo unknown)
    user=$(id -un)
    row "Bluetooth" "$bt (boot: $(_bt_boot_setting))"
    row "Keyboard"  "$kb"
    row "Language"  "$lang"
    row "Timezone"  "$tz"
    row "User"      "$user"
    info "snowfox set gui          → picker (Rofi or terminal)"
    info "snowfox kb list|set      keyboard layouts"
    info "snowfox lang list|set    locales"
    info "snowfox region set       number/date formats"
    info "snowfox tz list|set      timezones"
}

_settings_gui() {
    local choice
    choice=$(printf 'Bluetooth\nKeyboard\nLanguage\nRegion\nTimezone\nUser' | _pick "Settings") || {
        command -v rofi >/dev/null 2>&1 || err "rofi not installed"
        return 0
    }
    case "$choice" in
        Bluetooth) _settings_gui_bluetooth ;;
        Keyboard)  _settings_gui_keyboard ;;
        Language)  _settings_gui_language ;;
        Region)    _settings_gui_region ;;
        Timezone)  _settings_gui_timezone ;;
        User)      info "use: snowfox user passwd" ;;
    esac
}

_settings_gui_bluetooth() {
    local choice
    choice=$(printf 'power on\npower off\npower on at login\npower off at login\nstatus' | _pick "Bluetooth") || return 0
    case "$choice" in
        "power on")           _bt_power on ;;
        "power off")          _bt_power off ;;
        "power on at login")  cmd_bluetooth boot-on ;;
        "power off at login") cmd_bluetooth boot-off ;;
        "status")             cmd_bluetooth status ;;
    esac
}

_settings_gui_keyboard() {
    local layout variant
    layout=$(localectl list-x11-keymap-layouts 2>/dev/null | _pick "Keyboard layout") || return 0
    [[ -z "$layout" ]] && return 0
    variant=$(printf '(none)\n%s' "$(localectl list-x11-keymap-variants "$layout" 2>/dev/null)" | _pick "Variant: $layout") || return 0
    [[ -z "$variant" || "$variant" == "(none)" ]] && variant=""
    _kb_set "$layout" "$variant"
}

_settings_gui_language() {
    local locale
    locale=$(_lang_candidates | _pick "Language") || return 0
    [[ -z "$locale" ]] && return 0
    _lang_set "$locale"
}

_settings_gui_region() {
    local locale
    locale=$(_lang_candidates | _pick "Region formats") || return 0
    [[ -z "$locale" ]] && return 0
    _region_set "$locale"
}

_settings_gui_timezone() {
    local zone
    zone=$(timedatectl list-timezones 2>/dev/null | _pick "Timezone") || return 0
    [[ -z "$zone" ]] && return 0
    _tz_set "$zone"
}

# ─── Bluetooth ────────────────────────────────────────────────────────────

cmd_bluetooth() {
    local act="${1:-toggle}"
    case "$act" in
        on|off)    _bt_power "$act" ;;
        toggle|"")
            if bluetoothctl show 2>/dev/null | grep -q 'Powered: yes'; then
                _bt_power off
            else
                _bt_power on
            fi
            ;;
        status)
            header "snowfox bt status"
            local powered autoenable
            powered=$(bluetoothctl show 2>/dev/null | grep -oP 'Powered: \K\w+' || echo unknown)
            autoenable=$(grep -oP '^AutoEnable=\K\w+' /etc/bluetooth/main.conf 2>/dev/null | tail -n1 || echo unknown)
            row "Adapter"      "$powered"
            row "Boot setting" "$(_bt_boot_setting)"
            row "AutoEnable"   "${autoenable:-unknown}"
            row "Autostart"    "$([[ -f "$HOME/.config/autostart/snowfox-bt.desktop" ]] && echo installed || echo missing)"
            ;;
        boot-on|boot-off)
            local state="off"
            [[ "$act" == "boot-on" ]] && state="on"
            mkdir -p "$(dirname "$_SETTINGS_CONF")"
            if grep -q '^bt_boot_power=' "$_SETTINGS_CONF" 2>/dev/null; then
                sed -i "s/^bt_boot_power=.*/bt_boot_power=$state/" "$_SETTINGS_CONF"
            else
                echo "bt_boot_power=$state" >> "$_SETTINGS_CONF"
            fi
            mkdir -p "$HOME/.config/autostart"
            cat > "$HOME/.config/autostart/snowfox-bt.desktop" <<EOF
[Desktop Entry]
Type=Application
Name=SnowFoxOS Bluetooth boot state
Exec=snowfox bt boot-apply
Terminal=false
X-GNOME-Autostart-enabled=true
EOF
            _bt_set_autoenable "$state" \
                || warn "AutoEnable not updated — bluetooth may power on at boot anyway (run with sudo: sudo snowfox bt $act)"
            ok "bluetooth boot power: $state (applied at boot and at login)"
            ;;
        boot-apply)
            local state
            state="$(_bt_boot_setting)"
            case "$state" in
                on)  _bt_power on ;;
                off) _bt_power off ;;
                *)   warn "no bluetooth boot setting in $_SETTINGS_CONF" ;;
            esac
            ;;
        *) err "usage: snowfox bt <on|off|toggle|status|boot-on|boot-off|boot-apply>"; return "$SNOWFOX_EXIT_ERROR" ;;
    esac
}

_bt_set_autoenable() {
    local state="$1"
    local val="false"
    [[ "$state" == "on" ]] && val="true"
    local conf="/etc/bluetooth/main.conf"
    sudo -n true 2>/dev/null || return 1
    if [[ -f "$conf" ]] && sudo grep -qE '^#?[[:space:]]*AutoEnable[[:space:]]*=' "$conf" 2>/dev/null; then
        sudo sed -i -E "s/^#?[[:space:]]*AutoEnable[[:space:]]*=.*/AutoEnable=$val/" "$conf"
    elif sudo mkdir -p /etc/bluetooth 2>/dev/null; then
        if [[ -f "$conf" ]]; then
            printf '\n[Policy]\nAutoEnable=%s\n' "$val" | sudo tee -a "$conf" >/dev/null
        else
            printf '[Policy]\nAutoEnable=%s\n' "$val" | sudo tee "$conf" >/dev/null
        fi
    else
        return 1
    fi
}

_bt_power() {
    local state="$1"
    if bluetoothctl power "$state" >/dev/null 2>&1; then
        ok "bluetooth $state"
    else
        err "bluetoothctl power $state failed — adapter present?"
        return "$SNOWFOX_EXIT_ERROR"
    fi
}

_bt_boot_setting() {
    local s
    s=$(sed -n 's/^bt_boot_power=//p' "$_SETTINGS_CONF" 2>/dev/null | tail -n1)
    [[ "$s" == "on" || "$s" == "off" ]] || s="on"
    printf '%s' "$s"
}

# ─── Keyboard ─────────────────────────────────────────────────────────────

cmd_keyboard() {
    local sub="${1:-}"
    case "$sub" in
        ""|-h|--help)
            header "snowfox kb"
            info "snowfox kb set <layout> [variant]   apply layout (root)"
            info "snowfox kb list                     list layouts"
            info "snowfox kb variants <layout>        list variants"
            info "snowfox kb <layout> [variant]       shortcut for 'set'"
            ;;
        list)     _kb_list ;;
        variants) _kb_variants "${2:-}" ;;
        set)      _kb_set "${2:-}" "${3:-}" ;;
        *)        _kb_set "$sub" "${2:-}" ;;
    esac
}

_kb_list() {
    header "snowfox kb list"
    local current
    current=$(grep -oP 'XKBLAYOUT="\K[^"]+' /etc/default/keyboard 2>/dev/null || echo "")
    localectl list-x11-keymap-layouts 2>/dev/null | while IFS= read -r l; do
        [[ "$l" == "$current" ]] && printf '  %s%s%s\n' "$ACCENT" "$l" "$RESET" \
            || printf '  %s\n' "$l"
    done
}

_kb_variants() {
    local layout="${1:-}"
    [[ -z "$layout" ]] && { err "usage: snowfox kb variants <layout>"; return "$SNOWFOX_EXIT_ERROR"; }
    if [[ ! "$layout" =~ ^[a-z0-9_]+$ ]]; then
        err "invalid layout name: $layout"
        return "$SNOWFOX_EXIT_ERROR"
    fi
    local variants
    variants=$(localectl list-x11-keymap-variants "$layout" 2>/dev/null) \
        || { err "unknown layout: $layout (see: snowfox kb list)"; return "$SNOWFOX_EXIT_ERROR"; }
    header "snowfox kb variants $layout"
    printf '%s\n' "$variants" | sed 's/^/  /'
}

_kb_set() {
    local layout="${1:-}" variant="${2:-}"
    [[ -z "$layout" ]] && { err "usage: snowfox kb set <layout> [variant]"; return "$SNOWFOX_EXIT_ERROR"; }
    if [[ ! "$layout" =~ ^[a-z0-9_]+$ ]]; then
        err "invalid layout name: $layout"
        return "$SNOWFOX_EXIT_ERROR"
    fi
    if [[ -n "$variant" && ! "$variant" =~ ^[a-z0-9_-]+$ ]]; then
        err "invalid variant name: $variant"
        return "$SNOWFOX_EXIT_ERROR"
    fi
    _require_root "kb set" || return "$SNOWFOX_EXIT_ERROR"

    if command -v localectl >/dev/null 2>&1; then
        if ! localectl list-x11-keymap-layouts 2>/dev/null | grep -qx "$layout"; then
            err "unknown layout: $layout (see: snowfox kb list)"
            return "$SNOWFOX_EXIT_ERROR"
        fi
        if [[ -n "$variant" ]] \
           && ! localectl list-x11-keymap-variants "$layout" 2>/dev/null | cut -d: -f1 | grep -qx "$variant"; then
            err "unknown variant '$variant' for layout '$layout' (see: snowfox kb variants $layout)"
            return "$SNOWFOX_EXIT_ERROR"
        fi
        if [[ -n "$variant" ]]; then
            localectl set-x11-keymap "$layout" "" "$variant" \
                || { err "localectl set-x11-keymap failed"; return "$SNOWFOX_EXIT_ERROR"; }
        else
            localectl set-x11-keymap "$layout" \
                || { err "localectl set-x11-keymap failed"; return "$SNOWFOX_EXIT_ERROR"; }
        fi
    fi

    # Keep /etc/default/keyboard in sync (also covers the no-localectl case)
    if [[ -f /etc/default/keyboard ]]; then
        sed -i "s/^XKBLAYOUT=.*/XKBLAYOUT=\"$layout\"/" /etc/default/keyboard \
            || { err "failed to update /etc/default/keyboard"; return "$SNOWFOX_EXIT_ERROR"; }
        if [[ -n "$variant" ]]; then
            if grep -q '^XKBVARIANT=' /etc/default/keyboard; then
                sed -i "s/^XKBVARIANT=.*/XKBVARIANT=\"$variant\"/" /etc/default/keyboard
            else
                printf 'XKBVARIANT="%s"\n' "$variant" >> /etc/default/keyboard
            fi
        fi
    fi

    # Live X11 session
    if [[ -n "${DISPLAY:-}" ]] && command -v setxkbmap >/dev/null 2>&1; then
        if [[ -n "$variant" ]]; then
            setxkbmap -layout "$layout" -variant "$variant" >/dev/null 2>&1 \
                && info "live X11 session updated" || warn "setxkbmap failed for the live session"
        else
            setxkbmap -layout "$layout" >/dev/null 2>&1 \
                && info "live X11 session updated" || warn "setxkbmap failed for the live session"
        fi
    fi

    setupcon 2>/dev/null || true
    ok "keyboard layout: $layout${variant:+ ($variant)}"
}

# ─── Language / Region ────────────────────────────────────────────────────

cmd_language() {
    local sub="${1:-}"
    case "$sub" in
        ""|-h|--help)
            header "snowfox lang"
            info "snowfox lang set <locale>   set system language (root)"
            info "snowfox lang list           generated & generatable locales"
            info "snowfox lang <locale>       shortcut for 'set'"
            ;;
        list) _lang_list ;;
        set)  _lang_set "${2:-}" ;;
        *)    _lang_set "$sub" ;;
    esac
}

cmd_region() {
    local sub="${1:-}"
    case "$sub" in
        ""|-h|--help)
            header "snowfox region"
            info "usage: snowfox region set <locale>"
            info "sets only LC_TIME/LC_NUMERIC/LC_MONETARY/LC_PAPER/LC_MEASUREMENT,"
            info "so UI language and number/date formats can differ."
            ;;
        set) _region_set "${2:-}" ;;
        *)   _region_set "$sub" ;;
    esac
}

_locale_valid() {
    [[ "$1" =~ ^[A-Za-z]{2,3}(_[A-Za-z0-9]{2,8})?(\.[A-Za-z0-9-]+)?(@[A-Za-z0-9]+)?$ ]]
}

_locale_available() {
    local norm
    norm="$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]' | sed 's/\.utf-8$/.utf8/')"
    locale -a 2>/dev/null | tr '[:upper:]' '[:lower:]' | sed 's/\.utf-8$/.utf8/' | grep -qxF "$norm"
}

_locale_ensure() {
    local locale="$1"
    if _locale_available "$locale"; then
        return 0
    fi
    info "locale not generated yet — generating: $locale"
    if ! locale-gen "$locale" >/dev/null 2>&1; then
        if [[ -f /etc/locale.gen ]]; then
            local esc="${locale//./\\.}"
            sed -i "s/^#[[:space:]]*\(${esc}\([[:space:]]\+[^[:space:]]\+\)\?\)$/\1/" /etc/locale.gen
            locale-gen >/dev/null 2>&1 || true
        fi
    fi
    _locale_available "$locale"
}

_lang_candidates() {
    locale -a 2>/dev/null | grep -vE '^(C|POSIX)(\.|$)'
    if [[ -r /etc/locale.gen ]]; then
        sed -n 's/^#[[:space:]]*//p' /etc/locale.gen | awk '{print $1}' \
            | grep -E '^[a-z]{2,3}_[A-Za-z]{2,4}' | grep -v '^C$'
    fi
}

_lang_list() {
    header "snowfox lang"
    row "current" "${LANG:-unknown}"
    section "generated"
    if locale -a 2>/dev/null | grep -qvE '^(C|POSIX)(\.|$)'; then
        locale -a 2>/dev/null | grep -vE '^(C|POSIX)(\.|$)' | sed 's/^/  /'
    else
        info "none"
    fi
    section "generatable"
    if [[ -r /etc/locale.gen ]]; then
        sed -n 's/^#[[:space:]]*//p' /etc/locale.gen | awk '{print $1}' \
            | grep -E '^[a-z]{2,3}_[A-Za-z]{2,4}' | head -n 40 | sed 's/^/  /'
        info "… (full list in /etc/locale.gen)"
    else
        info "/etc/locale.gen not found"
    fi
}

_lang_set() {
    local locale="${1:-}"
    [[ -z "$locale" ]] && { err "usage: snowfox lang set <locale> (see: snowfox lang list)"; return "$SNOWFOX_EXIT_ERROR"; }
    _locale_valid "$locale" || { err "invalid locale format: $locale"; return "$SNOWFOX_EXIT_ERROR"; }
    _require_root "lang set" || return "$SNOWFOX_EXIT_ERROR"
    _locale_ensure "$locale" || { err "could not generate locale: $locale"; return "$SNOWFOX_EXIT_ERROR"; }
    if ! update-locale LANG="$locale"; then
        err "update-locale failed"
        return "$SNOWFOX_EXIT_ERROR"
    fi
    ok "language: $locale (active after next login)"
}

_region_set() {
    local locale="${1:-}"
    [[ -z "$locale" ]] && { err "usage: snowfox region set <locale>"; return "$SNOWFOX_EXIT_ERROR"; }
    _locale_valid "$locale" || { err "invalid locale format: $locale"; return "$SNOWFOX_EXIT_ERROR"; }
    _require_root "region set" || return "$SNOWFOX_EXIT_ERROR"
    _locale_ensure "$locale" || { err "could not generate locale: $locale"; return "$SNOWFOX_EXIT_ERROR"; }
    if ! update-locale LC_TIME="$locale" LC_NUMERIC="$locale" LC_MONETARY="$locale" \
                       LC_PAPER="$locale" LC_MEASUREMENT="$locale"; then
        err "update-locale failed"
        return "$SNOWFOX_EXIT_ERROR"
    fi
    ok "region formats: $locale (active after next login)"
}

# ─── Timezone ─────────────────────────────────────────────────────────────

cmd_timezone() {
    local sub="${1:-}"
    case "$sub" in
        ""|-h|--help)
            header "snowfox tz"
            info "snowfox tz set <Zone/City>   set timezone"
            info "snowfox tz list              list timezones"
            info "snowfox tz <Zone/City>       shortcut for 'set'"
            ;;
        list) _tz_list ;;
        set)  _tz_set "${2:-}" ;;
        *)    _tz_set "$sub" ;;
    esac
}

_tz_list() {
    header "snowfox tz list"
    row "current" "$(timedatectl show -p Timezone --value 2>/dev/null || echo unknown)"
    timedatectl list-timezones 2>/dev/null | sed 's/^/  /'
}

_tz_set() {
    local zone="${1:-}"
    [[ -z "$zone" ]] && { err "usage: snowfox tz set <Zone/City> (see: snowfox tz list)"; return "$SNOWFOX_EXIT_ERROR"; }
    if [[ ! "$zone" =~ ^[A-Za-z0-9_+-]+(/[A-Za-z0-9_+-]+)+$ ]]; then
        err "invalid timezone format: $zone"
        return "$SNOWFOX_EXIT_ERROR"
    fi
    if ! command -v timedatectl >/dev/null 2>&1; then
        err "timedatectl not available"
        return "$SNOWFOX_EXIT_ERROR"
    fi
    if ! timedatectl list-timezones 2>/dev/null | grep -qxF "$zone"; then
        err "unknown timezone: $zone (see: snowfox tz list)"
        return "$SNOWFOX_EXIT_ERROR"
    fi
    if ! timedatectl set-timezone "$zone"; then
        err "timedatectl set-timezone failed (try: sudo snowfox tz set $zone)"
        return "$SNOWFOX_EXIT_ERROR"
    fi
    ok "timezone: $zone"
}

# ─── Users ────────────────────────────────────────────────────────────────

cmd_user() {
    local sub="${1:-}" name="${2:-}"
    case "$sub" in
        passwd)
            if [[ -n "$name" && "$name" != "$(id -un)" ]]; then
                _require_root "user passwd <name>" || return "$SNOWFOX_EXIT_ERROR"
            fi
            passwd "$name"
            ;;
        add)
            [[ -z "$name" ]] && { err "usage: snowfox user add <name>"; return "$SNOWFOX_EXIT_ERROR"; }
            if [[ ! "$name" =~ ^[a-z_][a-z0-9_-]*$ ]]; then
                err "invalid username: $name"
                return "$SNOWFOX_EXIT_ERROR"
            fi
            _require_root "user add" || return "$SNOWFOX_EXIT_ERROR"
            useradd -m -s /bin/bash "$name" && ok "added user: $name" \
                || { err "useradd failed"; return "$SNOWFOX_EXIT_ERROR"; }
            ;;
        del)
            [[ -z "$name" ]] && { err "usage: snowfox user del <name>"; return "$SNOWFOX_EXIT_ERROR"; }
            _require_root "user del" || return "$SNOWFOX_EXIT_ERROR"
            userdel -r "$name" 2>/dev/null && ok "removed user: $name" \
                || { err "userdel failed"; return "$SNOWFOX_EXIT_ERROR"; }
            ;;
        *)      err "usage: snowfox user <passwd|add|del> [name]"; return "$SNOWFOX_EXIT_ERROR" ;;
    esac
}

# ─── Default applications ─────────────────────────────────────────────────

cmd_defaults() {
    local sub="${1:-}" key="${2:-}" val="${3:-}"
    local file="$HOME/.config/mimeapps.list"
    case "$sub" in
        set)
            [[ -z "$key" || -z "$val" ]] && { err "usage: snowfox def set <mime> <desktop>"; return "$SNOWFOX_EXIT_ERROR"; }
            # key and val are interpolated into grep/sed patterns and written
            # into mimeapps.list — restrict both to their real syntax.
            if [[ ! "$key" =~ ^[A-Za-z0-9.+-]+/[A-Za-z0-9.+*-]+$ ]]; then
                err "invalid mime type: '$key' (e.g. text/plain)"
                return "$SNOWFOX_EXIT_ERROR"
            fi
            if [[ ! "$val" =~ ^[A-Za-z0-9._-]+(\.desktop)?$ ]]; then
                err "invalid desktop entry: '$val' (e.g. firefox-esr.desktop)"
                return "$SNOWFOX_EXIT_ERROR"
            fi
            mkdir -p "$(dirname "$file")"
            if grep -q "^$key=" "$file" 2>/dev/null; then
                sed -i "s|^$key=.*|$key=$val|" "$file"
            else
                echo "$key=$val" >> "$file"
            fi
            ok "$key → $val"
            ;;
        ""|list)
            header "snowfox def"
            [[ -r "$file" ]] && while IFS= read -r l; do row "" "$l"; done < "$file"
            ;;
        *) err "usage: snowfox def <set|list> [key] [value]"; return "$SNOWFOX_EXIT_ERROR" ;;
    esac
}
