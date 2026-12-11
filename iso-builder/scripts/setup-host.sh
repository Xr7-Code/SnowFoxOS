#!/usr/bin/env bash
# ============================================================
#  SnowFoxOS ISO builder — host setup
#  Installs everything 00-check-env.sh demands, as far as the
#  host distribution ships it. Full support: Debian 11/12/13 and
#  Ubuntu (apt). Other distributions get a best-effort mapping
#  plus an honest warning, because simple-cdd is a Debian tool
#  and is not packaged outside the Debian family — there the
#  reliable route is an x86_64 Debian 12 container or VM.
#
#  Usage: bash iso-builder/scripts/setup-host.sh [--no-verify]
#    --no-verify   skip qemu/OVMF/expect (build-only hosts)
# ============================================================

set -euo pipefail

NO_VERIFY=false
while (($#)); do
    case "$1" in
        --no-verify) NO_VERIFY=true; shift ;;
        *) echo "setup-host: unknown option: $1" >&2; exit 1 ;;
    esac
done

SUDO=()
if [[ "$(id -u)" -ne 0 ]]; then
    if command -v sudo >/dev/null 2>&1; then
        SUDO=(sudo)
    else
        echo "setup-host: not root and no sudo — run as root" >&2
        exit 1
    fi
fi

APT_PKGS=(simple-cdd xorriso rsync genisoimage reprepro mtools dosfstools
    curl git gnupg ca-certificates)
APT_VERIFY_PKGS=(qemu-system-x86 qemu-utils ovmf expect p7zip-full shellcheck)

verify_pkgs() {
    # Print the verify-only package list for the current package manager
    # (empty with --no-verify) — used unquoted on purpose, so it can be
    # spliced into the install command.
    if [[ "$NO_VERIFY" == "true" ]]; then
        return 0
    fi
    case "$1" in
        apt)    printf '%s\n' "${APT_VERIFY_PKGS[@]}" ;;
        dnf)    printf 'qemu-kvm expect p7zip' ;;
        pacman) printf 'qemu-full expect p7zip' ;;
        zypper) printf 'qemu-x86 expect p7zip' ;;
    esac
}

install_apt() {
    export DEBIAN_FRONTEND=noninteractive
    "${SUDO[@]}" apt-get update
    # shellcheck disable=SC2046  # deliberate word splitting of the verify pkg list
    "${SUDO[@]}" apt-get install -y --no-install-recommends "${APT_PKGS[@]}" $(verify_pkgs apt)
}

hint_other() {
    local pm="$1"
    echo "setup-host: $pm has no simple-cdd/reprepro packaging — the ISO build"
    echo "  needs the Debian toolchain. Two options:"
    echo "  1) Preferred: run the build on Debian 12 / Ubuntu 22.04+."
    echo "  2) Container (works on any host with docker or podman):"
    echo "       $pm run --rm -it -v \"\$PWD\":/src -w /src debian:12 bash"
    echo "     then inside: bash iso-builder/scripts/setup-host.sh && bash iso-builder/build.sh"
}

case "$(uname -m)" in
    x86_64|amd64) ;;
    *)
        echo "setup-host: host architecture is $(uname -m) — the amd64 ISO can only be built on x86_64." >&2
        exit 1
        ;;
esac

if command -v apt-get >/dev/null 2>&1; then
    install_apt
    echo "setup-host: apt packages installed. Verify with: bash iso-builder/build.sh --from 00-check-env.sh"
elif command -v dnf >/dev/null 2>&1; then
    # shellcheck disable=SC2046  # deliberate word splitting of the pkg list
    "${SUDO[@]}" dnf install -y xorriso rsync genisoimage mtools dosfstools curl git gnupg $(verify_pkgs dnf)
    hint_other "podman/docker"
elif command -v pacman >/dev/null 2>&1; then
    # shellcheck disable=SC2046  # deliberate word splitting of the pkg list
    "${SUDO[@]}" pacman -Sy --needed --noconfirm xorriso rsync mtools dosfstools curl git gnupg $(verify_pkgs pacman)
    hint_other "podman/docker"
elif command -v zypper >/dev/null 2>&1; then
    # shellcheck disable=SC2046  # deliberate word splitting of the pkg list
    "${SUDO[@]}" zypper install -y xorriso rsync genisoimage mtools dosfstools curl git gpg2 $(verify_pkgs zypper)
    hint_other "podman/docker"
else
    hint_other "docker"
    exit 1
fi
