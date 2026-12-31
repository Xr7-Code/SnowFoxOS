#!/usr/bin/env bash
# ============================================================
#  SnowFoxOS v4 — ISO first-boot setup
# ============================================================
#  Runs on tty1 BEFORE the login prompt (see snowfox-firstboot.service)
#  and shows what is being installed, how far it is, and when it is
#  safe to reboot. The ISO installer runs without a package mirror, so
#  everything that needs the network happens here:
#
#    1. network check
#    2. kernel + GPU drivers      (install.sh --phase iso-gpu)
#    3. deferred components       (install.sh --phase deferred)
#    4. system setup              (install.sh --phase firstboot)
#    5. browser (optional)
#
#  The screen is drawn on /dev/tty1 (fd 3); the full output of every
#  step goes to /var/log/snowfox-firstboot.log.
#
#  Exit code is always 0: a failed step must never fail the unit or
#  block the login prompt. The unit disables itself only when nothing
#  is pending any more.
# ============================================================

set -uo pipefail

LOG="/var/log/snowfox-firstboot.log"
STATE="/var/lib/snowfox"
SRC="/opt/snowfox-src"
TTY="/dev/tty1"

install -d -m 0755 "$STATE"
touch "$LOG"

# ── Screen: fd 3 = console, falls back to stderr (journal) ──
if [[ -w "$TTY" ]]; then
    exec 3>"$TTY"
else
    exec 3>&2
    TTY=""
fi
exec >>"$LOG" 2>&1

# Reveal the console if Plymouth is still on screen.
plymouth quit 2>/dev/null || true
command -v chvt >/dev/null 2>&1 && chvt 1 2>/dev/null || true

B=$'\e[1m'; R=$'\e[0m'
PURPLE=$'\e[1;35m'; GREEN=$'\e[1;32m'; ORANGE=$'\e[1;33m'; RED=$'\e[1;31m'; GRAY=$'\e[0;37m'

ui()  { printf '%s\n' "$*" >&3; }
log() { printf '[%s] %s\n' "$(date -Iseconds)" "$*"; }

TOTAL=5
N=0
declare -a SUMMARY=()
REBOOT_RECOMMENDED=false
ONLINE=false

header() {
    printf '\e[2J\e[H' >&3
    ui ""
    ui "${PURPLE}  ============================================================${R}"
    ui "${PURPLE}   SnowFoxOS ${R}$(sed -n 's/^version=//p' /etc/snowfox-build 2>/dev/null)${PURPLE}  -  first-boot setup${R}"
    ui "${PURPLE}  ============================================================${R}"
    ui "  ${GRAY}Please do not power off. The login prompt appears when setup is done.${R}"
    ui "  ${GRAY}Details: /var/log/snowfox-firstboot.log${R}"
}

# run_step <title> <cmd...>
#   Runs cmd in the background, shows a spinner + the last output line,
#   records the result in SUMMARY. Returns the command's exit code.
run_step() {
    local title="$1"; shift
    local out rc pid t0 i=0 last cols spin='|/-\'
    out="$(mktemp)"
    N=$((N + 1))
    ui ""
    ui "${PURPLE}[${N}/${TOTAL}]${R} ${B}${title}${R}"
    log "=== step ${N}/${TOTAL}: ${title}: $*"

    # stdin from /dev/null: no helper may wait for input on tty1.
    "$@" >"$out" 2>&1 </dev/null &
    pid=$!
    t0=$SECONDS
    cols=$(tput cols 2>/dev/null || echo 80)
    while kill -0 "$pid" 2>/dev/null; do
        last="$(tail -n 1 "$out" 2>/dev/null | tr -d '\r' | sed 's/\x1b\[[0-9;]*[A-Za-z]//g' | cut -c1-$((cols - 18)))"
        printf '\r\e[K  %s %4ds  %s' "${spin:i++%4:1}" "$((SECONDS - t0))" "$last" >&3
        sleep 1
    done
    wait "$pid"; rc=$?
    cat "$out" >>"$LOG"
    rm -f "$out"
    printf '\r\e[K' >&3

    if (( rc == 0 )); then
        ui "  ${GREEN}[ OK ]${R} done in $((SECONDS - t0))s"
        SUMMARY+=("${GREEN}OK     ${R} ${title}")
    elif (( rc == 75 )); then
        local left=""
        [[ -s "$STATE/deferred-pending" ]] && left=" (open: $(tr '\n' ' ' < "$STATE/deferred-pending"))"
        ui "  ${ORANGE}[WAIT]${R} not finished${left}: retried on the next boot"
        SUMMARY+=("${ORANGE}PENDING${R} ${title}")
    else
        ui "  ${RED}[FAIL]${R} exit ${rc}: see /var/log/snowfox-firstboot.log"
        SUMMARY+=("${RED}FAILED ${R} ${title} (exit ${rc})")
    fi
    log "step ${N} finished with exit ${rc}"
    return "$rc"
}

