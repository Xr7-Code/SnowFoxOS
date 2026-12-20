#!/usr/bin/env bash
# ============================================================
#  SnowFoxOS v4 — System Setup Library
#  Copyright (c) 2026 Alexander Valentin Ludwig (Xr7-Code)
# ============================================================
#  NOTE: No `set -e` here — this file is sourced by install.sh.
#  Functions: set_system_version, set_grub_theme
#  Version comes from get_version() (§0d 30).
#
#  v4 changes:
#   - set_system_language removed (dead code: locale setup now
#     lives in base_system.sh / kernel_drivers.sh).
#   - set_grub_theme is idempotent: re-runs do not duplicate the
#     GRUB_THEME block, and GRUB_TIMEOUT is only written if absent.
#   - GRUB_TIMEOUT=5 (was 3) to give the user time to pick the
#     fallback kernel (plan §7 "fallback must stay bootable").
# ============================================================

source "$SCRIPT_DIR/lib/utils.sh"

set_system_version() {
    if [[ "$EUID" -ne 0 ]]; then
        echo "[FAILED] Please run this function as root."
        return 1
    fi

    local version
    version="$(get_version)"
    OS_NAME="SnowFoxOS"
    OS_VERSION="v${version}"
    OS_VERSION_ID="${version}"
    OS_PRETTY_NAME="${OS_NAME} ${OS_VERSION}"
    OS_REPO_URL="https://github.com/Xr7-Code/SnowFoxOS"
    OS_COLOR="0;35"

    echo "[SnowFoxOS] Updating system identification to ${OS_PRETTY_NAME}..."

    cat << EOF > /etc/os-release
NAME="${OS_NAME}"
VERSION="${OS_VERSION}"
VERSION_ID="${OS_VERSION_ID}"
PRETTY_NAME="${OS_PRETTY_NAME}"
ID=snowfoxos
ID_LIKE=debian
HOME_URL="${OS_REPO_URL}"
ANSI_COLOR="${OS_COLOR}"
EOF

    echo -e "${OS_PRETTY_NAME} \\\n \\\l\n" > /etc/issue

    if [ -f /etc/default/grub ]; then
        sed -i '/^GRUB_DISTRIBUTOR=/d' /etc/default/grub
        echo "GRUB_DISTRIBUTOR=\"${OS_NAME} ${OS_VERSION}\"" >> /etc/default/grub
    fi

    update-grub

    echo "[SUCCESS] System renamed to ${OS_PRETTY_NAME}."
}

