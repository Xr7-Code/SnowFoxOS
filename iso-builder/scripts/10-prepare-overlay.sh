#!/usr/bin/env bash
# ============================================================
#  SnowFoxOS ISO builder (v2) — overlay preparation (step 10)
#  Assembles the runtime payload that ships on the ISO:
#    overlay/snowfox-overlay.tar.gz
#      ├── late.sh, 10-..40-*.sh, firstboot/   (from installer/overlay)
#      ├── build-stamp                          (commit, date, version)
#      └── repo/                                (pristine git archive HEAD)
#  The tarball is listed in profiles/snowfox.extra so simple-cdd
#  places it at /simple-cdd/ on the image (= /cdrom/simple-cdd/
#  in the installer environment).
# ============================================================

set -euo pipefail

# shellcheck source=lib.sh
# shellcheck disable=SC1091  # lib.sh path is resolved at runtime
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

ib_require_cmds tar gzip curl sha256sum

mkdir -p "$IB_OVERLAY_DIR"
ib_assemble_overlay_dir

OVERLAY_CONTENT="$IB_OVERLAY_DIR/snowfox"
TARBALL="$IB_OVERLAY_DIR/snowfox-overlay.tar.gz"

# --- build-stamp: commit, date, ISO version, browser policy ---
VERSION="$(ib_iso_version)"
BUILD_DATE="$(date -Iseconds)"

# --- pristine repo snapshot -----------------------------------
# Preferred: a git checkout (pristine `git archive HEAD` snapshot).
# Fallback: a plain source tree (GitHub zip / release tarball without
# .git) — copy the working tree instead so the builder also works
# there. Build-local and VCS directories are excluded either way.
REPO_EXCLUDES=(--exclude=./.git --exclude=./iso-builder/output
    --exclude=./iso-builder/overlay --exclude=./iso-builder/profiles
    --exclude=./iso-builder/cache)
if git -C "$REPO_ROOT" rev-parse HEAD >/dev/null 2>&1; then
    COMMIT="$(git -C "$REPO_ROOT" rev-parse HEAD)"
    rm -rf "$OVERLAY_CONTENT/repo"
    mkdir -p "$OVERLAY_CONTENT/repo"
    git -C "$REPO_ROOT" archive HEAD | tar -x -C "$OVERLAY_CONTENT/repo"
    ib_ok "repo snapshot: $(find "$OVERLAY_CONTENT/repo" -type f | wc -l) files from $COMMIT (git archive)"
else
    COMMIT="unknown"
    rm -rf "$OVERLAY_CONTENT/repo"
    mkdir -p "$OVERLAY_CONTENT/repo"
    # Working-tree copy: uncommitted changes ship verbatim (the same
    # content a zip download carries). Sort the excludes for tar portability.
    tar -C "$REPO_ROOT" "${REPO_EXCLUDES[@]}" -cf - . | tar -x -C "$OVERLAY_CONTENT/repo"
    ib_warn "not a git checkout — repo snapshot is a copy of the working tree ($(find "$OVERLAY_CONTENT/repo" -type f | wc -l) files, commit unknown)"
fi

{
    echo "commit=$COMMIT"
    echo "date=$BUILD_DATE"
    echo "version=$VERSION"
    echo "browser=$FIRSTBOOT_INSTALL_BROWSER"
} > "$OVERLAY_CONTENT/build-stamp"

# --- bundled assets (offline installs) --------------------------
# The installer has no package mirror, so downloads that the installed
# system needs (Nerd Font, Bibata cursor, fastfetch) are fetched HERE,
# checked against the SHA256 pins in lib/checksums.sh, and shipped in
# the overlay. lib/checksums.sh (_fetch_verified) uses them before it
# tries the network. A failed download is not fatal: that asset is then
# fetched on the first boot instead.
bundle_assets() {
    local dest="$OVERLAY_CONTENT/assets"
    local cache="$IB_OVERLAY_DIR/asset-cache"
    mkdir -p "$dest" "$cache"

    # shellcheck disable=SC1091
    source "$REPO_ROOT/lib/checksums.sh"

    local -a entries=(
        "https://github.com/Xr7-Code/SnowFox-Browser/releases/download/v${SNOWFOX_BROWSER_VERSION}/snowfox-browser_${SNOWFOX_BROWSER_VERSION}_amd64.deb|${CHECKSUM_SNOWFOX_BROWSER}"
        "https://github.com/fastfetch-cli/fastfetch/releases/download/${FASTFETCH_VERSION}/fastfetch-linux-amd64.deb|${CHECKSUM_FASTFETCH}"
        "https://github.com/ful1e5/Bibata_Cursor/releases/download/${BIBATA_VERSION}/Bibata-Modern-Classic.tar.xz|${CHECKSUM_BIBATA}"
        "https://github.com/ryanoasis/nerd-fonts/releases/download/${NERD_VERSION}/JetBrainsMono.zip|${CHECKSUM_JETBRAINSMONO}"
    )
    local entry url sum file got
    for entry in "${entries[@]}"; do
        url="${entry%%|*}"; sum="${entry##*|}"
        file="$(basename "$url")"
        got="$(sha256sum "$cache/$file" 2>/dev/null | cut -d' ' -f1 || true)"
        if [[ "$got" != "$sum" ]]; then
            rm -f "$cache/$file"
            if ! curl -fsSL --proto '=https' --tlsv1.2 --max-time 300 "$url" -o "$cache/$file.part"; then
                rm -f "$cache/$file.part"
                ib_warn "asset download failed, not bundled (installed on first boot instead): $file"
                continue
            fi
            got="$(sha256sum "$cache/$file.part" | cut -d' ' -f1)"
            if [[ "$got" != "$sum" ]]; then
                rm -f "$cache/$file.part"
                ib_warn "asset checksum mismatch, not bundled: $file"
                continue
            fi
            mv "$cache/$file.part" "$cache/$file"
        fi
        cp "$cache/$file" "$dest/$file"
        ib_ok "bundled asset: $file ($(du -h "$dest/$file" | cut -f1))"
    done
}
bundle_assets

# --- sanity: the overlay scripts the late_command needs -------
for f in late.sh 10-apt-policy.sh 20-base.sh 30-gpu.sh 40-firstboot.sh firstboot/firstboot.sh; do
    [[ -f "$OVERLAY_CONTENT/$f" ]] || ib_die "overlay incomplete: installer/overlay/$f missing"
done

# --- pack ------------------------------------------------------
rm -f "$TARBALL"
# Ownership MUST be root:root. The installer extracts this tarball as
# root, and root extraction restores the archived uid/gid. Without
# --owner/--group the files keep the uid of whoever ran the build
# (e.g. 1000 = the user created by d-i), and install.sh's _owner_check
# then refuses to run ("owned by '<user>', not root") -> 20-base.sh
# fails -> late.sh exits 1.
tar --owner=0 --group=0 --numeric-owner --sort=name \
    -czf "$TARBALL" -C "$OVERLAY_CONTENT" .

ib_ok "overlay tarball: $TARBALL ($(du -h "$TARBALL" | cut -f1), version $VERSION)"
