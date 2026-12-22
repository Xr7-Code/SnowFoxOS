#!/usr/bin/env bash
# ============================================================
#  SnowFoxOS v4 — Asset installers (offline-aware)
#  Copyright (c) 2026 Alexander Valentin Ludwig (Xr7-Code)
# ============================================================
#  Sourced by base_system.sh, desktop_environment.sh and
#  deferred_assets.sh. Each install_* function is idempotent:
#
#    - already installed            -> nothing to do
#    - bundled in the ISO / online  -> installed now
#    - offline and not bundled      -> recorded in the deferred
#                                      marker; the first-boot
#                                      service (phase "deferred")
#                                      installs it later
# ============================================================

source "$SCRIPT_DIR/lib/utils.sh"
source "$SCRIPT_DIR/lib/checksums.sh"

DEFERRED_MARKER="/var/lib/snowfox/deferred-pending"

_defer() {
    install -d -m 0755 /var/lib/snowfox
    grep -qxF "$1" "$DEFERRED_MARKER" 2>/dev/null || echo "$1" >> "$DEFERRED_MARKER"
}

_undefer() {
    [[ -f "$DEFERRED_MARKER" ]] || return 0
    sed -i "/^${1}\$/d" "$DEFERRED_MARKER"
    [[ -s "$DEFERRED_MARKER" ]] || rm -f "$DEFERRED_MARKER"
}

# True when the asset is bundled, or when we can reach the network.
_asset_obtainable() {
    _cached_asset "$1" >/dev/null && return 0
    [[ "${SNOWFOX_PHASE:-full}" != "full" \
       && "${SNOWFOX_NETWORK:-online}" == "offline" ]] && return 1
    return 0
}

_net_obtainable() {
    [[ "${SNOWFOX_PHASE:-full}" != "full" \
       && "${SNOWFOX_NETWORK:-online}" == "offline" ]] && return 1
    return 0
}

install_fastfetch() {
    if command -v fastfetch >/dev/null 2>&1; then
        _undefer fastfetch; return 0
    fi
    local url="https://github.com/fastfetch-cli/fastfetch/releases/download/${FASTFETCH_VERSION}/fastfetch-linux-amd64.deb"
    if ! _asset_obtainable "$url"; then
        warn "fastfetch: offline and not bundled — deferred to first boot"
        _defer fastfetch; return 0
    fi
    if _fetch_verified "$url" /tmp/fastfetch.deb "$CHECKSUM_FASTFETCH" "fastfetch"; then
        if dpkg -i /tmp/fastfetch.deb >/dev/null 2>&1; then
            success "fastfetch installed"; _undefer fastfetch
        else
            warn "fastfetch .deb failed to install — will retry at first boot"
            _defer fastfetch
        fi
        rm -f /tmp/fastfetch.deb
    else
        _defer fastfetch
    fi
}

install_snowfox_browser() {
    # Skip only if this version (or newer) is installed, so updates arrive.
    local cur=""
    dpkg -s snowfox-browser >/dev/null 2>&1 \
        && cur="$(dpkg-query -W -f='${Version}' snowfox-browser 2>/dev/null)"
    if [[ -n "$cur" ]] && dpkg --compare-versions "$cur" ge "$SNOWFOX_BROWSER_VERSION"; then
        _undefer snowfox-browser; return 0
    fi
    local url="https://github.com/Xr7-Code/SnowFox-Browser/releases/download/v${SNOWFOX_BROWSER_VERSION}/snowfox-browser_${SNOWFOX_BROWSER_VERSION}_amd64.deb"
    local deb="/tmp/snowfox-browser.deb"
    if ! _asset_obtainable "$url"; then
        warn "SnowFox Browser: offline and not bundled — deferred to first boot"
        _defer snowfox-browser; return 0
    fi
    if ! _fetch_verified "$url" "$deb" "$CHECKSUM_SNOWFOX_BROWSER" "snowfox-browser"; then
        _defer snowfox-browser; return 0
    fi
    # The package depends on firefox-esr: apt resolves it from the ISO pool
    # (already installed) or the network; dpkg is the fallback.
    if DEBIAN_FRONTEND=noninteractive apt-get install -y "$deb" >/dev/null 2>&1 \
       || dpkg -i "$deb" >/dev/null 2>&1; then
        success "SnowFox Browser installed"; _undefer snowfox-browser
        snowfox_set_default_browser
    else
        warn "SnowFox Browser .deb failed to install (firefox-esr missing?) — will retry at first boot"
        _defer snowfox-browser
    fi
    rm -f "$deb"
}

# ~/SnowFoxOS: 'snowfox up' looks for its sources there (git pull, then copies
# cli/lib/configs into the system). The offline installer cannot clone, so it
# leaves a snapshot of the ISO's source (marked) and the first boot swaps it
# for a real git clone as soon as the network is up.
SNOWFOX_REPO_URL="https://github.com/Xr7-Code/SnowFoxOS.git"