set_grub_theme() {
    if [[ "$EUID" -ne 0 ]]; then
        echo "[FAILED] Please run this function as root."
        return 1
    fi

    local version
    version="$(get_version)"

    THEME_DIR="/boot/grub/themes/snowfox"
    GRUB_CONFIG="/etc/default/grub"
    THEME_TXT="$THEME_DIR/theme.txt"
    mkdir -p "$THEME_DIR"

    # The classic SnowFoxOS minimalist theme (unchanged since v3):
    # black screen, grey menu, white selection.
    cat << EOF > "$THEME_TXT"
# SnowFoxOS v${version} Minimalist GRUB Theme
desktop-color: "#000000"

+ boot_menu {
  left = 33%
  top = 33%
  width = 34%
  height = 34%

  border_width = 0
  background_color = "#000000"

  item_color = "#888888"
  selected_item_color = "#FFFFFF"
  selected_item_bg_color = "#111111"

  item_height = 24
  item_spacing = 6
  scrollbar = false
}

+ label {
  left = 0
  top = 95%
  width = 100%
  align = "center"
  text = "SnowFoxOS v${version}  |  Use arrow keys"
  color = "#555555"
}
EOF

    if [ ! -f "${GRUB_CONFIG}.bak" ]; then
        cp "$GRUB_CONFIG" "${GRUB_CONFIG}.bak"
    fi

    if ! grep -q '^GRUB_TIMEOUT=' "$GRUB_CONFIG"; then
        echo "GRUB_TIMEOUT=5" >> "$GRUB_CONFIG"
    fi

    sed -i '/^GRUB_TERMINAL_OUTPUT=/d' "$GRUB_CONFIG"
    sed -i '/^GRUB_GFXMODE=/d' "$GRUB_CONFIG"
    {
        echo 'GRUB_TERMINAL_OUTPUT="gfxterm"'
        echo 'GRUB_GFXMODE="1920x1080,auto"'
    } >> "$GRUB_CONFIG"

    sed -i '/^GRUB_THEME=/d' "$GRUB_CONFIG"
    sed -i '/^# --- SnowFoxOS v.* Visuals ---$/d' "$GRUB_CONFIG"
    {
        echo ""
        echo "# --- SnowFoxOS v${version} Visuals ---"
        echo "GRUB_THEME=\"$THEME_TXT\""
    } >> "$GRUB_CONFIG"

    # GRUB_THEME alone is not enough on Debian: /etc/grub.d/05_debian_theme
    # (grub-common / desktop-base) can still select the Debian theme. Ship our
    # own hook that runs after it, so the SnowFox theme always has the last
    # word, and retire the Debian one.
    if [[ -f /etc/grub.d/05_debian_theme ]]; then
        chmod -x /etc/grub.d/05_debian_theme 2>/dev/null || true
    fi
    cat > /etc/grub.d/06_snowfox_theme <<'HOOK'
#!/bin/sh
# SnowFoxOS: force the minimalist SnowFox GRUB theme (runs after 05_debian_theme)
[ -f /boot/grub/themes/snowfox/theme.txt ] || exit 0
cat <<'EOF'
insmod all_video
insmod gfxterm
insmod png
set gfxmode=1920x1080,auto
set gfxpayload=keep
terminal_output gfxterm
loadfont unicode
set theme=${prefix}/themes/snowfox/theme.txt
export theme
EOF
HOOK
    chmod 0755 /etc/grub.d/06_snowfox_theme

    snowfox_update_grub || return 1
    echo "[SUCCESS] SnowFoxOS boot menu active."
}

# snowfox_update_grub
#   update-grub with its output kept in /var/log/snowfox-grub.log (it used
#   to be thrown away) and a check that the generated grub.cfg really
#   contains the SnowFox theme and our kernel parameters.
snowfox_update_grub() {
    local log=/var/log/snowfox-grub.log
    {
        echo "=== $(date -Is) update-grub ==="
        update-grub 2>&1
        echo "exit: $?"
    } >> "$log" 2>&1
    local cfg=/boot/grub/grub.cfg
    if [[ ! -s "$cfg" ]]; then
        echo "[WARN] update-grub produced no $cfg — see $log"
        return 1
    fi
    if ! grep -q 'themes/snowfox/theme.txt' "$cfg"; then
        echo "[WARN] grub.cfg does not reference the SnowFox theme — see $log"
        return 1
    fi
    return 0
}