skip_step() {
    local title="$1" why="$2"
    N=$((N + 1))
    ui ""
    ui "${PURPLE}[${N}/${TOTAL}]${R} ${B}${title}${R}"
    ui "  ${GRAY}[SKIP]${R} ${why}"
    SUMMARY+=("${GRAY}SKIPPED${R} ${title} (${why})")
    log "step ${N} skipped: ${title} (${why})"
}

# ── Steps ───────────────────────────────────────────────────

wait_network() {
    local limit=$1
    timeout "$limit" bash -c 'until ping -c1 -W2 deb.debian.org >/dev/null 2>&1; do sleep 2; done'
}

run_phase() {
    # $1 = install.sh phase
    (
        cd "$SRC" || exit 1
        export SCRIPT_DIR="$SRC"
        export SNOWFOX_DEFAULTS="true"
        export SNOWFOX_ASSET_CACHE="/opt/snowfox-assets"
        export SNOWFOX_SKIP_GPU_RETRY=1
        # setsid: no controlling terminal, so nothing (sudo!) can block on tty1.
        setsid -w bash install.sh --phase "$1" --defaults </dev/null
    )
}

install_browser() {
    local browser
    browser="$(sed -n 's/^browser=//p' /etc/snowfox-build 2>/dev/null || true)"
    [[ "$browser" == "zen" ]] || return 0
    command -v snowfox >/dev/null 2>&1 || return 0
    setsid -w snowfox stash install zen </dev/null
}

# ── Main ────────────────────────────────────────────────────

log "=== snowfox-firstboot start ==="

if [[ ! -d "$SRC" ]]; then
    log "$SRC missing: nothing to do"
    exit 0
fi

ATTEMPTS_FILE="$STATE/firstboot-attempts"
ATTEMPTS=$(( $(cat "$ATTEMPTS_FILE" 2>/dev/null || echo 0) + 1 ))
echo "$ATTEMPTS" > "$ATTEMPTS_FILE"

header

# 1. Network (long wait on the first run, short afterwards)
WAIT=120; (( ATTEMPTS > 1 )) && WAIT=20
N=$((N + 1))
ui ""
ui "${PURPLE}[${N}/${TOTAL}]${R} ${B}Checking network${R}"
if wait_network "$WAIT"; then
    ONLINE=true
    rm -f "$STATE/net-offline"
    ui "  ${GREEN}[ OK ]${R} online"
    SUMMARY+=("${GREEN}OK     ${R} Network")
else
    ui "  ${ORANGE}[WAIT]${R} no network: only offline-capable steps will run"
    SUMMARY+=("${ORANGE}OFFLINE${R} Network")
fi
log "online=$ONLINE (attempt $ATTEMPTS)"

# 2. Kernel + GPU
if [[ -f "$STATE/firstboot-pending" ]]; then
    if $ONLINE; then
        if run_step "Kernel and GPU drivers (XanMod, NVIDIA/AMD)" run_phase iso-gpu; then
            rm -f "$STATE/firstboot-pending"
            REBOOT_RECOMMENDED=true
        fi
    else
        skip_step "Kernel and GPU drivers" "needs network"
    fi
else
    skip_step "Kernel and GPU drivers" "already installed"
fi

# 3. Deferred components (fonts, cursor, fastfetch, foxdock, ...)
if [[ -s "$STATE/deferred-pending" ]]; then
    if $ONLINE; then
        run_step "Components: Nerd Font, cursor, fastfetch, foxdock" run_phase deferred || true
    else
        skip_step "Components: Nerd Font, cursor, fastfetch, foxdock" "needs network"
    fi
else
    skip_step "Components: Nerd Font, cursor, fastfetch, foxdock" "already installed"
fi

# 4. System setup (theme, firewall, boot menu, session) — works offline
FIRSTBOOT_RC=0
run_step "System setup (theme, firewall, boot menu, Plymouth)" run_phase firstboot || FIRSTBOOT_RC=$?
# The boot menu, Plymouth logo and initramfs only take effect after a reboot.
(( FIRSTBOOT_RC == 0 && ATTEMPTS == 1 )) && REBOOT_RECOMMENDED=true

# 5. Optional browser
if [[ "$(sed -n 's/^browser=//p' /etc/snowfox-build 2>/dev/null)" == "zen" ]] && $ONLINE; then
    run_step "Browser (zen)" install_browser || true
else
    skip_step "Browser" "not configured in this ISO build"
fi

# ── Verification ────────────────────────────────────────────

TARGET_USER="$(getent passwd 1000 | cut -d: -f1)"
TARGET_HOME="$(getent passwd 1000 | cut -d: -f6)"
declare -a CHECKS=()
check() {
    local label="$1" rc=0; shift
    "$@" >/dev/null 2>&1 || rc=$?
    if (( rc == 0 )); then
        CHECKS+=("${GREEN}ok${R}      ${label}")
    else
        CHECKS+=("${RED}missing${R} ${label}")
    fi
    log "check '${label}': rc=${rc}"
}

