#!/usr/bin/env bash
# ============================================================
#  SnowFoxOS v4 — CLI: help
# ============================================================

if [[ -n "${_SNOWFOX_CLI_HELP_LOADED:-}" ]]; then return 0 2>/dev/null || true; fi
_SNOWFOX_CLI_HELP_LOADED=1

# cmd_help_topic <command>  — `snowfox <command> --help`
# Prints the matching lines of the main help, so every command answers
# --help the same way and without executing anything.
cmd_help_topic() {
    local cmd="$1" kw
    case "$cmd" in
        st|status)        kw="status" ;;
        up|update)        kw="update" ;;
        prof|profile)     kw="profile" ;;
        doc|doctor)       kw="doctor" ;;
        rst|reset)        kw="reset" ;;
        airmode|air)      kw="air" ;;
        dl|download)      kw="download" ;;
        autostart|auto)   kw="auto" ;;
        lay|layout)       kw="layout" ;;
        webapp|web)       kw="web" ;;
        wall|wallpaper)   kw="wallpaper" ;;
        settings|set)     kw="set" ;;
        bluetooth|bt)     kw="bt" ;;
        keyboard|kb)      kw="kb" ;;
        language|lang)    kw="lang" ;;
        timezone|tz)      kw="tz" ;;
        defaults|def)     kw="def" ;;
        *)                kw="$cmd" ;;
    esac
    local lines
    lines="$(cmd_help | sed -e 's/\x1b\[[0-9;]*m//g' | grep -E "^  snowfox ${kw}( |$)")"
    if [[ -z "$lines" ]]; then
        err "no help available for: $cmd"
        return "${SNOWFOX_EXIT_ERROR:-1}"
    fi
    header "snowfox $kw"
    printf '%s\n' "$lines" | while IFS= read -r l; do printf '%s\n' "$l"; done
}

cmd_help() {
    printf '\n'
    printf '%s%s  SnowFoxOS v4%s\n' "$ACCENT" "$BOLD" "$RESET"
    printf '%s  snowfox CLI%s\n\n' "$FG_DIM" "$RESET"

    _help_group() {
        printf '  %s%s%s%s\n' "$ACCENT" "$BOLD" "$1" "$RESET"
        printf '  %s%s%s\n' "$FG_DIM" "$(printf '─%.0s' $(seq 1 46))" "$RESET"
    }
    _help_item() {
        printf '  %s%-32s%s %s%s%s\n' "$FG" "$1" "$RESET" "$FG_DIM" "$2" "$RESET"
    }

    _help_group "System"
    _help_item "snowfox status [battery]"     "System overview / battery details"
    _help_item "snowfox update"               "Update system & CLI"
    _help_item "snowfox profile <name>"       "balanced · performance · battery · privacy"
    _help_item "snowfox doctor"               "Diagnostics"
    _help_item "snowfox doctor hw"            "Hardware check: battery, Wi-Fi, audio, touchpad …"
    _help_item "snowfox reset"                "Factory reset"
    printf '\n'

    _help_group "Hardware & Privacy"
    _help_item "snowfox gpu"                  "GPU information"
    _help_item "snowfox kill <mic|cam|all|restore>" "Hardware kill switches"
    _help_item "snowfox air <on|off|status>"  "Disable wireless interfaces"
    _help_item "snowfox audit [live]"         "Active network connections"
    printf '\n'

    _help_group "Media"
    _help_item "snowfox stream <query|URL>"   "Stream video/audio via mpv"
    _help_item "snowfox download <URL>"       "Download video/audio"
    _help_item "snowfox fetch <URL>"          "High-speed download (16 connections)"
    printf '\n'

    _help_group "Desktop"
    _help_item "snowfox auto <list|enable|disable>" "Manage autostart entries"
    _help_item "snowfox layout <tiling|floating>"   "Switch window mode"
    _help_item "snowfox web <add|list|open|remove>" "Manage WebApps"
        _help_item "snowfox app <add|list|open|remove>" "Web apps without tabs/address bar, in rofi"
        _help_item "snowfox app add <name> <url>" "e.g. snowfox app add Github github.com"
    printf '\n'

    _help_group "Theme"
    _help_item "snowfox theme"                "List themes with swatches"
    _help_item "snowfox theme <name>"         "Apply a theme"
    _help_item "snowfox theme show [name]"    "Show all colors of a theme"
    _help_item "snowfox theme gui"            "Rofi theme picker"
    _help_item "snowfox theme color <token>"  "Print a single color value"
    _help_item "snowfox theme check"          "Validate theme files"
    _help_item "snowfox theme reset"          "Back to default (nightfox)"
    _help_item "snowfox wallpaper"            "Wallpaper selector"
    _help_item "snowfox wallpaper auto <name>" "Wallpaper + wallfox theme from image"
    printf '\n'

    _help_group "Stash — Package Manager"
    _help_item "snowfox stash"                "Overview (counts, usage)"
    _help_item "snowfox stash find <query>"   "Search the Debian repositories"
    _help_item "snowfox stash info <pkg>"     "Version, size, dependencies, status"
    _help_item "snowfox stash install <pkg>"  "Install (shows size, asks first; -y skips)"
    _help_item "snowfox stash remove <pkg>"   "Remove including configuration"
    _help_item "snowfox stash list [filter]"  "Packages you installed + add-ons"
    _help_item "snowfox stash upgrade [pkg]"  "Upgrade all packages or one"
    _help_item "snowfox stash clean"          "Autoremove + clear apt cache"
    _help_item "snowfox stash addons"         "SnowFox add-ons (snowfox-* / git URL)"
    _help_item "snowfox stash bluetui"        "Install or update the Bluetooth TUI"
    printf '\n'

    _help_group "Settings"
    _help_item "snowfox set"                  "Terminal settings overview"
    _help_item "snowfox set gui"              "Settings picker (Rofi or terminal)"
    _help_item "snowfox bt <on|off|toggle|status>" "Bluetooth control"
    _help_item "snowfox bt boot-on|boot-off"  "Bluetooth power state at login"
    _help_item "snowfox kb list|variants|set" "Keyboard layouts & variants"
    _help_item "snowfox kb <layout> [variant]" "Apply keyboard layout"
    _help_item "snowfox lang list|set <locale>" "System language"
    _help_item "snowfox region set <locale>"  "Number/date formats only"
    _help_item "snowfox tz list|set <zone>"   "Timezone"
    _help_item "snowfox user <passwd|add|del>" "User management"
    _help_item "snowfox def <set> <key> <val>" "Default applications"
    printf '\n'

    _help_group "Snapshots"
    _help_item "snowfox snap save [name]"     "Save current config"
    _help_item "snowfox snap restore <id>"    "Restore a snapshot"
    _help_item "snowfox snap diff <id>"       "Compare snapshot to current"
    _help_item "snowfox snap delete <id>"     "Delete a snapshot"
    printf '\n'

    divider
    info "snowfox <command> --help  for details on a command"
    printf '\n'
}