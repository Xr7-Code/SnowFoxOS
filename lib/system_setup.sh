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
    local brand="$SCRIPT_DIR/iso-builder/config/branding/snowfox-theme"

    mkdir -p "$THEME_DIR"

    # Branding: same nightfox background as the installer's boot menu,
    # plus the fox head above the menu. All optional: a missing asset
    # only drops that element, the menu stays usable.
    local bg_line='desktop-color: "#15161A"'
    if [[ -f "$brand/background.png" ]]; then
        install -m 0644 "$brand/background.png" "$THEME_DIR/background.png"
        bg_line='desktop-image: "background.png"
desktop-color: "#15161A"'
    fi
    local logo_block=""
    if [[ -f "$SCRIPT_DIR/assets/snowfoxos-fox-symmetric-head.png" ]] \
       && command -v convert >/dev/null 2>&1 \
       && convert "$SCRIPT_DIR/assets/snowfoxos-fox-symmetric-head.png" \
              -background none -resize 128x128 "$THEME_DIR/logo.png" 2>/dev/null; then
        logo_block='+ image {
  file = "logo.png"
  left = 50%-64
  top = 12%
}'
    fi

    cat << EOF > "$THEME_TXT"
# SnowFoxOS v${version} GRUB theme (nightfox: dark base, purple accent)
${bg_line}
title-text: ""
title-color: "#9B59B6"

${logo_block}

+ boot_menu {
  left = 30%
  top = 35%
  width = 40%
  height = 45%
  item_color = "#E5E9F0"
  selected_item_color = "#9B59B6"
  item_height = 28
  item_spacing = 6
  scrollbar = false
}

+ label {
  left = 0
  top = 93%
  width = 100%
  align = "center"
  text = "SnowFoxOS v${version}"
  color = "#8A919E"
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

    update-grub

    echo "[SUCCESS] SnowFoxOS boot menu active."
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
ACTION=="add", SUBSYSTEM=="pci", ATTR{class}=="0x0c03*", ATTR{power/control}="on"
UDEV
        if lspci 2>/dev/null | grep -qi "AMD"; then
            cat > /etc/udev/rules.d/99-xhci-raven-fix.rules <<'UDEV'
ACTION=="add", SUBSYSTEM=="pci", ATTR{vendor}=="0x1022", ATTR{device}=="0x15e0", ATTR{power/control}="on"
ACTION=="add", SUBSYSTEM=="pci", ATTR{vendor}=="0x1022", ATTR{device}=="0x15e1", ATTR{power/control}="on"
UDEV
        fi
        success "EliteDesk USB power rules installed ($product)"
    fi

    update-grub 2>/dev/null || warn "update-grub failed: run it manually"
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
        ufw --force enable         >/dev/null 2>&1 || true
        if ufw status 2>/dev/null | grep -q "^Status: active"; then
            success "ufw active (default deny incoming)"
        else
            warn "ufw configured but not active yet: check 'sudo ufw status'"
            return 1
        fi
    else
        success "ufw configured; it starts with the first boot"
    fi
}
