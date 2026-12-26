#!/usr/bin/env bash
# ============================================================
#  SnowFoxOS v4 — CLI: stash (package manager front-end)
# ============================================================
#  Front-end for APT (Debian 12 repositories only) and for
#  external SnowFox add-on repositories (snowfox-* or git URLs).
#  It never recommends software: it searches, inspects, installs
#  and removes what the user names, and only what really exists in
#  the configured repositories.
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

# bluetui is not in Debian 12: prebuilt binary from the upstream GitHub release.
# Fallback pin, used when the release lookup fails and lib/checksums.sh is absent.
readonly _STASH_BLUETUI_DESKTOP="/usr/local/share/applications/bluetui.desktop"
readonly _STASH_BLUETUI_REPO="pythops/bluetui"
readonly _STASH_BLUETUI_ASSET="bluetui-x86_64-linux-musl"
readonly _STASH_BLUETUI_PIN_VERSION="v0.8.2"
readonly _STASH_BLUETUI_PIN_SHA256="b476ee473cb4f7a48cd75d440e991bedc835ff5ac704aac1f1992f8e826222fd"

cmd_stash() {
    local -a args=()
    local a
    for a in "$@"; do
        case "$a" in
            -y|--yes) export SNOWFOX_ASSUME_YES=1 ;;
            *)        args+=("$a") ;;
        esac
    done
    set -- "${args[@]}"

    local sub="${1:-}"; shift || true
    case "$sub" in
        "")                    _stash_overview ;;
        list|ls)               _stash_list_installed "${1:-}" ;;
        find|search)           _stash_find "$@" ;;
        info|show)             _stash_info "${1:-}" ;;
        install|add)           _stash_dispatch_install "$@" ;;
        update|upgrade)        _stash_dispatch_update "$@" ;;
        remove|rm|uninstall)   _stash_dispatch_remove "$@" ;;
        clean)                 _stash_clean ;;
        bluetui)               _stash_bluetui_sync ;;
        addons|plugins)        _stash_list_addons ;;
        -h|--help|help)        cmd_help_topic stash ;;
        *)
            err "unknown stash command: $sub"
            info "try: snowfox stash --help"
            return "${SNOWFOX_EXIT_ERROR:-1}"
            ;;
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

# ── Overview ─────────────────────────────────────────────────

_stash_overview() {
    header "snowfox stash"
    local manual addons=0 upgradable
    manual="$(apt-mark showmanual 2>/dev/null | wc -l)"
    [[ -d "$_STASH_STATE_DIR" ]] && addons="$(find "$_STASH_STATE_DIR" -maxdepth 1 -name '*.meta' 2>/dev/null | wc -l)"
    upgradable="$(apt list --upgradable 2>/dev/null | grep -c upgradable)"
    row "installed (manual)" "$manual packages"
    row "SnowFox add-ons"    "$addons"
    row "upgradable"         "$upgradable (as of the last apt update)"
    printf '\n'
    hint "find <query>      search the Debian repositories"
    hint "info <name>       details, version, size, dependencies"
    hint "install <name>    install (shows download size first)"
    hint "remove <name>     remove incl. configuration"
    hint "list              what you installed yourself"
    hint "upgrade [name]    upgrade everything, or one package"
    hint "clean             remove unneeded packages and the apt cache"
    hint "addons            SnowFox add-ons (snowfox-* or git URL)"
    hint "bluetui           install or update the Bluetooth TUI"
}

# Candidate version of an apt package; empty if it does not exist (or is virtual).
_stash_candidate() {
    local c
    c="$(LC_ALL=C apt-cache policy "$1" 2>/dev/null | awk '/Candidate:/ {print $2; exit}')"
    [[ -n "$c" && "$c" != "(none)" ]] && printf '%s' "$c"
}

_stash_is_installed() {
    dpkg-query -W -f='${Status}' "$1" 2>/dev/null | grep -q "install ok installed"
}

