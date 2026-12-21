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
#
#  Non-interactive installs: set SNOWFOX_ASSUME_YES=1 to skip
#  confirmation prompts (ask_confirm from utils.sh).
# ============================================================

if [[ -n "${_SNOWFOX_CLI_STASH_LOADED:-}" ]]; then return 0 2>/dev/null || true; fi
_SNOWFOX_CLI_STASH_LOADED=1

readonly _STASH_GITHUB_ORG="https://github.com/Xr7-Code"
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
        install|add)    _stash_dispatch_install "$@" ;;
        update|upgrade) _stash_dispatch_update "$@" ;;
        remove|rm)      _stash_dispatch_remove "$@" ;;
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
            # Do not leak meta variables into the caller's scope
            # (bash dynamic scoping would shadow locals up the stack).
            unset PKG_NAME CMD_NAME DESCRIPTION VERSION REPO_URL SRC_DIR INSTALLED_AT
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

# ── Overview & Categories ────────────────────────────────────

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
        media)   apt-cache search --names-only '^(mpv|vlc|gimp|obs-studio|yt-dlp)$' 2>/dev/null \
                     | while IFS=' - ' read -r p d; do row "$p" "$d"; done ;;
        office)  apt-cache search --names-only '^(libreoffice|onlyoffice)$' 2>/dev/null \
                     | while IFS=' - ' read -r p d; do row "$p" "$d"; done ;;
        dev)     apt-cache search --names-only '^(vscodium|geany|git)$' 2>/dev/null \
                     | while IFS=' - ' read -r p d; do row "$p" "$d"; done ;;
        privacy) apt-cache search --names-only '^(tor|torsocks|librewolf)$' 2>/dev/null \
                     | while IFS=' - ' read -r p d; do row "$p" "$d"; done ;;
        games)   apt-cache search --names-only '^(steam|gamemode|mangohud)$' 2>/dev/null \
                     | while IFS=' - ' read -r p d; do row "$p" "$d"; done ;;
        *)       err "unknown category: $cat"; return "${SNOWFOX_EXIT_ERROR:-1}" ;;
    esac
}

# ── Listing & Inspection ─────────────────────────────────────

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
            unset PKG_NAME CMD_NAME DESCRIPTION VERSION REPO_URL SRC_DIR INSTALLED_AT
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
    apt-cache search --names-only "$query" 2>/dev/null | head -n 30 | while IFS=' - ' read -r pkg desc; do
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
            [[ -n "$DESCRIPTION" ]]  && row "desc"      "$DESCRIPTION"
            [[ -n "$VERSION" ]]      && row "version"   "$VERSION"
            [[ -n "$INSTALLED_AT" ]] && row "installed" "$INSTALLED_AT"
            row_dot "status" ok "installed"
            unset PKG_NAME CMD_NAME DESCRIPTION VERSION REPO_URL SRC_DIR INSTALLED_AT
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
        found && /^ /      {print "            " substr($0,2)}
    ' | head -n 20
}

# ── Dispatchers: APT vs. Modular Repo ───────────────────────

_stash_dispatch_install() {
    local target="${1:-}"
    [[ -z "$target" ]] && { err "usage: snowfox stash install <pkg|snowfox-name|git-url>"; return "${SNOWFOX_EXIT_ERROR:-1}"; }
    if [[ -n "${2:-}" ]]; then
        err "too many arguments: only one target allowed (got: $*)"
        return "${SNOWFOX_EXIT_ERROR:-1}"
    fi

    if _stash_is_repo_target "$target"; then
        _stash_install_repo "$target"
    else
        _stash_install_apt "$target"
    fi
}

_stash_dispatch_update() {
    local target="${1:-}"
    if [[ -n "${2:-}" ]]; then
        err "too many arguments: only one target allowed (got: $*)"
        return "${SNOWFOX_EXIT_ERROR:-1}"
    fi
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
    if [[ -n "${2:-}" ]]; then
        err "too many arguments: only one target allowed (got: $*)"
        return "${SNOWFOX_EXIT_ERROR:-1}"
    fi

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
    if DEBIAN_FRONTEND=noninteractive run_spin "installing $pkg" apt-get install -y "$pkg"; then
        ok "$pkg installed"
    else
        return "${SNOWFOX_EXIT_ERROR:-1}"
    fi
}

