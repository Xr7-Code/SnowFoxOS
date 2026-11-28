#!/usr/bin/env bash
# ============================================================
#  SnowFoxOS v4 — CLI: stash (Modular Package & Repo Manager)
# ============================================================
#  Supports both standard APT packages AND external SnowFox
#  add-on repositories (snowfox-* or full git URLs).
#
#  How repo packages work:
#   - Installed repos live in: /usr/local/share/snowfox/stash/<name>
#   - Registry metadata in:    /var/lib/snowfox/stash/<name>.meta
#   - Each repo provides its own executable `install.sh` (and
#     optional `uninstall.sh` / `plugin.sh` / `snowfox.meta`).
# ============================================================

if [[ -n "${_SNOWFOX_CLI_STASH_LOADED:-}" ]]; then return 0 2>/dev/null || true; fi
_SNOWFOX_CLI_STASH_LOADED=1

readonly _STASH_GITHUB_ORG="[https://github.com/Xr7-Code](https://github.com/Xr7-Code)"
readonly _STASH_SRC_BASE="/usr/local/share/snowfox/stash"
readonly _STASH_STATE_DIR="/var/lib/snowfox/stash"
readonly _STASH_BIN_DIR="/usr/local/bin"
readonly _STASH_PLUGIN_DIR="/usr/local/lib/snowfox/plugins"

cmd_stash() {
    local sub="${1:-}"; shift || true
    case "$sub" in
        "")             _stash_categories ;;
        list|ls)        _stash_list_installed ;;
        find|search)    _stash_find "${1:-}" ;;
        info)           _stash_info "${1:-}" ;;
        install|add)    _stash_dispatch_install "${1:-}" ;;
        update|upgrade) _stash_dispatch_update "${1:-}" ;;
        remove|rm)      _stash_dispatch_remove "${1:-}" ;;
        addons|plugins) _stash_list_addons ;;
        browser)        _stash_browser ;;
        *)              _stash_category "$sub" ;;
    esac
}

# ── Helpers for resolving SnowFox Repo Targets ──────────────

_stash_is_repo_target() {
    local target="$1"
    [[ "$target" == snowfox-* || "$target" == http://* || "$target" == https://* || "$target" == git@* ]]
}

_stash_resolve_repo() {
    local target="$1"
    local pkg_name repo_url

    if [[ "$target" == http://* || "$target" == https://* || "$target" == git@* ]]; then
        repo_url="$target"
        pkg_name="$(basename "${target%.git}")"
    else
        pkg_name="$target"
        if [[ -f "$_STASH_STATE_DIR/${pkg_name}.meta" ]]; then
            # shellcheck disable=SC1090
            source "$_STASH_STATE_DIR/${pkg_name}.meta"
            repo_url="${REPO_URL:-$_STASH_GITHUB_ORG/${pkg_name}.git}"
        else
            repo_url="$_STASH_GITHUB_ORG/${pkg_name}.git"
        fi
    fi

    printf '%s|%s\n' "$pkg_name" "$repo_url"
}

_stash_require_root() {
    if [[ $EUID -ne 0 ]]; then
        err "this command must be run as root (try: sudo snowfox stash $*)"
        return 1
    fi
    return 0
}

_stash_export_env() {
    local pkg_name="$1"
    local src_dir="$2"
    local real_user="${SUDO_USER:-$(id -un)}"
    local real_home
    real_home="$(getent passwd "$real_user" 2>/dev/null | cut -d: -f6)"

    export SNOWFOX_PKG_NAME="$pkg_name"
    export SNOWFOX_SRC_DIR="$src_dir"
    export SNOWFOX_BIN_DIR="$_STASH_BIN_DIR"
    export SNOWFOX_PLUGIN_DIR="$_STASH_PLUGIN_DIR"
    export SNOWFOX_REAL_USER="$real_user"
    export SNOWFOX_REAL_HOME="${real_home:-/root}"
}

# ── Overview & Categories ───────────────────────────────────

_stash_categories() {
    header "snowfox stash"
    row "browser"    "Firefox ESR, Chromium, LibreWolf, Zen, Brave, qutebrowser"
    row "media"      "mpv, vlc, gimp, obs-studio, yt-dlp"
    row "office"     "libreoffice, onlyoffice-desktopeditors"
    row "dev"        "vscodium, geany, git"
    row "privacy"    "tor, torsocks, librewolf"
    row "games"      "steam, gamemode, mangohud"
    row "addons"     "Installed & available snowfox-* modular extensions"
    echo ""
    info "snowfox stash install <pkg|snowfox-name|git-url>"
    info "snowfox stash update [snowfox-name]   update add-ons"
    info "snowfox stash remove <pkg|snowfox-name>"
    info "snowfox stash addons                  list installed SnowFox add-ons"
}

_stash_browser() {
    header "snowfox stash browser"
    info "v4 default: Firefox ESR (§3b)"
    info "  sudo apt install firefox-esr"
    info "Alternatives:"
    info "  LibreWolf    → snowfox stash install librewolf"
    info "  Chromium     → snowfox stash install chromium"
    info "  Brave        → requires own repo (snowfox stash info brave-browser)"
    info "  Zen Browser  → manual (AppImage)"
    info "  qutebrowser  → snowfox stash install qutebrowser"
}

_stash_category() {
    local cat="$1"
    header "snowfox stash $cat"
    case "$cat" in
        browser) _stash_browser ;;
        addons)  _stash_list_addons ;;
        media)   apt-cache search '^(mpv|vlc|gimp|obs-studio|yt-dlp)' 2>/dev/null | while IFS=' - ' read -r p d; do row "$p" "$d"; done ;;
        office)  apt-cache search '^(libreoffice|onlyoffice)' 2>/dev/null | while IFS=' - ' read -r p d; do row "$p" "$d"; done ;;
        dev)     apt-cache search '^(vscodium|geany|git)$' 2>/dev/null | while IFS=' - ' read -r p d; do row "$p" "$d"; done ;;
        privacy) apt-cache search '^(tor|torsocks|librewolf)' 2>/dev/null | while IFS=' - ' read -r p d; do row "$p" "$d"; done ;;
        games)   apt-cache search '^(steam|gamemode|mangohud)' 2>/dev/null | while IFS=' - ' read -r p d; do row "$p" "$d"; done ;;
        *) err "unknown category: $cat"; return "${SNOWFOX_EXIT_ERROR:-1}" ;;
    esac
}

