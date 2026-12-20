#!/usr/bin/env bash
# ============================================================
#  SnowFoxOS v4 — Deferred components (first boot)
#  Copyright (c) 2026 Alexander Valentin Ludwig (Xr7-Code)
# ============================================================
#  The ISO installer runs without a package mirror, so everything
#  that needs a download and was not bundled in the ISO is recorded
#  in /var/lib/snowfox/deferred-pending by lib/assets.sh. The
#  first-boot service runs this module once the network is up.
#  Returns 75 while the network is still unavailable.
# ============================================================

source "$SCRIPT_DIR/lib/utils.sh"
source "$SCRIPT_DIR/lib/assets.sh"

step "Deferred components"

if [[ "${SNOWFOX_NETWORK:-online}" == "offline" ]] && [[ ! -d "$SNOWFOX_ASSET_CACHE" ]]; then
    warn "Network unavailable — deferred components stay pending (exit 75)"
    return 75 2>/dev/null || exit 75
fi

# The installer had no mirror: give apt one before anything needs it.
if [[ "${SNOWFOX_NETWORK:-online}" != "offline" ]] && declare -F ensure_debian_sources >/dev/null; then
    ensure_debian_sources || true
fi

install_fastfetch
install_snowfox_browser
install_user_repo
install_bibata
install_nerd_font
install_papirus_folders
install_clipnotify
build_foxdock
drop_build_tools

fc-cache -f >/dev/null 2>&1 || true

if command -v papirus-folders >/dev/null 2>&1; then
    papirus-folders -t Papirus-Dark -C violet -u >/dev/null 2>&1 || true
fi

if [[ -s "$DEFERRED_MARKER" ]]; then
    warn "Still pending: $(tr '\n' ' ' < "$DEFERRED_MARKER")"
    return 75 2>/dev/null || exit 75
fi
rm -f "$DEFERRED_MARKER"
success "All deferred components installed"