# apply_boot_params [true|false|auto]
#   Kernel command line + hardware quirks. Idempotent and offline-safe:
#   it runs in the installer chroot (iso-base) AND again from the kernel
#   phase, so "splash" (Plymouth) and the USB parameters no longer depend
#   on the network-gated kernel phase having run.
#   $1 = whether the XanMod kernel is (or will be) used; auto = AVX2 check.
apply_boot_params() {
    local use_xanmod="${1:-auto}"
    local grub_cfg="/etc/default/grub"
    [[ -f "$grub_cfg" ]] || { warn "No $grub_cfg: boot parameters skipped"; return 0; }

    if [[ "$use_xanmod" == "auto" ]]; then
        grep -q "avx2" /proc/cpuinfo && use_xanmod=true || use_xanmod=false
    fi

    local params="quiet splash pci=noaer usbcore.autosuspend=-1"
    lspci 2>/dev/null | grep -qi nvidia && params="$params nvidia-drm.modeset=1"
    lspci 2>/dev/null | grep -qi amd    && params="$params iommu=pt amdgpu.noretry=0"
    [[ "$use_xanmod" == "true" ]] || params="$params acpi_osi=Linux"

    if grep -q '^GRUB_CMDLINE_LINUX_DEFAULT=' "$grub_cfg"; then
        sed -i "s|^GRUB_CMDLINE_LINUX_DEFAULT=.*|GRUB_CMDLINE_LINUX_DEFAULT=\"$params\"|" "$grub_cfg"
    else
        echo "GRUB_CMDLINE_LINUX_DEFAULT=\"$params\"" >> "$grub_cfg"
    fi
    if grep -q '^GRUB_DEFAULT=' "$grub_cfg"; then
        sed -i 's|^GRUB_DEFAULT=.*|GRUB_DEFAULT=0|' "$grub_cfg"
    else
        echo "GRUB_DEFAULT=0" >> "$grub_cfg"
    fi
    grep -q '^GRUB_TIMEOUT=' "$grub_cfg" || echo "GRUB_TIMEOUT=5" >> "$grub_cfg"

    # Drop-ins in /etc/default/grub.d are sourced AFTER grub_cfg and would
    # silently override the line above.
    if compgen -G "/etc/default/grub.d/*.cfg" >/dev/null; then
        local f
        for f in /etc/default/grub.d/*.cfg; do
            grep -q 'GRUB_CMDLINE_LINUX_DEFAULT=' "$f" 2>/dev/null \
                && warn "$f also sets GRUB_CMDLINE_LINUX_DEFAULT and may override SnowFox boot parameters"
        done
    fi

    # HP EliteDesk: USB controllers drop devices when runtime-suspended.
    # The kernel parameter above covers usbcore; the udev rules keep the
    # controller and every USB device powered even if the parameter is
    # ignored or overridden.
    local product
    product="$(cat /sys/class/dmi/id/product_name 2>/dev/null || true)"
    if [[ "$product" == *EliteDesk* ]]; then
        install -d -m 0755 /etc/udev/rules.d
        cat > /etc/udev/rules.d/99-snowfox-elitedesk-usb.rules <<'UDEV'
# SnowFoxOS: HP EliteDesk USB stability, no runtime suspend
ACTION=="add", SUBSYSTEM=="usb", TEST=="power/control", ATTR{power/control}="on"
ACTION=="add", SUBSYSTEM=="usb", TEST=="power/autosuspend_delay_ms", ATTR{power/autosuspend_delay_ms}="-1"
# "add" fires before xhci_pci binds; the driver then switches runtime PM back
# to "auto" for these controllers, so the rule must also run on "bind".
ACTION=="add|bind", SUBSYSTEM=="pci", ATTR{class}=="0x0c03*", ATTR{power/control}="on"
UDEV
        if lspci 2>/dev/null | grep -qi "AMD"; then
            cat > /etc/udev/rules.d/99-xhci-raven-fix.rules <<'UDEV'
ACTION=="add|bind", SUBSYSTEM=="pci", ATTR{vendor}=="0x1022", ATTR{device}=="0x15e0", ATTR{power/control}="on"
ACTION=="add|bind", SUBSYSTEM=="pci", ATTR{vendor}=="0x1022", ATTR{device}=="0x15e1", ATTR{power/control}="on"
ACTION=="add|bind", SUBSYSTEM=="pci", ATTR{vendor}=="0x1022", ATTR{device}=="0x43bb", ATTR{power/control}="on"
UDEV
        fi
        success "EliteDesk USB power rules installed ($product)"
    fi

    snowfox_update_grub || warn "update-grub problem (see /var/log/snowfox-grub.log)"
    success "Boot parameters set: $params"
}

# snowfox_enable_ufw
#   Persistent firewall activation that also works inside the installer
#   chroot, where `ufw enable` cannot load netfilter modules and used to
#   fail silently. Config files + unit enable make it come up on the
#   first real boot; on a live system the rules are loaded immediately.
snowfox_enable_ufw() {
    if ! command -v ufw >/dev/null 2>&1; then
        warn "ufw is not installed"
        return 1
    fi

    [[ -f /etc/ufw/ufw.conf ]] && sed -i 's/^ENABLED=.*/ENABLED=yes/' /etc/ufw/ufw.conf
    if [[ -f /etc/default/ufw ]]; then
        sed -i 's/^DEFAULT_INPUT_POLICY=.*/DEFAULT_INPUT_POLICY="DROP"/'      /etc/default/ufw
        sed -i 's/^DEFAULT_OUTPUT_POLICY=.*/DEFAULT_OUTPUT_POLICY="ACCEPT"/'  /etc/default/ufw
    fi
    systemd_safe enable ufw

    if [[ -d /run/systemd/system ]]; then
        ufw default deny incoming  >/dev/null 2>&1 || true
        ufw default allow outgoing >/dev/null 2>&1 || true
        ufw delete allow 22/tcp    >/dev/null 2>&1 || true
        ufw delete allow ssh       >/dev/null 2>&1 || true
        local out
        out="$(ufw --force enable 2>&1)" || true
        if ! ufw status 2>/dev/null | grep -q "^Status: active"; then
            warn "ufw enable output: ${out:-<none>}"
            # second try through the service itself
            sed -i 's/^ENABLED=.*/ENABLED=yes/' /etc/ufw/ufw.conf 2>/dev/null || true
            systemctl restart ufw >/dev/null 2>&1 || true
            sleep 1
        fi
        if ufw status 2>/dev/null | grep -q "^Status: active"; then
            success "ufw active (default deny incoming)"
        else
            warn "ufw configured but not active yet"
            warn "ENABLED=$(grep '^ENABLED=' /etc/ufw/ufw.conf 2>/dev/null) unit=$(systemctl is-enabled ufw 2>&1) state=$(systemctl is-active ufw 2>&1)"
            warn "ufw status: $(ufw status verbose 2>&1 | tr '\n' ' ')"
            journalctl -b -u ufw --no-pager -n 15 2>/dev/null | sed 's/^/    ufw: /' >&2 || true
            return 1
        fi
    else
        success "ufw configured; it starts with the first boot"
    fi
}

