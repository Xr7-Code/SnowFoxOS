#!/usr/bin/env bash
# ============================================================
#  SnowFoxOS v4 — bash completion (Modular Core + Dynamic Add-ons)
# ============================================================

_snowfox_dynamic_addons() {
    local state_dir="/var/lib/snowfox/stash"
    local plugin_dir="/usr/local/lib/snowfox/plugins"
    local bin_dir="/usr/local/bin"

    if [[ -d "$state_dir" ]]; then
        local meta PKG_NAME CMD_NAME
        for meta in "$state_dir"/*.meta; do
            [[ -f "$meta" ]] || continue
            PKG_NAME=""
            CMD_NAME=""
            # shellcheck disable=SC1090
            source "$meta"
            printf '%s\n' "${CMD_NAME:-${PKG_NAME#snowfox-}}"
        done
    fi

    if [[ -d "$plugin_dir" ]]; then
        local p
        for p in "$plugin_dir"/*.sh; do
            [[ -f "$p" ]] || continue
            basename "${p%.sh}"
        done
    fi

    if [[ -d "$bin_dir" ]]; then
        local b bname
        for b in "$bin_dir"/snowfox-*; do
            [[ -x "$b" ]] || continue
            bname="$(basename "$b")"
            printf '%s\n' "${bname#snowfox-}"
        done
    fi
}

_snowfox_installed_packages() {
    local state_dir="/var/lib/snowfox/stash"
    local bin_dir="/usr/local/bin"

    if [[ -d "$state_dir" ]]; then
        local meta
        for meta in "$state_dir"/*.meta; do
            [[ -f "$meta" ]] || continue
            basename "${meta%.meta}"
        done
    fi

    if [[ -d "$bin_dir" ]]; then
        local b
        for b in "$bin_dir"/snowfox-*; do
            [[ -x "$b" ]] || continue
            basename "$b"
        done
    fi
}

_snowfox_commands() {
    printf '%s\n' \
        help status update profile doctor reset \
        gpu kill air audit \
        stream download fetch \
        auto layout web app \
        stash theme wallpaper \
        set bt kb lang region tz user def \
        snap
    _snowfox_dynamic_addons | sort -u
}

_snowfox_aliases() {
    printf '%s\n' h st up prof doc rst wall lay dl
}

_snowfox_complete() {
    local cur prev
    cur="${COMP_WORDS[COMP_CWORD]}"
    prev="${COMP_WORDS[COMP_CWORD-1]}"

    if [[ $COMP_CWORD -eq 1 ]]; then
        mapfile -t COMPREPLY < <(compgen -W "$(_snowfox_commands) $(_snowfox_aliases)" -- "$cur")
        return 0
    fi

    case "$prev" in
        theme)
            mapfile -t COMPREPLY < <(compgen -W "list show gui color check reset $(ls "$HOME/.config/snowfox/themes" 2>/dev/null | sed 's/\.theme$//')" -- "$cur")
            ;;
        wallpaper)
            mapfile -t COMPREPLY < <(compgen -W "list set auto gui" -- "$cur")
            ;;
        profile)
            mapfile -t COMPREPLY < <(compgen -W "balanced performance battery privacy" -- "$cur")
            ;;
        kill)
            mapfile -t COMPREPLY < <(compgen -W "mic cam all restore status" -- "$cur")
            ;;
        air)
            mapfile -t COMPREPLY < <(compgen -W "on off status" -- "$cur")
            ;;
        audit)
            mapfile -t COMPREPLY < <(compgen -W "live once snapshot" -- "$cur")
            ;;
        bt)
            mapfile -t COMPREPLY < <(compgen -W "on off toggle status boot-on boot-off boot-apply" -- "$cur")
            ;;
        kb)
            mapfile -t COMPREPLY < <(compgen -W "list variants set $(localectl list-x11-keymap-layouts 2>/dev/null)" -- "$cur")
            ;;
        lang)
            mapfile -t COMPREPLY < <(compgen -W "list set $(locale -a 2>/dev/null | grep -vE '^(C|POSIX)(\.|$)')" -- "$cur")
            ;;
        region)
            mapfile -t COMPREPLY < <(compgen -W "set" -- "$cur")
            ;;
        tz)
            mapfile -t COMPREPLY < <(compgen -W "list set $(timedatectl list-timezones 2>/dev/null)" -- "$cur")
            ;;
        layout)
            mapfile -t COMPREPLY < <(compgen -W "tiling floating" -- "$cur")
            ;;
        stash)
            mapfile -t COMPREPLY < <(compgen -W "browser media office dev privacy games addons list find info install upgrade update remove bluetui" -- "$cur")
            ;;
        install|add)
            if [[ "${COMP_WORDS[1]:-}" == "stash" ]]; then
                mapfile -t COMPREPLY < <(compgen -W "bluetui" -- "$cur")
            fi
            ;;
        remove|rm|update|upgrade|info)
            if [[ "${COMP_WORDS[1]:-}" == "stash" ]]; then
                mapfile -t COMPREPLY < <(compgen -W "$(_snowfox_installed_packages | sort -u) bluetui" -- "$cur")
            fi
            ;;
        snap)
            mapfile -t COMPREPLY < <(compgen -W "list save restore diff delete" -- "$cur")
            ;;
        status)
            mapfile -t COMPREPLY < <(compgen -W "battery" -- "$cur")
            ;;
        download)
            COMPREPLY=()
            ;;
        *) ;;
    esac
    return 0
}

complete -F _snowfox_complete snowfox
