#!/usr/bin/env bash
# ============================================================
#  SnowFoxOS v4 — current yt-dlp + Deno (run as root)
# ============================================================
#  Debian's yt-dlp and nodejs are too old for YouTube. Installs the official
#  releases to /usr/local/bin (which wins over /usr/bin) after verifying
#  their published SHA-256 sums; later runs update them.
# ============================================================
set -u
set -o pipefail

[[ $EUID -eq 0 ]] || { echo "ytdlp.sh: run as root" >&2; exit 1; }

if ! command -v curl >/dev/null 2>&1 || ! command -v unzip >/dev/null 2>&1; then
    apt-get install -y curl unzip </dev/null || exit 1
fi

tmp="$(mktemp -d)" || exit 1
trap 'rm -rf "$tmp"' EXIT
cd "$tmp" || exit 1
rc=0
get() { curl -fsSL --connect-timeout 15 --retry 2 -O "$1"; }

if [[ -x /usr/local/bin/yt-dlp ]]; then
    /usr/local/bin/yt-dlp -U || rc=1
else
    base=https://github.com/yt-dlp/yt-dlp/releases/latest/download
    if get "$base/yt-dlp_linux" && get "$base/SHA2-256SUMS" \
       && sha256sum -c --ignore-missing SHA2-256SUMS; then
        install -m 0755 yt-dlp_linux /usr/local/bin/yt-dlp
    else
        echo "ytdlp.sh: yt-dlp download or checksum failed" >&2; rc=1
    fi
fi

if [[ -x /usr/local/bin/deno ]]; then
    /usr/local/bin/deno upgrade || rc=1
else
    zip=deno-x86_64-unknown-linux-gnu.zip
    base=https://github.com/denoland/deno/releases/latest/download
    if get "$base/$zip" && get "$base/$zip.sha256sum" \
       && sha256sum -c "$zip.sha256sum" && unzip -q "$zip"; then
        install -m 0755 deno /usr/local/bin/deno
    else
        echo "ytdlp.sh: deno download or checksum failed" >&2; rc=1
    fi
fi
exit $rc
