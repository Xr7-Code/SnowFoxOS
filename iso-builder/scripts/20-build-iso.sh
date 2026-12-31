#!/usr/bin/env bash
# ============================================================
#  SnowFoxOS ISO builder (v2) — simple-cdd build (step 20)
#  Assembles the simple-cdd workspace (profiles + conf) and runs
#  build-simple-cdd. The ISO is mastered EXACTLY ONCE by debian-cd's
#  xorriso call; every customization happens BEFORE that (profiles,
#  conf variables, DISC_END_HOOK on the disc tree). There is no
#  post-build ISO modification anywhere in v2 — that was the prime
#  suspect for USB boot breakage in v1 (see BOOT-RELIABILITY.md).
#
#  simple-cdd 0.6.9 (bookworm) notes, re-verified for v2 against the
#  installed package behavior AND the upstream sources
#  (build-simple-cdd env.py/variables.py, tools/build/debian-cd,
#  debian-cd 3.2.1 boot-x86/parse_isolinux/make_disc_trees.pl):
#    - --arch/--language/--country/--iso-volume are not CLI options;
#      the equivalents live in the --conf file (ARCH; language and
#      country are unsupported and stay interactive by design).
#    - --extra-files does not exist; extra files are shipped via
#      profiles/<profile>.extra and land under /simple-cdd/ on the
#      image (/cdrom/simple-cdd/ in the installer).
#    - KERNEL_PARAMS is computed by simple-cdd (preseed file + serial
#      console + auto profiles) and spliced by debian-cd boot-x86 into
#      every isolinux `append ... ---` line before parse_isolinux
#      derives the GRUB entries. The disc-end hook re-checks both menus
#      and injects the same string if the splice did not happen.
#    - BOOT_TIMEOUT is rewritten into isolinux.cfg TIMEOUT by
#      simple-cdd's debian-cd build tool; GRUB gets `set timeout=N/10`.
#    - SPLASHPNG (documented simple-cdd.conf option) makes boot-x86
#      install our BIOS menu splash.
#    - DISKINFO/VOLID: start_new_disc overwrites them unconditionally
#      with Debian defaults, so the DISC_END_HOOK rewrites /.disk/info
#      and the volid file make_image reads — no post-build patch.
#    - DISC_END_HOOK (debian-cd hook, run by make_disc_trees.pl after
#      the tree is complete and BEFORE make_image/xorriso) performs all
#      remaining branding on the TREE; see scripts/disc-end-hook.sh.
#    - two-stage build: the reprepro partial mirror downloads .debs and
#      Packages indices only, but debian-cd's generate_firmware_patterns
#      reads dists/<suite>/<component>/dep11/Components-<arch>.yml for
#      every firmware package and DIES when missing — fetch the dep11
#      files listed in the upstream Release file between the stages.
#    - NONFREE_COMPONENTS: simple-cdd does not map MIRROR_COMPONENTS to
#      debian-cd's NONFREE_COMPONENTS (unguarded split in which_deb) —
#      export it explicitly.
#    - MAXJIGDOS=0: jigdo output is not needed and some xorriso builds
#      abort on Jigdo Template Extraction ("not enabled at compile
#      time"); this makes debian-cd emit the plain ISO only.
# ============================================================

set -euo pipefail

IB_SCRIPTS="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
source "$IB_SCRIPTS/lib.sh"

ib_require_cmds build-simple-cdd curl

TARBALL="$IB_OVERLAY_DIR/snowfox-overlay.tar.gz"
if [[ ! -f "$TARBALL" ]]; then
    ib_info "overlay tarball missing — running 10-prepare-overlay.sh first"
    bash "$IB_SCRIPTS/10-prepare-overlay.sh"
fi

VERSION="$(ib_iso_version)"
VOLID_FINAL="$(ib_volid)"
DISKINFO_FINAL="$(ib_diskinfo)"
WORK="$IB_WORK_DIR"
PROFILES="$IB_PROFILES_DIR"
# Workspace (IB_OUTPUT_DIR/build) is on the CI-mounted /mnt volume;
# it may not exist yet on a fresh run — create it before cd/build.
mkdir -p "$PROFILES" "$WORK"