WANT_THEME="$(sed -n 's/^theme=//p' /etc/snowfox-answers 2>/dev/null)"
WANT_THEME="${WANT_THEME:-nightfox}"
check_theme()    { [[ "$(head -n1 "$TARGET_HOME/.config/snowfox/theme" 2>/dev/null | tr -d '[:space:]')" == "$WANT_THEME" ]]; }
check_ufw()      { ufw status 2>/dev/null | grep -q '^Status: active'; }
check_font()     { fc-list 2>/dev/null | grep -qi 'JetBrainsMono Nerd'; }
check_cursor()   { [[ -d /usr/share/icons/Bibata-Modern-Classic ]]; }
check_grub()     { grep -q 'GRUB_THEME=.*snowfox' /etc/default/grub && grep -q 'splash' /etc/default/grub; }
check_usb()      { grep -q 'usbcore.autosuspend=-1' /etc/default/grub; }
check_plymouth() { [[ "$(plymouth-set-default-theme 2>/dev/null)" == "snowfox" ]]; }
check_xanmod()   { dpkg -l 'linux-xanmod*' 2>/dev/null | grep -q '^ii'; }

check "Theme: $WANT_THEME"                 check_theme
check "Firewall (ufw) active"           check_ufw
check "Nerd Font (JetBrainsMono)"       check_font
check "Bibata cursor"                   check_cursor
check "fastfetch"                       command -v fastfetch
check "foxdock"                         command -v foxdock
check "GRUB theme + splash"             check_grub
check "USB boot parameters"             check_usb
check "Plymouth theme: snowfox"         check_plymouth
grep -qx 'xanmod=false' /etc/snowfox-answers 2>/dev/null \
    || check "XanMod kernel installed"      check_xanmod

KB="$(sed -n 's/^XKBLAYOUT=//p' /etc/default/keyboard 2>/dev/null | tr -d '"' | head -n1)"

# ── Summary ─────────────────────────────────────────────────

ui ""
ui "${PURPLE}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${R}"
ui "  ${B}Summary${R}"
ui ""
for line in "${SUMMARY[@]}"; do ui "  $line"; done
ui ""
for line in "${CHECKS[@]}"; do ui "  $line"; done
ui "  ${GRAY}Keyboard layout: ${KB:-unknown}${R}"
ui ""

PENDING=""
[[ -f "$STATE/firstboot-pending" ]] && PENDING="kernel/GPU "
[[ -s "$STATE/deferred-pending"  ]] && PENDING="${PENDING}components($(tr '\n' ',' < "$STATE/deferred-pending" | sed 's/,$//'))"
(( FIRSTBOOT_RC != 0 )) && PENDING="${PENDING} system-setup"

if [[ -z "${PENDING// /}" ]]; then
    rm -f "$ATTEMPTS_FILE" "$STATE/net-offline"
    rm -rf /opt/snowfox-assets
    systemctl disable snowfox-firstboot.service >/dev/null 2>&1 || true
    ui "  ${GREEN}${B}Setup complete.${R} This screen will not appear again."
    log "all steps done: unit disabled"
elif (( ATTEMPTS >= 3 )) && ! $ONLINE; then
    systemctl disable snowfox-firstboot.service >/dev/null 2>&1 || true
    ui "  ${ORANGE}${B}Still pending:${R} ${PENDING}"
    ui "  No network after ${ATTEMPTS} boots: automatic setup is switched off."
    ui "  Connect to a network, then run:  ${B}sudo systemctl enable --now snowfox-firstboot.service${R}"
    log "giving up automatic retries after $ATTEMPTS offline boots; pending: $PENDING"
else
    ui "  ${ORANGE}${B}Still pending:${R} ${PENDING}"
    ui "  It is retried automatically on the next boot (needs network)."
    log "pending: $PENDING"
fi

# ── Reboot prompt ───────────────────────────────────────────

ui ""
if $REBOOT_RECOMMENDED && [[ -n "$TTY" ]]; then
    ui "  ${B}A reboot is needed${R} to load the new kernel, Plymouth logo and boot menu."
    printf '  Reboot now? [Y/n] ' >&3
    ans=""
    read -r -t 300 ans <"$TTY" || true
    ui ""
    case "${ans,,}" in
        n|no|nein)
            ui "  OK: please reboot soon (${B}sudo reboot${R}). Continuing to login..."
            log "user postponed reboot"
            ;;
        *)
            ui "  Rebooting..."
            log "rebooting"
            sleep 2
            systemctl reboot
            ;;
    esac
else
    ui "  No reboot needed. Continuing to login..."
    sleep 3
fi

exit 0
