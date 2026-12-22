#!/usr/bin/env bash
# ============================================================
#  SnowFoxOS v4 — Pinned SHA256 Checksums
#  Copyright (c) 2026 Alexander Valentin Ludwig (Xr7-Code)
# ============================================================
#  POLICY: Every binary fetched from an external source in the
#  installer must have its SHA256 checked against a value pinned
#  here before it is moved into place.
#
#  If a hash is still the literal string "UNPINNED", the installer
#  will REFUSE to download that asset and abort with a clear error.
# ============================================================

# fastfetch — GitHub release (fastfetch-linux-amd64.deb)
FASTFETCH_VERSION="2.71.0"
CHECKSUM_FASTFETCH="6dc0b71c03e58f9f981a6b3c62b4fa3fb30b9d5ee9fa783302c91ea4c2a3600e"

# Bibata-Modern-Classic cursor theme — GitHub release (tar.xz)
BIBATA_VERSION="v2.0.7"
CHECKSUM_BIBATA="7d3495864e5bbef02f5e77de760b2905903b63c71495a78ef6306d19a3b556d8"

# JetBrainsMono Nerd Font — GitHub release (zip)
NERD_VERSION="v3.5.1"
CHECKSUM_JETBRAINSMONO="fab782a66f7d3019da64f6572db9fc5d3a4bcb19f9fa13e2d8a62e3693d6396e"

# SnowFox Browser — own .deb (Firefox ESR profile wrapper, Depends: firefox-esr)
SNOWFOX_BROWSER_VERSION="1.0.2"
CHECKSUM_SNOWFOX_BROWSER="0c7ee9857618d5a339d62ef6db16379468a021e81ad58799a55bd972606c6339"

# clipnotify — built from source, pinned by commit hash
CLIPNOTIFY_COMMIT="25ba143c7da8ae0f196cb0db2797d30e6d04e15c"

# VSCodium repository signing key (GPG fingerprint, 40 hex chars)
VSCODIUM_GPG_FPR="1302DE60231889FE1EBACADC54678CF75A278D9C"

# OnlyOffice repository signing key (GPG fingerprint)
ONLYOFFICE_GPG_FPR="E09CA29F6E178040EF22B4098320CA65CB2DE8E5"

# bluetui — prebuilt musl binary (x86_64)
BLUETUI_VERSION="v0.8.2"
CHECKSUM_BLUETUI="b476ee473cb4f7a48cd75d440e991bedc835ff5ac704aac1f1992f8e826222fd"

# ── Helper: verify a file against a pinned checksum ─────────
_verify_checksum() {
    local file="$1" expected="$2" name="$3"
    local actual

    if [[ "$expected" == "UNPINNED" ]]; then
        warn "Checksum for '$name' is not pinned — refusing to install."
        warn "Pin it in lib/checksums.sh before running the installer."
        return 1
    fi

    if [[ ! -f "$file" ]]; then
        error "Checksum target '$file' does not exist."
    fi

    actual=$(sha256sum "$file" | cut -d' ' -f1)
    if [[ "$actual" != "$expected" ]]; then
        error "SHA256 mismatch for $name
  expected: $expected
  actual:   $actual
  file:     $file"
    fi
    return 0
}
# ── Offline asset cache ─────────────────────────────────────
# The ISO builder bundles the pinned downloads above into the overlay
# (iso-builder/scripts/10-prepare-overlay.sh); late.sh stages them in
# $SNOWFOX_ASSET_CACHE. A cached file is used only if its SHA256 matches
# the pinned value — otherwise we fall back to the network.
SNOWFOX_ASSET_CACHE="${SNOWFOX_ASSET_CACHE:-/opt/snowfox-assets}"

_cached_asset() {
    local f="$SNOWFOX_ASSET_CACHE/$(basename "${1%%\?*}")"
    [[ -f "$f" ]] || return 1
    printf '%s\n' "$f"
}

# _fetch_verified <url> <dest> <sha256> <name>
_fetch_verified() {
    local url="$1" dest="$2" expected="$3" name="$4"
    local tmp cached from_cache=false
    tmp=$(mktemp) || error "mktemp failed"

    if cached="$(_cached_asset "$url")"; then
        if [[ "$(sha256sum "$cached" | cut -d' ' -f1)" == "$expected" ]] \
           && cp "$cached" "$tmp"; then
            from_cache=true
            info "Using bundled copy of $name (no download needed)"
        else
            warn "Bundled copy of $name failed its checksum — trying the network"
        fi
    fi

    if ! $from_cache; then
        if ! curl -fsSL --proto '=https' --tlsv1.2 --max-time 120 "$url" -o "$tmp"; then
            rm -f "$tmp"; warn "Download failed: $url — skipping $name"; return 1
        fi
    fi
    _verify_checksum "$tmp" "$expected" "$name" || { rm -f "$tmp"; return 1; }
    mv "$tmp" "$dest"; chmod 0644 "$dest"
}