# ── Listing & Inspection ────────────────────────────────────

_stash_list_addons() {
    header "snowfox stash addons"
    local found=0

    if [[ -d "$_STASH_STATE_DIR" ]]; then
        for meta in "$_STASH_STATE_DIR"/*.meta; do
            [[ -f "$meta" ]] || continue
            found=1
            local PKG_NAME="" CMD_NAME="" DESCRIPTION="" VERSION="" REPO_URL=""
            # shellcheck disable=SC1090
            source "$meta"
            local cmd_hint="snowfox ${CMD_NAME:-${PKG_NAME#snowfox-}}"
            row_dot "$PKG_NAME" ok "${DESCRIPTION:-$REPO_URL}  [$cmd_hint]"
        done
    fi

    for bin in "$_STASH_BIN_DIR"/snowfox-*; do
        [[ -x "$bin" ]] || continue
        local bname
        bname="$(basename "$bin")"
        if [[ ! -f "$_STASH_STATE_DIR/${bname}.meta" ]]; then
            found=1
            row_dot "$bname" ok "external binary ($bin)  [snowfox ${bname#snowfox-}]"
        fi
    done

    if [[ $found -eq 0 ]]; then
        info "no SnowFox add-ons installed yet"
        info "example: sudo snowfox stash install snowfox-ai"
    fi
}

_stash_list_installed() {
    header "snowfox stash list — SnowFox Add-ons"
    _stash_list_addons

    header "snowfox stash list — APT Packages"
    local list
    list=$(apt-mark showmanual 2>/dev/null)
    if [[ -z "$list" ]]; then
        info "no manually installed apt packages"
        return 0
    fi
    printf '%s\n' "$list" | while IFS= read -r p; do
        row "$p" ""
    done
}

_stash_find() {
    local query="${1:-}"
    [[ -z "$query" ]] && { err "usage: snowfox stash find <query>"; return "${SNOWFOX_EXIT_ERROR:-1}"; }
    header "snowfox stash find $query"
    apt-cache search "$query" 2>/dev/null | head -n 30 | while IFS=' - ' read -r pkg desc; do
        row "$pkg" "$desc"
    done
}

_stash_info() {
    local target="${1:-}"
    [[ -z "$target" ]] && { err "usage: snowfox stash info <package|snowfox-addon>"; return "${SNOWFOX_EXIT_ERROR:-1}"; }

    if _stash_is_repo_target "$target"; then
        local resolved pkg_name repo_url
        resolved="$(_stash_resolve_repo "$target")"
        pkg_name="${resolved%%|*}"
        repo_url="${resolved#*|}"

        header "snowfox stash info $pkg_name"
        row "type"    "SnowFox modular add-on"
        row "repo"    "$repo_url"
        row "source"  "$_STASH_SRC_BASE/$pkg_name"
        row "command" "snowfox ${pkg_name#snowfox-}"

        if [[ -f "$_STASH_STATE_DIR/${pkg_name}.meta" ]]; then
            local DESCRIPTION="" VERSION="" INSTALLED_AT=""
            # shellcheck disable=SC1090
            source "$_STASH_STATE_DIR/${pkg_name}.meta"
            [[ -n "$DESCRIPTION" ]]  && row "desc" "$DESCRIPTION"
            [[ -n "$VERSION" ]]      && row "version" "$VERSION"
            [[ -n "$INSTALLED_AT" ]] && row "installed" "$INSTALLED_AT"
            row_dot "status" ok "installed"
        elif command -v "$pkg_name" >/dev/null 2>&1; then
            row_dot "status" ok "installed (unmanaged binary)"
        else
            row_dot "status" err "not installed (install with: sudo snowfox stash install $target)"
        fi
        return 0
    fi

    header "snowfox stash info $target"
    apt-cache show "$target" 2>/dev/null | awk '
        /^Package:/        {print "  package:  " $2}
        /^Version:/        {print "  version:  " $2}
        /^Installed-Size:/ {print "  size:     " $2 " KB"}
        /^Description:/    {found=1; print "  desc:     " substr($0,14); next}
        found && /^ /     {print "            " substr($0,2)}
    ' | head -n 20
}

# ── Dispatchers: APT vs. Modular Repo ───────────────────────

_stash_dispatch_install() {
    local target="${1:-}"
    [[ -z "$target" ]] && { err "usage: snowfox stash install <pkg|snowfox-name|git-url>"; return "${SNOWFOX_EXIT_ERROR:-1}"; }

    if _stash_is_repo_target "$target"; then
        _stash_install_repo "$target"
    else
        _stash_install_apt "$target"
    fi
}

_stash_dispatch_update() {
    local target="${1:-}"
    if [[ -z "$target" ]]; then
        _stash_update_all_repos
    elif _stash_is_repo_target "$target"; then
        _stash_install_repo "$target"
    else
        _stash_require_root "update $target" || return "${SNOWFOX_EXIT_ERROR:-1}"
        apt-get update && apt-get install --only-upgrade -y "$target"
    fi
}

_stash_dispatch_remove() {
    local target="${1:-}"
    [[ -z "$target" ]] && { err "usage: snowfox stash remove <pkg|snowfox-name>"; return "${SNOWFOX_EXIT_ERROR:-1}"; }

    if _stash_is_repo_target "$target" || [[ -f "$_STASH_STATE_DIR/${target}.meta" ]]; then
        _stash_remove_repo "$target"
    else
        _stash_remove_apt "$target"
    fi
}

# ── Standard APT Install / Remove ───────────────────────────

_stash_install_apt() {
    local pkg="$1"
    _stash_require_root "install $pkg" || return "${SNOWFOX_EXIT_ERROR:-1}"
    header "snowfox stash install $pkg"
    if apt-get install -y "$pkg"; then
        ok "$pkg installed"
    else
        err "$pkg install failed"
        return "${SNOWFOX_EXIT_ERROR:-1}"
    fi
}

_stash_remove_apt() {
    local pkg="$1"
    _stash_require_root "remove $pkg" || return "${SNOWFOX_EXIT_ERROR:-1}"
    header "snowfox stash remove $pkg"
    if apt-get remove --purge -y "$pkg"; then
        ok "$pkg removed"
    else
        err "$pkg remove failed"
        return "${SNOWFOX_EXIT_ERROR:-1}"
    fi
}

# ── Modular SnowFox Repository Engine ───────────────────────

_stash_install_repo() {
    local target="$1"
    _stash_require_root "install $target" || return "${SNOWFOX_EXIT_ERROR:-1}"

    if ! command -v git >/dev/null 2>&1; then
        err "git not found — install with: sudo apt-get install git"
        return "${SNOWFOX_EXIT_ERROR:-1}"
    fi

    local resolved pkg_name repo_url
    resolved="$(_stash_resolve_repo "$target")"
    pkg_name="${resolved%%|*}"
    repo_url="${resolved#*|}"

    local src_dir="$_STASH_SRC_BASE/$pkg_name"
    header "snowfox stash install $pkg_name"

    # 1. Clone or pull repository
    if [[ -d "$src_dir/.git" ]]; then
        info "updating source in $src_dir"
        git -C "$src_dir" pull --ff-only \
            || { err "git pull failed for $pkg_name"; return "${SNOWFOX_EXIT_ERROR:-1}"; }
    else
        info "cloning $repo_url → $src_dir"
        mkdir -p "$_STASH_SRC_BASE"
        git clone --depth 1 "$repo_url" "$src_dir" \
            || { err "git clone failed (check repo name or network)"; return "${SNOWFOX_EXIT_NETWORK:-75}"; }
    fi

    # 2. Verify repository provides an installer (install.sh or fallback build.sh)
    local installer=""
    if [[ -f "$src_dir/install.sh" ]]; then
        installer="$src_dir/install.sh"
    elif [[ -f "$src_dir/build.sh" ]]; then
        installer="$src_dir/build.sh"
    else
        err "$pkg_name has no install.sh (or build.sh) — cannot install automatically"
        return "${SNOWFOX_EXIT_ERROR:-1}"
    fi

    [[ -x "$installer" ]] || chmod +x "$installer"

    # 3. Prepare environment and run repo's own install.sh
    mkdir -p "$_STASH_BIN_DIR" "$_STASH_PLUGIN_DIR" "$_STASH_STATE_DIR"
    _stash_export_env "$pkg_name" "$src_dir"

    info "executing $(basename "$installer") for $pkg_name..."
    if ! ( cd "$src_dir" && "$installer" ); then
        err "$pkg_name installation script failed"
        return "${SNOWFOX_EXIT_ERROR:-1}"
    fi

    # 4. Fallback auto-install if legacy build.sh produced a binary without copying it
    if [[ "$(basename "$installer")" == "build.sh" && ! -x "$_STASH_BIN_DIR/$pkg_name" ]]; then
        local built_bin
        built_bin="$(find "$src_dir" -maxdepth 3 -type f -name "$pkg_name" -perm -u+x | head -n1)"
        if [[ -n "$built_bin" ]]; then
            install -m 0755 "$built_bin" "$_STASH_BIN_DIR/$pkg_name"
            ok "installed binary to $_STASH_BIN_DIR/$pkg_name"
        fi
    fi

    # 5. Read optional metadata from repo (snowfox.meta) & register in state DB
    local cmd_name="${pkg_name#snowfox-}"
    local description=""
    local version
    version="$(git -C "$src_dir" rev-parse --short HEAD 2>/dev/null || echo "unknown")"

    if [[ -f "$src_dir/snowfox.meta" ]]; then
        # shellcheck disable=SC1090
        source "$src_dir/snowfox.meta"
        cmd_name="${CMD_NAME:-$cmd_name}"
        description="${DESCRIPTION:-}"
        version="${VERSION:-$version}"
    fi

    cat > "$_STASH_STATE_DIR/${pkg_name}.meta" <<EOF ! " "$PKG_NAME" "$_STASH_BIN_DIR/$pkg_name" "$_STASH_PLUGIN_DIR/${cmd_name}.sh" "$_STASH_STATE_DIR" "$_STASH_STATE_DIR"/*.meta; "$confirm"="~" "$meta" "$meta_file" "$pkg_name "$pkg_name" "$src_dir" "$src_dir/uninstall.sh" "${SNOWFOX_EXIT_ERROR:-1}" "${_SNOWFOX_CLI_HELP_LOADED:-}" "aborted"; "no "remove "removed "run: "running "snowfox "uninstall.sh "unregistered "update" #="===========================================================" #!/usr/bin/env ### $_STASH_BIN_DIR/$pkg_name" $_STASH_PLUGIN_DIR/${cmd_name}.sh" $cmd_name" $count $pkg_name $pkg_name" $pkg_name..." $src_dir" $target" $target")" && ( (Dynamische (all (binary, ) + +x --- -d -e -eq -f -n -rf -rp -x 0 0; 1)) 1. 2 2. 3. CLI: CMD_NAME DESCRIPTION="$description" EOF Hilfe-Sektion) INSTALLED_AT="$(date -Iseconds)" PKG_NAME REPO_URL="$repo_url" Run SRC_DIR SnowFox SnowFoxOS Standard VERSION="$version" [[ [y/N] ]] ]]; ^[Yy]$ _stash_export_env _stash_install_repo _stash_remove_repo() _stash_require_root _stash_update_all_repos() ``` ```bash `cli/help.sh` add-ons add-ons)" and bash cd chmod cleanup cmd_name="${CMD_NAME:-$cmd_name}" completely? confirm continue count="$((count" dir, disable="SC1090" do done err fi for header help hook hook, if in info installed installed" is local managed meta meta) meta_file="$_STASH_STATE_DIR/${pkg_name}.meta" non-zero" not ok own pkg_name="${resolved%%|*}" plugin provided read registered" registry remove repo's resolved="$(_stash_resolve_repo " return returned rm shellcheck snowfox source src_dir="${SRC_DIR:-$src_dir}" stash target="$1" then uninstall.sh update v4 warn { || } —>/dev/null || true; fi
_SNOWFOX_CLI_HELP_LOADED=1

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
    _help_item "snowfox wallpaper auto <img>" "Generate theme from image"
    printf '\n'

    _help_group "Stash — Package & Add-on Manager"
    _help_item "snowfox stash"                "Show categories"
    _help_item "snowfox stash <category>"     "List packages in category"
    _help_item "snowfox stash find <query>"   "Search apt"
    _help_item "snowfox stash install <target>" "Install apt pkg or snowfox-* repo"
    _help_item "snowfox stash update [addon]" "Update installed SnowFox add-ons"
    _help_item "snowfox stash addons"         "List installed SnowFox add-ons"
    _help_item "snowfox stash list"           "List all installed apps & add-ons"
    _help_item "snowfox stash remove <target>" "Remove apt pkg or snowfox-* add-on"
    printf '\n'

    _help_group "Settings"
    _help_item "snowfox set"                  "Terminal settings overview"
    _help_item "snowfox set gui"              "Rofi settings menu"
    _help_item "snowfox bt <on|off|toggle>"   "Bluetooth control"
    _help_item "snowfox kb <layout>"          "Keyboard layout"
    _help_item "snowfox lang <locale>"        "System language"
    _help_item "snowfox tz <zone>"            "Timezone"
    _help_item "snowfox user <passwd|add|del>" "User management"
    _help_item "snowfox def <set> <key> <val>" "Default applications"
    printf '\n'

    _help_group "Snapshots"
    _help_item "snowfox snap save [name]"     "Save current config"
    _help_item "snowfox snap restore <id>"    "Restore a snapshot"
    _help_item "snowfox snap diff <id>"       "Compare snapshot to current"
    _help_item "snowfox snap delete <id>"     "Delete a snapshot"
    printf '\n'

    # ── Dynamic Add-ons section (auto-discovered from stash) ──
    local state_dir="/var/lib/snowfox/stash"
    local bin_dir="/usr/local/bin"
    local has_addons=0

    if compgen -G "$state_dir/*.meta" >/dev/null 2>&1 || compgen -G "$bin_dir/snowfox-*" >/dev/null 2>&1; then
        _help_group "Installed Add-ons"

        if [[ -d "$state_dir" ]]; then
            for meta in "$state_dir"/*.meta; do
                [[ -f "$meta" ]] || continue
                has_addons=1
                local PKG_NAME="" CMD_NAME="" DESCRIPTION=""
                # shellcheck disable=SC1090
                source "$meta"
                local cmd_label="snowfox ${CMD_NAME:-${PKG_NAME#snowfox-}}"
                _help_item "$cmd_label" "${DESCRIPTION:-Installed via stash ($PKG_NAME)}"
            done
        fi

        for bin in "$bin_dir"/snowfox-*; do
            [[ -x "$bin" ]] || continue
            local bname
            bname="$(basename "$bin")"
            if [[ ! -f "$state_dir/${bname}.meta" ]]; then
                has_addons=1
                _help_item "snowfox ${bname#snowfox-}" "External add-on ($bname)"
            fi
        done

        [[ $has_addons -eq 1 ]] && printf '\n'
    fi

    divider
    info "snowfox <command> --help  for details on a command"
    printf '\n'
}