# --- profiles/snowfox.preseed <- installer/preseed --------------
cp "$REPO_ROOT/installer/preseed/snowfox.preseed" "$PROFILES/snowfox.preseed"
# Override simple-cdd's stock default profile preseed: it preseeded
# netcfg/choose_interface=auto and partman-auto/method=regular /
# choose_recipe / choose_partition, which silently skipped the
# interactive interface and partitioning questions.
cp "$REPO_ROOT/installer/preseed/default.preseed" "$PROFILES/default.preseed"

# --- profiles/snowfox.packages <- generated + firmware lists ----
grep -v '^#' "$IB_CONFIG_DIR/packages.base.list" | grep -v '^$' > "$PROFILES/snowfox.packages"
grep -v '^#' "$IB_CONFIG_DIR/packages.firmware.list" | grep -v '^$' >> "$PROFILES/snowfox.packages"
LC_ALL=C sort -u -o "$PROFILES/snowfox.packages" "$PROFILES/snowfox.packages"
PKG_COUNT="$(grep -vc '^$' "$PROFILES/snowfox.packages")"
ib_ok "profile package list: $PKG_COUNT packages"

# --- profiles/snowfox.downloads <- POOL_ONLY list ---------------
# simple-cdd puts .downloads files into the ISO pool without queueing
# them for installation (unlike .packages, which simple-cdd-profiles
# apt-installs into /target). The UEFI bootloader supplements must be
# available for d-i's grub-installer on UEFI, but must not be installed
# by default — on a BIOS install grub-installer otherwise fails to
# purge the conflicting grub-efi packages.
grep -v '^#' "$IB_CONFIG_DIR/packages.pool.list" | grep -v '^$' > "$PROFILES/snowfox.downloads"
POOL_COUNT="$(grep -vc '^$' "$PROFILES/snowfox.downloads")"
ib_ok "profile pool-only list: $POOL_COUNT packages"

# --- profiles/snowfox.extra <- overlay tarball -------------------
printf '%s\n' "$TARBALL" > "$PROFILES/snowfox.extra"

# --- stage profiles into the build workspace ---------------------
# simple-cdd resolves profile files against simple_cdd_dir, which
# defaults to the CURRENT DIRECTORY (variables.py:
# PathVar("simple_cdd_dir", os.getcwd())) as
# <simple_cdd_dir>/profiles/<profile>.<ext>. We generate into
# $IB_PROFILES_DIR (persistent across runs), so mirror the files into
# "$WORK/profiles" before building — otherwise the profile package
# list is never seen, the partial mirror downloads no profile .debs
# and the pool ends up nearly empty (observed in CI: 285 MiB ISO,
# 4 .debs, debian-cd "E: No packages found").
mkdir -p "$WORK/profiles"
cp -f "$PROFILES/snowfox.packages" "$PROFILES/snowfox.downloads" \
    "$PROFILES/snowfox.preseed" "$PROFILES/snowfox.extra" \
    "$PROFILES/default.preseed" "$WORK/profiles/"