install_user_repo() {
    [[ -n "${TARGET_USER:-}" && -n "${TARGET_HOME:-}" ]] || return 0
    local dir="$TARGET_HOME/SnowFoxOS"
    if [[ -d "$dir/.git" ]]; then _undefer user-repo; return 0; fi

    if [[ ! -e "$dir" && -d /opt/snowfox-src ]]; then
        cp -a /opt/snowfox-src "$dir" && touch "$dir/.snowfox-snapshot" \
            && chown -R "$TARGET_USER:$TARGET_USER" "$dir"
        info "Source snapshot placed in $dir"
    fi
    # A directory the user made themselves is never replaced.
    if [[ -e "$dir" && ! -f "$dir/.snowfox-snapshot" ]]; then
        _undefer user-repo; return 0
    fi

    if [[ "${SNOWFOX_PHASE:-full}" != "full" && "${SNOWFOX_NETWORK:-online}" == "offline" ]]; then
        _defer user-repo; return 0
    fi
    local tmp="$dir.clone.$$"
    if runuser -u "$TARGET_USER" -- timeout 180 git clone --depth 1 "$SNOWFOX_REPO_URL" "$tmp" \
            </dev/null >/dev/null 2>&1; then
        rm -rf "$dir"; mv "$tmp" "$dir"
        success "SnowFoxOS repository cloned to $dir"
        _undefer user-repo
    else
        rm -rf "$tmp"
        warn "git clone failed — $dir stays a snapshot, retry at next first boot"
        _defer user-repo
    fi
}

# Make SnowFox Browser the default for web links/pages in the user's mimeapps.
snowfox_set_default_browser() {
    [[ -n "${TARGET_HOME:-}" ]] || return 0
    local f="$TARGET_HOME/.config/mimeapps.list" tmp
    [[ -f "$f" ]] || return 0
    tmp="$(mktemp)"
    sed -E 's#^((x-scheme-handler/https?|text/html|application/xhtml\+xml|application/pdf)=)firefox-esr\.desktop#\1snowfox-browser.desktop#' \
        "$f" > "$tmp" && cat "$tmp" > "$f"
    rm -f "$tmp"
}

install_bibata() {
    if [[ -d /usr/share/icons/Bibata-Modern-Classic ]]; then
        _undefer bibata; return 0
    fi
    local url="https://github.com/ful1e5/Bibata_Cursor/releases/download/${BIBATA_VERSION}/Bibata-Modern-Classic.tar.xz"
    if ! _asset_obtainable "$url"; then
        warn "Bibata cursor: offline and not bundled — deferred to first boot"
        _defer bibata; return 0
    fi
    local tmp
    tmp=$(mktemp --suffix=.tar.xz)
    if _fetch_verified "$url" "$tmp" "$CHECKSUM_BIBATA" "Bibata-Modern-Classic"; then
        mkdir -p /usr/share/icons
        if tar -xf "$tmp" -C /usr/share/icons/ 2>/dev/null; then
            success "Bibata-Modern-Classic cursor installed"; _undefer bibata
        else
            warn "Bibata archive extraction failed"; _defer bibata
        fi
    else
        _defer bibata
    fi
    rm -f "$tmp"
}