_stash_remove_apt() {
    local pkg="$1"
    _stash_require_root "remove $pkg" || return "${SNOWFOX_EXIT_ERROR:-1}"
    header "snowfox stash remove $pkg"
    if DEBIAN_FRONTEND=noninteractive run_spin "removing $pkg" apt-get remove --purge -y "$pkg"; then
        ok "$pkg removed"
    else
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

    # 0. Security: confirm third-party code execution on fresh installs
    if [[ ! -d "$src_dir/.git" ]]; then
        if ! ask_confirm "Run install.sh from $repo_url as root (third-party code)?"; then
            err "aborted — set SNOWFOX_ASSUME_YES=1 for non-interactive installs"
            return "${SNOWFOX_EXIT_ERROR:-1}"
        fi
    fi

    # 1. Clone or update repository (shallow-safe: fetch + reset, no ff-only pull)
    if [[ -d "$src_dir/.git" ]]; then
        info "updating source in $src_dir"
        if ! git -C "$src_dir" fetch --depth 1 origin HEAD; then
            err "git fetch failed for $pkg_name"
            return "${SNOWFOX_EXIT_NETWORK:-75}"
        fi
        if ! git -C "$src_dir" reset --hard FETCH_HEAD >/dev/null; then
            err "git reset failed for $pkg_name"
            return "${SNOWFOX_EXIT_ERROR:-1}"
        fi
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
        unset PKG_NAME CMD_NAME DESCRIPTION VERSION REPO_URL SRC_DIR INSTALLED_AT
    fi

    # 6. Write registry entry (values are shell-quoted so sourcing stays safe)
    {
        printf 'PKG_NAME=%q\n'   "$pkg_name"
        printf 'CMD_NAME=%q\n'   "$cmd_name"
        printf 'DESCRIPTION=%q\n' "$description"
        printf 'VERSION=%q\n'    "$version"
        printf 'REPO_URL=%q\n'   "$repo_url"
        printf 'SRC_DIR=%q\n'    "$src_dir"
        printf 'INSTALLED_AT=%q\n' "$(date -Iseconds)"
    } > "$_STASH_STATE_DIR/${pkg_name}.meta"

    # 7. Source optional plugin hook provided by the repo
    if [[ -f "$src_dir/plugin.sh" ]]; then
        info "loading plugin hook for $pkg_name..."
        # shellcheck disable=SC1090
        source "$src_dir/plugin.sh" || warn "plugin.sh returned non-zero"
    fi

    ok "$pkg_name installed  →  snowfox $cmd_name"
}

# ── Remove a Modular Repo Add-on ────────────────────────────

_stash_remove_repo() {
    local target="$1"
    _stash_require_root "remove $target" || return "${SNOWFOX_EXIT_ERROR:-1}"

    local resolved pkg_name
    resolved="$(_stash_resolve_repo "$target")"
    pkg_name="${resolved%%|*}"

    local src_dir="$_STASH_SRC_BASE/$pkg_name"
    local meta_file="$_STASH_STATE_DIR/${pkg_name}.meta"

    # Reload cmd_name from stored meta so we can clean up the plugin file
    local cmd_name="${pkg_name#snowfox-}"
    if [[ -f "$meta_file" ]]; then
        local CMD_NAME="" SRC_DIR=""
        # shellcheck disable=SC1090
        source "$meta_file"
        cmd_name="${CMD_NAME:-$cmd_name}"
        src_dir="${SRC_DIR:-$src_dir}"
        unset PKG_NAME CMD_NAME DESCRIPTION VERSION REPO_URL SRC_DIR INSTALLED_AT
    fi

    header "snowfox stash remove $pkg_name"

    if ! ask_confirm "Remove $pkg_name completely?"; then
        info "aborted"
        return 0
    fi

    # 1. Run repo's own uninstall hook if provided
    if [[ -f "$src_dir/uninstall.sh" ]]; then
        info "running uninstall.sh for $pkg_name..."
        _stash_export_env "$pkg_name" "$src_dir"
        ( cd "$src_dir" && bash uninstall.sh ) || warn "uninstall.sh returned non-zero"
    fi

    # 2. Remove managed binary and plugin
    rm -f "$_STASH_BIN_DIR/$pkg_name"
    rm -f "$_STASH_PLUGIN_DIR/${cmd_name}.sh"

    # 3. Remove source directory and registry entry
    rm -rf "$src_dir"
    rm -f  "$meta_file"

    ok "$pkg_name removed"
}

# ── Update All Modular Repo Add-ons ─────────────────────────

_stash_update_all_repos() {
    header "snowfox stash update — all add-ons"
    local count=0 failed=0

    if [[ ! -d "$_STASH_STATE_DIR" ]]; then
        info "no managed add-ons installed"
        return 0
    fi

    for meta in "$_STASH_STATE_DIR"/*.meta; do
        [[ -f "$meta" ]] || continue
        local meta_pkg=""
        PKG_NAME=""
        # shellcheck disable=SC1090
        source "$meta"
        meta_pkg="$PKG_NAME"
        unset PKG_NAME CMD_NAME DESCRIPTION VERSION REPO_URL SRC_DIR INSTALLED_AT
        [[ -z "$meta_pkg" ]] && continue
        info "update $meta_pkg..."
        if _stash_install_repo "$meta_pkg"; then
            count=$((count + 1))
        else
            err "update failed for $meta_pkg"
            failed=$((failed + 1))
        fi
    done

    [[ $count -eq 0 && $failed -eq 0 ]] && info "no managed add-ons installed"
    if [[ $failed -gt 0 ]]; then
        warn "$failed of $((count + failed)) add-on update(s) failed"
        return "${SNOWFOX_EXIT_ERROR:-1}"
    fi
    ok "$count add-on(s) up to date"
}