# --- simple-cdd conf <- config/build.conf ------------------------
# The conf is sourced by simple-cdd with `set -a`, so every variable is
# exported to debian-cd. Only assignments — no commands.
CONF="$PROFILES/simple-cdd.conf"
{
    echo "# Generated by iso-builder/scripts/20-build-iso.sh — DO NOT EDIT."
    echo "CODENAME=\"$DIST\""
    echo "ARCH=\"$ARCH\""
    echo 'profiles="snowfox"'
    echo 'auto_profiles="snowfox"'
    echo "debian_mirror=\"$DEBIAN_MIRROR\""
    echo "security_mirror=\"$SECURITY_MIRROR\""
    echo "mirror_components=\"$MIRROR_COMPONENTS\""
    # No locale/keyboard here: simple-cdd would turn them into
    # debian-installer/locale and keymap boot params, which preseed
    # (and thereby skip) the standard d-i localization questions.
    # ISO branding: DISKINFO/VOLID reach debian-cd via the conf, but
    # start_new_disc overwrites them with Debian defaults — the disc-end
    # hook rewrites the image metadata (/.disk/info, volid) afterwards,
    # before xorriso (see disc-end-hook.sh section 4b).
    echo "DISKTYPE=\"$DISKTYPE\""
    echo "DISKINFO=\"$DISKINFO_FINAL\""
    echo "VOLID=\"$VOLID_FINAL\""
    # Auto-boot the default menu entry after 5 s (syslinux TIMEOUT is in
    # deciseconds; simple-cdd rewrites d-i's `timeout 0` and derives
    # GRUB's `set timeout=5` from it). Without this the vesamenu waits
    # for a keypress forever — and its advanced menu system cannot be
    # driven over the serial console at all, which is exactly what the
    # boot tests rely on under -nographic. A real user can still
    # interrupt the countdown with any arrow key.
    echo 'BOOT_TIMEOUT="50"'
    if [[ "${SERIAL_CONSOLE:-false}" == "true" ]]; then
        echo 'use_serial_console="true"'
        # Kernel log on both serial and VGA; tty0 last so /dev/console
        # (and with it the interactive d-i UI, e.g. partman) stays on
        # the normal display on real hardware.
        echo 'serial_console_opts="ttyS0,115200 console=tty0"'
    fi
    # Save ~130 MB on the image: the manual and release notes are not
    # needed on an installer stick (documented simple-cdd exports).
    echo 'OMIT_MANUAL=1'
    echo 'OMIT_RELEASE_NOTES=1'
    echo 'OMIT_DOC_TOOLS=1'
    # Installer branding, pre-assembly: boot-x86 installs the BIOS menu
    # splash, start_new_disc writes DISKINFO/VOLID, and the disc-end
    # hook (invoked by make_disc_trees.pl BEFORE xorriso) does the menu
    # surgery on the tree. Run via `bash` because the hook file is not
    # necessarily executable.
    if [[ "${BRANDING:-true}" == "true" ]]; then
        echo "DISC_END_HOOK=\"bash $IB_SCRIPTS/disc-end-hook.sh\""
        echo "SPLASHPNG=\"$IB_THEME_DIR/splash-640x480.png\""
        echo "SNOWFOX_THEME_DIR=\"$IB_THEME_DIR\""
    fi
    # The exact kernel parameter string simple-cdd computes (order must
    # match compute_kernel_params: preseed, console, profiles) — used by
    # the disc-end hook for its idempotent belt-and-braces injection.
    SNOWFOX_KERNEL_PARAMS="preseed/file=/cdrom/simple-cdd/default.preseed"
    if [[ "${SERIAL_CONSOLE:-false}" == "true" ]]; then
        SNOWFOX_KERNEL_PARAMS+=" console=ttyS0,115200 console=tty0"
    fi
    SNOWFOX_KERNEL_PARAMS+=" simple-cdd/profiles=snowfox"
    # nomodeset on every install entry: the text-mode installer needs no
    # KMS, and a GPU driver (nouveau, amdgpu, i915, ast) taking over the
    # display is the most common cause of a black screen right after
    # GRUB on real hardware (reproduced on the target board with every
    # d-i-based ISO). Safe mode additionally carries the d-i troubleshooting
    # ladder (noapic nolapic, then acpi=off).
    SNOWFOX_KERNEL_PARAMS+=" nomodeset theme=dark"
    echo "SNOWFOX_KERNEL_PARAMS=\"$SNOWFOX_KERNEL_PARAMS\""
} > "$CONF"

# --- build (two-stage: mirror, dep11 patch-up, image) ------------
# Stage 1: mirror only. Keeps the partial mirror (several GB) between
# runs; only the profiles and the conf are regenerated.
cd "$WORK"
export NONFREE_COMPONENTS="non-free non-free-firmware"
export MAXJIGDOS=0
build-simple-cdd --conf "$CONF" --mirror-only --verbose