install_nerd_font() {
    if compgen -G "/usr/local/share/fonts/nerd-fonts/*.ttf" >/dev/null; then
        _undefer nerdfont; return 0
    fi
    local url="https://github.com/ryanoasis/nerd-fonts/releases/download/${NERD_VERSION}/JetBrainsMono.zip"
    if ! _asset_obtainable "$url"; then
        warn "Nerd Font: offline and not bundled — deferred to first boot"
        _defer nerdfont; return 0
    fi
    local tmp ext
    tmp=$(mktemp --suffix=.zip)
    if _fetch_verified "$url" "$tmp" "$CHECKSUM_JETBRAINSMONO" "JetBrainsMono Nerd Font"; then
        ext=$(mktemp -d)
        if unzip -q "$tmp" "*.ttf" -d "$ext" 2>/dev/null; then
            mkdir -p /usr/local/share/fonts/nerd-fonts
            mv "$ext"/*.ttf /usr/local/share/fonts/nerd-fonts/
            chmod 0644 /usr/local/share/fonts/nerd-fonts/*.ttf
            fc-cache -f /usr/local/share/fonts/nerd-fonts/ >/dev/null 2>&1 || true
            success "JetBrainsMono Nerd Font installed"; _undefer nerdfont
        else
            warn "Nerd Font archive extraction failed"; _defer nerdfont
        fi
        rm -rf "$ext"
    else
        _defer nerdfont
    fi
    rm -f "$tmp"
}

install_papirus_folders() {
    if command -v papirus-folders >/dev/null 2>&1; then
        _undefer papirus; return 0
    fi
    if ! _net_obtainable; then
        warn "papirus-folders: offline — deferred to first boot"
        _defer papirus; return 0
    fi
    if curl -fsSL "https://raw.githubusercontent.com/PapirusDevelopmentTeam/papirus-folders/master/install.sh" | sh >/dev/null 2>&1; then
        success "papirus-folders installed"; _undefer papirus
    else
        warn "papirus-folders install failed — icon folder colors will not apply"
        _defer papirus
    fi
}

# ── Build tools (only needed for clipnotify and foxdock) ────
_have_build_tools() {
    command -v make >/dev/null 2>&1 && command -v gcc >/dev/null 2>&1 \
        && command -v pkg-config >/dev/null 2>&1 \
        && pkg-config --exists x11 xext imlib2 xfixes 2>/dev/null
}

BUILD_TOOLS_ADDED=false
# Sets BUILD_TOOLS_WHY to "offline" or "apt" when it fails, so callers can
# tell "no network" from "network is there but apt could not install".
BUILD_TOOLS_WHY=""
ensure_build_tools() {
    BUILD_TOOLS_WHY=""
    _have_build_tools && return 0
    if ! _net_obtainable; then
        BUILD_TOOLS_WHY="offline"
        return 1
    fi
    info "Installing build tools (removed again afterwards)..."
    if declare -F ensure_debian_sources >/dev/null; then
        ensure_debian_sources || warn "Could not add the Debian mirror to APT"
    fi
    wait_apt
    local pkgs="build-essential pkg-config libx11-dev libxext-dev libimlib2-dev libxfixes-dev"
    # Output is NOT discarded: it ends up in the first-boot log, which is
    # the only place that shows why apt refused.
    # shellcheck disable=SC2086
    if apt-get install -y $pkgs </dev/null; then
        BUILD_TOOLS_ADDED=true
        if _have_build_tools; then
            return 0
        fi
        BUILD_TOOLS_WHY="apt"
        warn "Build tools installed but pkg-config cannot find x11/xext/imlib2/xfixes"
        return 1
    fi
    BUILD_TOOLS_WHY="apt"
    warn "apt-get install failed for: $pkgs (see /var/log/snowfox-firstboot.log)"
    return 1
}

drop_build_tools() {
    $BUILD_TOOLS_ADDED || return 0
    info "Removing build tools..."
    apt-get purge -y build-essential pkg-config libx11-dev libxext-dev libimlib2-dev libxfixes-dev >/dev/null 2>&1 || true
    apt-get autoremove -y >/dev/null 2>&1 || true
    BUILD_TOOLS_ADDED=false
}

install_clipnotify() {
    if command -v clipnotify >/dev/null 2>&1; then
        _undefer clipnotify; return 0
    fi
    if [[ -z "${CLIPNOTIFY_COMMIT:-}" || "$CLIPNOTIFY_COMMIT" == "UNPINNED" ]]; then
        warn "CLIPNOTIFY_COMMIT unpinned — skipping clipnotify"; return 0
    fi
    if ! _net_obtainable || ! ensure_build_tools; then
        warn "clipnotify: network or build tools missing, deferred to first boot"
        _defer clipnotify; return 0
    fi
    rm -rf /tmp/clipnotify
    if git clone https://github.com/cdown/clipnotify.git /tmp/clipnotify >/dev/null 2>&1 && (
            cd /tmp/clipnotify || exit 1
            git checkout --detach "$CLIPNOTIFY_COMMIT" || exit 1
            make || exit 1
            install -m 0755 clipnotify /usr/local/bin/clipnotify
        ) >/dev/null 2>&1; then
        success "clipnotify installed (commit ${CLIPNOTIFY_COMMIT:0:12})"
        _undefer clipnotify
    else
        warn "clipnotify build failed"; _defer clipnotify
    fi
    rm -rf /tmp/clipnotify
}

build_foxdock() {
    if command -v foxdock >/dev/null 2>&1; then
        _undefer foxdock; return 0
    fi
    if [[ ! -f "$SCRIPT_DIR/foxdock/Makefile" ]]; then
        warn "foxdock sources missing in $SCRIPT_DIR/foxdock"; return 0
    fi
    if ! ensure_build_tools; then
        if [[ "$BUILD_TOOLS_WHY" == "offline" ]]; then
            warn "foxdock: offline, build tools cannot be installed now: deferred to first boot"
        else
            warn "foxdock: build tools could not be installed although the network is up (apt error, see log)"
        fi
        _defer foxdock; return 0
    fi
    info "Building foxdock..."
    # Build in a scratch copy: /opt/snowfox-src must stay root-owned and clean.
    local work
    work=$(mktemp -d)
    cp -a "$SCRIPT_DIR/foxdock/." "$work/"
    if make -C "$work" -j"$(nproc)" >/dev/null 2>&1 \
       && make -C "$work" install >/dev/null 2>&1; then
        success "foxdock built and installed"; _undefer foxdock
    else
        warn "foxdock build failed — dock will not start"; _defer foxdock
    fi
    rm -rf "$work"
}