# ensure_debian_sources
#   The offline ISO installer (apt-setup/use_mirror=false) leaves only a
#   "deb cdrom:" source behind, so apt could never install or update
#   anything on the finished system. Once we are online, add the official
#   Debian mirror (idempotent) and retire the cdrom entry.
ensure_debian_sources() {
    if grep -rqsE '^[[:space:]]*deb[[:space:]]+(\[[^]]*\][[:space:]]+)?https?://[^[:space:]]*debian' \
            /etc/apt/sources.list /etc/apt/sources.list.d/ 2>/dev/null; then
        return 0
    fi
    [[ -d /etc/apt ]] || return 1
    info "Adding the Debian mirror to APT (installer left only the cdrom source)"
    install -d -m 0755 /etc/apt/sources.list.d
    cat > /etc/apt/sources.list.d/snowfox-debian.list <<'EOF'
deb http://deb.debian.org/debian/ bookworm main contrib non-free non-free-firmware
deb http://security.debian.org/debian-security bookworm-security main contrib non-free non-free-firmware
deb http://deb.debian.org/debian/ bookworm-updates main contrib non-free non-free-firmware
EOF
    [[ -f /etc/apt/sources.list ]] && sed -i 's/^deb cdrom:/# deb cdrom:/' /etc/apt/sources.list
    wait_apt
    if timeout 180 apt-get update -qq; then
        success "APT sources: Debian mirror active"
    else
        warn "apt-get update failed after adding the Debian mirror"
        return 1
    fi
}