# Stage 1b: fetch the DEP-11 metadata the partial mirror lacks.
MIRROR="$WORK/tmp/mirror"
RELEASE_URL="${DEBIAN_MIRROR}dists/${DIST}/Release"
DEP11_PATHS="$(curl -fsSL --retry 3 "$RELEASE_URL" | awk '/dep11\// {print $3}' | sort -u || true)"
if [[ -z "$DEP11_PATHS" ]]; then
    ib_die "no dep11 entries found in $RELEASE_URL — cannot build firmware patterns"
fi
while IFS= read -r rel; do
    dest="$MIRROR/dists/$DIST/$rel"
    mkdir -p "$(dirname "$dest")"
    if curl -fsSL --retry 3 "${DEBIAN_MIRROR}dists/${DIST}/${rel}" -o "$dest"; then
        ib_info "dep11 metadata fetched: $rel"
    else
        rm -f "$dest"
        ib_warn "dep11 metadata not available: $rel (continuing)"
    fi
done <<< "$DEP11_PATHS"

# Stage 2: build the ISO from the now-complete local mirror.
# --build-only runs: debian-cd image-trees (boot-x86 + our
# DISC_END_HOOK) -> simple-cdd's boot-config patches -> extras to
# /simple-cdd/ -> make image (the ONE xorriso master run).
# Leftovers from a previously failed run must go first: the result
# pickup below takes the first *.iso in images/ and would otherwise
# grab a stale image.
mkdir -p "$WORK/images"
find "$WORK/images" -maxdepth 1 -name '*.iso' -type f -delete
build-simple-cdd --conf "$CONF" --build-only --verbose

# --- pick up the result -----------------------------------------
ISO_BUILT="$(find "$WORK/images" -maxdepth 1 -name '*.iso' -type f | head -n1)"
[[ -n "$ISO_BUILT" ]] || ib_die "build-simple-cdd finished but no ISO found in $WORK/images"

# File name carries SnowFoxOS branding only — no Debian release name
# or codename (the target dist is an internal build detail).
ISO_FINAL="$IB_OUTPUT_DIR/snowfoxos-${VERSION}-${ARCH}.iso"
mv -f "$ISO_BUILT" "$ISO_FINAL"

# --- measurements (size budget, pool, package count) -------------
# Printed for every build; 30-verify-iso.sh enforces the budget.
POOL_DIR="$(find "$WORK/tmp/cd-build" -maxdepth 4 -type d -name pool | head -n1 || true)"
if [[ -n "$POOL_DIR" ]]; then
    POOL_SIZE="$(du -sh "$POOL_DIR" | cut -f1)"
    POOL_DEBS="$(find "$POOL_DIR" -name '*.deb' -type f | wc -l)"
    ib_ok "offline pool: $POOL_SIZE, $POOL_DEBS .deb files ($POOL_DIR)"
else
    ib_warn "no pool directory found under $WORK/tmp/cd-build — pool size not measured"
fi
ib_ok "profile package list: $PKG_COUNT packages"
ISO_SIZE_MB="$(du -m "$ISO_FINAL" | cut -f1)"
MAX_MB="$(awk -v g="$MAX_ISO_GB" 'BEGIN { printf "%d", g * 1024 }')"
ib_ok "ISO written: $ISO_FINAL (${ISO_SIZE_MB} MiB, budget ${MAX_MB} MiB = MAX_ISO_GB=${MAX_ISO_GB})"

# --- volume id sanity (pre-assembly branding worked) -------------
if [[ "${BRANDING:-true}" == "true" ]]; then
    # Read the PVD volume id directly (offset 32808, 32 bytes, space padded).
    ISO_VOLID="$(dd if="$ISO_FINAL" bs=1 skip=32808 count=32 status=none | tr -d ' \n' || true)"
    if [[ "$ISO_VOLID" != "$VOLID_FINAL" ]]; then
        ib_warn "volume id on the image is '$ISO_VOLID', expected '$VOLID_FINAL' — DISKINFO/VOLID pre-assembly did not apply"
    else
        ib_ok "volume id: $ISO_VOLID"
    fi
fi
