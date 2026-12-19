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
ensure_build_tools() {
    _have_build_tools && return 0
    _net_obtainable || return 1
    info "Installing build tools (removed again afterwards)..."
    wait_apt
    if apt-get install -y build-essential pkg-config libx11-dev libxext-dev libimlib2-dev libxfixes-dev >/dev/null 2>&1; then
        BUILD_TOOLS_ADDED=true
        return 0
    fi
    warn "Build tools could not be installed"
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
        warn "clipnotify: needs network + build tools — deferred to first boot"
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
        warn "foxdock: build tools unavailable (offline) — deferred to first boot"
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
