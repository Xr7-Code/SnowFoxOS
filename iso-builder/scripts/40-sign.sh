#!/usr/bin/env bash
# ============================================================
#  SnowFoxOS ISO builder (v2) — signing (step 40)
#  Writes SHA256SUMS for the built ISO into the output dir and,
#  when GPG_KEY is configured in build.conf, a detached signature
#  next to it.
# ============================================================

set -euo pipefail

IB_SCRIPTS="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
source "$IB_SCRIPTS/lib.sh"

ISO="${1:-}"
if [[ -z "$ISO" ]]; then
    ISO=""
    # Do not use /dev/null as the initial timestamp: writes to
    # /dev/null update its mtime, which can be newer than the ISO
    # (observed locally: 30-verify then saw "no ISO to verify").
    while IFS= read -r f; do
        if [[ -z "$ISO" || "$f" -nt "$ISO" ]]; then
            ISO="$f"
        fi
    done < <(find "$IB_OUTPUT_DIR" -maxdepth 1 -name 'snowfoxos-*.iso' -type f 2>/dev/null)
fi
[[ -n "$ISO" && -f "$ISO" ]] || ib_die "no ISO found in $IB_OUTPUT_DIR (pass a path: 40-sign.sh <iso>)"

SHA256SUMS="$IB_OUTPUT_DIR/SHA256SUMS"

{ cd "$IB_OUTPUT_DIR" && sha256sum "$(basename "$ISO")"; } > "$SHA256SUMS"
ib_ok "wrote $SHA256SUMS"

if [[ -n "$GPG_KEY" ]]; then
    ib_require_cmds gpg
    gpg --batch --yes --local-user "$GPG_KEY" \
        --detach-sign --output "$SHA256SUMS.gpg" "$SHA256SUMS"
    ib_ok "signed $SHA256SUMS with key $GPG_KEY → SHA256SUMS.gpg"
else
    ib_info "GPG_KEY empty in build.conf — SHA256SUMS left unsigned"
fi

cat "$SHA256SUMS"