# "not found" message with the closest real names — never guessed names.
_stash_not_found() {
    local pkg="$1" near
    err "$pkg: not available in the configured Debian repositories"
    near="$(apt-cache search --names-only "$pkg" 2>/dev/null | awk '{print $1}' | head -n 5 | tr '\n' ' ')"
    [[ -n "$near" ]] && info "similar: $near"
    info "search: snowfox stash find <query>"
}

# ── Listing & Inspection ─────────────────────────────────────

_stash_list_addons() {
    header "snowfox stash addons"
    _stash_list_addons_body
}

_stash_list_addons_body() {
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
        info "add-ons: sudo snowfox stash install snowfox-<name>  (or a git URL)"
    fi
}

_stash_list_installed() {
    local filter="${1:-}"
    header "snowfox stash list — SnowFox add-ons"
    _stash_list_addons_body

    header "snowfox stash list — packages you installed"
    local -a pk=()
    mapfile -t pk < <(apt-mark showmanual 2>/dev/null | sort)
    if [[ ${#pk[@]} -eq 0 ]]; then
        info "no manually installed apt packages"
        return 0
    fi
    local p v d n=0
    for p in "${pk[@]}"; do
        [[ -n "$filter" && "$p" != *"$filter"* ]] && continue
        v="$(dpkg-query -W -f='${Version}' "$p" 2>/dev/null | cut -c1-16)"
        d="$(dpkg-query -W -f='${binary:Summary}' "$p" 2>/dev/null | cut -c1-48)"
        printf '  %s%-26s%s %s%-16s%s %s%s%s\n' "$FG" "$p" "$RESET" "$FG_DIM" "$v" "$RESET" "$FG_DIM" "$d" "$RESET"
        n=$((n + 1))
    done
    divider
    info "$n packages${filter:+ matching \"$filter\"}"
}

_stash_find() {
    local query="$*"
    [[ -z "$query" ]] && { err "usage: snowfox stash find <query>"; return "${SNOWFOX_EXIT_ERROR:-1}"; }
    header "snowfox stash find $query"
    local out n=0 pkg desc cand mark
    # names first, then descriptions; only packages with an installable candidate
    out="$( { apt-cache search --names-only -- "$query" 2>/dev/null
              apt-cache search -- "$query" 2>/dev/null; } | awk '!seen[$1]++' )"
    while IFS= read -r line; do
        [[ -z "$line" ]] && continue
        pkg="${line%% - *}"; desc="${line#* - }"
        cand="$(_stash_candidate "$pkg")"
        [[ -z "$cand" ]] && continue
        if _stash_is_installed "$pkg"; then mark="${GREEN}●${RESET}"; else mark="${FG_DIM}○${RESET}"; fi
        printf '  %s %s%-28s%s %s%-18s%s %s%s%s\n' "$mark" "$FG" "$pkg" "$RESET" "$FG_DIM" "${cand:0:18}" "$RESET" "$FG_DIM" "${desc:0:40}" "$RESET"
        n=$((n + 1))
        (( n >= 30 )) && break
    done <<<"$out"
    if (( n == 0 )); then
        info "nothing found for \"$query\" in the Debian repositories"
    else
        divider
        info "● installed   ○ available   ·   snowfox stash info <name>"
    fi
}

_stash_info() {
    local target="${1:-}"
    [[ -z "$target" ]] && { err "usage: snowfox stash info <package|snowfox-addon>"; return "${SNOWFOX_EXIT_ERROR:-1}"; }

    if [[ "$target" == bluetui ]]; then
        _stash_bluetui_info
        return
    fi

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

    local cand
    cand="$(_stash_candidate "$target")"
    [[ -z "$cand" ]] && { _stash_not_found "$target"; return "${SNOWFOX_EXIT_ERROR:-1}"; }

    header "snowfox stash info $target"
    local show
    show="$(LC_ALL=C apt-cache show "$target" 2>/dev/null | awk 'BEGIN{RS="";ORS=""} NR==1{print}')"
    _f() { awk -v k="$1" -F': ' '$1==k {sub(/^[^:]*: /,""); print; exit}' <<<"$show"; }
    row "package"  "$target"
    row "version"  "$cand"
    row "section"  "$(_f Section)"
    row "size"     "$(( $(_f Installed-Size) )) KB installed"
    row "homepage" "$(_f Homepage)"
    local deps
    deps="$(_f Depends | sed 's/ ([^)]*)//g; s/ | /|/g' | cut -c1-70)"
    [[ -n "$deps" ]] && row "depends" "$deps"
    if _stash_is_installed "$target"; then
        row_dot "status" ok "installed ($(dpkg-query -W -f='${Version}' "$target"))"
    else
        row_dot "status" off "not installed"
    fi
    printf '\n'
    awk '/^Description(-en)?:/{f=1; print "  " substr($0, index($0,":")+2); next} f && /^ /{print "  " substr($0,2)} f && !/^ /{exit}' <<<"$show" | head -n 8
}

# ── Dispatchers: APT vs. Modular Repo ───────────────────────

_stash_dispatch_install() {
    local target="${1:-}"
    [[ -z "$target" ]] && { err "usage: snowfox stash install <pkg|snowfox-name|git-url>"; return "${SNOWFOX_EXIT_ERROR:-1}"; }
    if [[ -n "${2:-}" ]]; then
        err "too many arguments: only one target allowed (got: $*)"
        return "${SNOWFOX_EXIT_ERROR:-1}"
    fi

    if [[ "$target" == bluetui ]]; then
        _stash_bluetui_sync
    elif _stash_is_repo_target "$target"; then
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
        [[ -d "$_STASH_STATE_DIR" ]] && compgen -G "$_STASH_STATE_DIR/*.meta" >/dev/null && _stash_update_all_repos
        _stash_upgrade_apt || return
        if [[ -x "$_STASH_BIN_DIR/bluetui" ]]; then
            _stash_bluetui_sync
        fi
    elif [[ "$target" == bluetui ]]; then
        _stash_bluetui_sync
    elif _stash_is_repo_target "$target"; then
        _stash_install_repo "$target"
    else
        _stash_upgrade_apt "$target"
    fi
}

_stash_dispatch_remove() {
    local target="${1:-}"
    [[ -z "$target" ]] && { err "usage: snowfox stash remove <pkg|snowfox-name>"; return "${SNOWFOX_EXIT_ERROR:-1}"; }
    if [[ -n "${2:-}" ]]; then
        err "too many arguments: only one target allowed (got: $*)"
        return "${SNOWFOX_EXIT_ERROR:-1}"
    fi

    if [[ "$target" == bluetui ]]; then
        _stash_bluetui_remove
    elif _stash_is_repo_target "$target" || [[ -f "$_STASH_STATE_DIR/${target}.meta" ]]; then
        _stash_remove_repo "$target"
    else
        _stash_remove_apt "$target"
    fi
}

# ── Standard APT Install / Remove ───────────────────────────

# Prints "<n> packages, <download>, <disk>" for an apt simulation (-s).
_stash_sim_summary() {
    local sim="$1" n dl disk
    n="$(grep -c '^Inst ' <<<"$sim")"
    dl="$(sed -n 's/^Need to get \(.*\) of archives\./\1/p' <<<"$sim" | head -1)"
    disk="$(sed -n 's/^After this operation, \(.*\) of additional disk space will be used\./+\1/p; s/^After this operation, \(.*\) disk space will be freed\./-\1/p' <<<"$sim" | head -1)"
    printf '%s packages' "$n"
    [[ -n "$dl"   ]] && printf ', download %s' "$dl"
    [[ -n "$disk" ]] && printf ', disk %s' "$disk"
}

_stash_install_apt() {
    local pkg="$1"
    _stash_require_root "install $pkg" || return "${SNOWFOX_EXIT_ERROR:-1}"
    header "snowfox stash install $pkg"

    if [[ -z "$(_stash_candidate "$pkg")" ]]; then
        _stash_not_found "$pkg"
        return "${SNOWFOX_EXIT_ERROR:-1}"
    fi
    if _stash_is_installed "$pkg"; then
        ok "$pkg is already installed ($(dpkg-query -W -f='${Version}' "$pkg"))"
        return 0
    fi

    local sim
    sim="$(LC_ALL=C apt-get -s install "$pkg" 2>&1)" || {
        err "$pkg cannot be installed:"
        printf '%s\n' "$sim" | grep -E '^(E:|The following packages have unmet|  )' | head -n 8 | sed 's/^/    /' >&2
        return "${SNOWFOX_EXIT_ERROR:-1}"
    }
    row "package" "$pkg $(_stash_candidate "$pkg")"
    row "adds"    "$(_stash_sim_summary "$sim")"
    if ! ask_confirm "install $pkg?" y; then
        info "aborted"
        return 0
    fi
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

    if ! _stash_is_installed "$pkg"; then
        err "$pkg is not installed"
        return "${SNOWFOX_EXIT_ERROR:-1}"
    fi
    local sim
    sim="$(LC_ALL=C apt-get -s remove --purge "$pkg" 2>&1)"
    local also
    also="$(grep '^Remv ' <<<"$sim" | awk '{print $2}' | grep -vx "$pkg" | tr '\n' ' ')"
    row "package" "$pkg"
    row "frees"   "$(_stash_sim_summary "$sim" | sed 's/^[0-9]* packages, //; s/download [^,]*, \?//')"
    [[ -n "$also" ]] && warn "also removes: $also"
    if ! ask_confirm "remove $pkg (including its configuration)?" n; then
        info "aborted"
        return 0
    fi
    if DEBIAN_FRONTEND=noninteractive run_spin "removing $pkg" apt-get remove --purge -y "$pkg"; then
        ok "$pkg removed"
        info "unneeded dependencies: snowfox stash clean"
    else
        return "${SNOWFOX_EXIT_ERROR:-1}"
    fi
}

_stash_clean() {
    _stash_require_root "clean" || return "${SNOWFOX_EXIT_ERROR:-1}"
    header "snowfox stash clean"
    DEBIAN_FRONTEND=noninteractive run_spin "removing unneeded packages" apt-get autoremove --purge -y || return "${SNOWFOX_EXIT_ERROR:-1}"
    run_spin "clearing the apt cache" apt-get clean || return "${SNOWFOX_EXIT_ERROR:-1}"
    ok "clean"
}

_stash_upgrade_apt() {
    local target="${1:-}"
    _stash_require_root "upgrade${target:+ $target}" || return "${SNOWFOX_EXIT_ERROR:-1}"
    header "snowfox stash upgrade${target:+ $target}"
    export DEBIAN_FRONTEND=noninteractive
    run_spin "refreshing package lists" apt-get update -qq || return "${SNOWFOX_EXIT_ERROR:-1}"
    if [[ -n "$target" ]]; then
        if ! _stash_is_installed "$target"; then
            err "$target is not installed"; return "${SNOWFOX_EXIT_ERROR:-1}"
        fi
        run_spin "upgrading $target" apt-get install --only-upgrade -y "$target" || return "${SNOWFOX_EXIT_ERROR:-1}"
    else
        local sim
        sim="$(LC_ALL=C apt-get -s upgrade 2>&1)"
        if ! grep -q '^Inst ' <<<"$sim"; then ok "everything is up to date"; return 0; fi
        row "upgrades" "$(_stash_sim_summary "$sim")"
        ask_confirm "upgrade all packages?" y || { info "aborted"; return 0; }
        run_spin "upgrading packages" apt-get upgrade -y \
            -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold \
            || return "${SNOWFOX_EXIT_ERROR:-1}"
    fi
    ok "done"
}

# ── bluetui (GitHub release binary) ─────────────────────────

# Installed version as "vX.Y.Z"; empty if not installed.
_stash_bluetui_installed_version() {
    local v
    [[ -x "$_STASH_BIN_DIR/bluetui" ]] || return 0
    v="$("$_STASH_BIN_DIR/bluetui" --version 2>/dev/null | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -n1)"
    [[ -n "$v" ]] && printf 'v%s' "$v"
}

# Prints "<tag> <sha256>" of the latest upstream release. Fails if GitHub is
# unreachable or publishes no SHA256 digest for the asset.
_stash_bluetui_latest() {
    local json tag sha
    json="$(curl -fsSL --proto '=https' --tlsv1.2 --max-time 20 \
        "https://api.github.com/repos/$_STASH_BLUETUI_REPO/releases/latest" 2>/dev/null)" || return 1
    # one JSON field per line, independent of the response formatting
    json="$(tr ',{}' '\n\n\n' <<<"$json")"
    tag="$(sed -n 's/^ *"tag_name": *"\(v[0-9][0-9.]*\)".*/\1/p' <<<"$json" | head -n1)"
    sha="$(awk -v want="$_STASH_BLUETUI_ASSET" -F'"' '
        $2 == "name"           { hit = ($4 == want) }
        hit && $2 == "digest"  { sub(/^sha256:/, "", $4); print $4; exit }' <<<"$json")"
    [[ -n "$tag" && "$sha" =~ ^[0-9a-f]{64}$ ]] || return 1
    printf '%s %s\n' "$tag" "$sha"
}

# Prints "<tag> <sha256>" pinned by SnowFoxOS (lib/checksums.sh if present).
_stash_bluetui_pinned() {
    local f="/usr/local/lib/snowfox/lib/checksums.sh" pin=""
    if [[ -r "$f" ]]; then
        # subshell: do not leak the installer helpers into the CLI
        pin="$( source "$f" >/dev/null 2>&1; printf '%s %s' "${BLUETUI_VERSION:-}" "${CHECKSUM_BLUETUI:-}" )"
    fi
    [[ "$pin" =~ ^v[0-9.]+\ [0-9a-f]{64}$ ]] || pin="$_STASH_BLUETUI_PIN_VERSION $_STASH_BLUETUI_PIN_SHA256"
    printf '%s\n' "$pin"
}

# Launcher entry so bluetui shows up in Rofi (drun).
_stash_bluetui_desktop() {
    mkdir -p "$(dirname "$_STASH_BLUETUI_DESKTOP")" &&
    printf '%s\n' \
        '[Desktop Entry]' \
        'Name=Bluetooth' \
        'Comment=Manage Bluetooth devices (bluetui)' \
        "Exec=kitty -e $_STASH_BIN_DIR/bluetui" \
        'Icon=bluetooth' \
        'Type=Application' \
        'Categories=Settings;System;' \
        'Keywords=bluetui;bluetooth;bt;' \
        > "$_STASH_BLUETUI_DESKTOP" &&
    chmod 0644 "$_STASH_BLUETUI_DESKTOP" ||
        warn "could not create the Rofi entry: $_STASH_BLUETUI_DESKTOP"
}

# Install bluetui, or update it if it is already there.
_stash_bluetui_sync() {
    _stash_require_root "bluetui" || return "${SNOWFOX_EXIT_ERROR:-1}"
    header "snowfox stash bluetui"

    if [[ "$(uname -m)" != "x86_64" ]]; then
        err "bluetui: only x86_64 is supported (this is $(uname -m))"
        return "${SNOWFOX_EXIT_ERROR:-1}"
    fi
    if ! command -v curl >/dev/null 2>&1; then
        err "curl not found — install with: sudo snowfox stash install curl"
        return "${SNOWFOX_EXIT_ERROR:-1}"
    fi

    local current release version sha source="latest release"
    current="$(_stash_bluetui_installed_version)"
    if ! release="$(_stash_bluetui_latest)"; then
        warn "could not look up the latest release — using the SnowFoxOS pinned version"
        release="$(_stash_bluetui_pinned)"
        source="pinned"
    fi
    version="${release% *}"
    sha="${release#* }"

    row "installed" "${current:-no}"
    row "available" "$version ($source)"

    # never downgrade, never reinstall the same version
    if [[ -n "$current" && "$(printf '%s\n%s\n' "$version" "$current" | sort -V | tail -n1)" == "$current" ]]; then
        _stash_bluetui_desktop
        ok "bluetui $current is up to date"
        return 0
    fi
    local action="install"
    [[ -n "$current" ]] && action="update"
    if ! ask_confirm "$action bluetui $version?" y; then
        info "aborted"
        return 0
    fi

    if ! _stash_is_installed bluez; then
        DEBIAN_FRONTEND=noninteractive run_spin "installing bluez" apt-get install -y bluez \
            || return "${SNOWFOX_EXIT_ERROR:-1}"
    fi

    local tmp url
    url="https://github.com/$_STASH_BLUETUI_REPO/releases/download/$version/$_STASH_BLUETUI_ASSET"
    tmp="$(mktemp)" || { err "mktemp failed"; return "${SNOWFOX_EXIT_ERROR:-1}"; }
    if ! run_spin "downloading bluetui $version" \
            curl -fsSL --proto '=https' --tlsv1.2 --max-time 120 -o "$tmp" "$url"; then
        rm -f "$tmp"
        err "download failed: $url"
        return "${SNOWFOX_EXIT_NETWORK:-75}"
    fi
    if [[ "$(sha256sum "$tmp" | cut -d' ' -f1)" != "$sha" ]]; then
        rm -f "$tmp"
        err "SHA256 mismatch — bluetui was not changed"
        return "${SNOWFOX_EXIT_ERROR:-1}"
    fi
    if ! install -m 0755 "$tmp" "$_STASH_BIN_DIR/bluetui"; then
        rm -f "$tmp"
        err "could not write $_STASH_BIN_DIR/bluetui"
        return "${SNOWFOX_EXIT_ERROR:-1}"
    fi
    rm -f "$tmp"
    _stash_bluetui_desktop
    ok "bluetui $version installed  →  run: bluetui, or Rofi: Bluetooth"
}

_stash_bluetui_info() {
    local current
    current="$(_stash_bluetui_installed_version)"
    header "snowfox stash info bluetui"
    row "type"     "GitHub release binary (not in Debian 12)"
    row "homepage" "https://github.com/$_STASH_BLUETUI_REPO"
    row "path"     "$_STASH_BIN_DIR/bluetui"
    if [[ -x "$_STASH_BIN_DIR/bluetui" ]]; then
        row_dot "status" ok "installed (${current:-version unknown})"
    else
        row_dot "status" off "not installed (install with: sudo snowfox stash bluetui)"
    fi
}

_stash_bluetui_remove() {
    _stash_require_root "remove bluetui" || return "${SNOWFOX_EXIT_ERROR:-1}"
    header "snowfox stash remove bluetui"
    if [[ ! -e "$_STASH_BIN_DIR/bluetui" ]]; then
        err "bluetui is not installed"
        return "${SNOWFOX_EXIT_ERROR:-1}"
    fi
    if ! ask_confirm "remove bluetui?" n; then
        info "aborted"
        return 0
    fi
    rm -f "$_STASH_BIN_DIR/bluetui" "$_STASH_BLUETUI_DESKTOP" || return "${SNOWFOX_EXIT_ERROR:-1}"
    ok "bluetui removed"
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
