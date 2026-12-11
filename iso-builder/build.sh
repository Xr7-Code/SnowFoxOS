#!/usr/bin/env bash
# ============================================================
#  SnowFoxOS ISO builder (v2) — entry point
#  Sources config/build.conf (via scripts/lib.sh) and runs the
#  build steps 00 -> 40 in order. All output is teed to
#  <output>/build-<timestamp>.log.
#
#  v2 rule: the ISO is mastered exactly once by debian-cd's
#  xorriso call. Nothing modifies the finished ISO (see
#  BOOT-RELIABILITY.md); branding happens on the disc tree via
#  the DISC_END_HOOK inside step 20.
#
#  Usage (run with bash — the exec bit is not preserved by all
#  git workflows):
#    bash iso-builder/build.sh                  full build (00, 10, 20, 30, 40)
#    bash iso-builder/build.sh --from <step>    resume at step (e.g. 20-build-iso.sh)
#    bash iso-builder/build.sh --no-verify      build only (skips 30 and 40)
# ============================================================

set -euo pipefail

IB_SCRIPTS="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/scripts"
# shellcheck source=scripts/lib.sh
# shellcheck disable=SC1091  # lib.sh path is resolved at runtime
source "$IB_SCRIPTS/lib.sh"

mkdir -p "$IB_OUTPUT_DIR"
BUILD_LOG="$IB_OUTPUT_DIR/build-$(date +%Y%m%d-%H%M%S).log"
exec > >(tee -a "$BUILD_LOG") 2>&1

echo "=== SnowFoxOS ISO build (v2) $(date -Iseconds) ==="
echo "log: $BUILD_LOG"
echo ""

ALL_STEPS=(
    00-check-env.sh
    10-prepare-overlay.sh
    20-build-iso.sh
    30-verify-iso.sh
    40-sign.sh
)

FROM=""
NO_VERIFY=false
while (($#)); do
    case "$1" in
        --from)
            [[ -n "${2:-}" ]] || ib_die "--from needs a step name (e.g. 20-build-iso.sh)"
            FROM="$2"
            shift 2
            ;;
        --from=*)
            FROM="${1#*=}"
            shift
            ;;
        --no-verify)
            NO_VERIFY=true
            shift
            ;;
        *)
            ib_die "unknown option: $1 (usage: bash iso-builder/build.sh [--from <step>] [--no-verify])"
            ;;
    esac
done

SKIP=true
for step in "${ALL_STEPS[@]}"; do
    if $SKIP; then
        if [[ -z "$FROM" || "$step" == "$FROM" || "$step" == "$FROM.sh" ]]; then
            SKIP=false
        else
            echo "--- skipping $step (--from $FROM)"
            continue
        fi
    fi
    if $NO_VERIFY && [[ "$step" == "30-verify-iso.sh" || "$step" == "40-sign.sh" ]]; then
        echo "--- skipping $step (--no-verify)"
        continue
    fi
    # Tell step 00 that verification will not run, so it does not demand
    # the qemu/expect/7z/OVMF stack on build-only hosts.
    if $NO_VERIFY; then
        export ISO_BUILDER_NO_VERIFY=1
    fi
    echo ""
    echo "--- running $step"
    bash "$IB_SCRIPTS/$step"
done

echo ""
echo "=== SnowFoxOS ISO build complete — log: $BUILD_LOG ==="
