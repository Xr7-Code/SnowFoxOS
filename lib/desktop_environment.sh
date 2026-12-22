#!/usr/bin/env bash
# ============================================================
#  SnowFoxOS v4 — Desktop Environment
#  Copyright (c) 2026 Alexander Valentin Ludwig (Xr7-Code)
# ============================================================

source "$SCRIPT_DIR/lib/utils.sh"
source "$SCRIPT_DIR/lib/checksums.sh"
source "$SCRIPT_DIR/lib/assets.sh"

step "3/10 — i3 + Polybar + Rofi + Dunst + i3lock"

wait_apt
apt-get install -y \
    i3 i3lock picom polybar rofi dunst \
    libnotify-bin libayatana-appindicator3-1 feh \
    libdbusmenu-gtk3-4 redshift scrot brightnessctl playerctl \
    network-manager bluez \
    fonts-inter fonts-dejavu fonts-liberation fonts-noto-color-emoji \
    papirus-icon-theme arc-theme gtk2-engines-murrine \
    qt5-style-kvantum xsettingsd lxpolkit pkexec lxappearance \
    xss-lock xserver-xorg-input-libinput rxvt-unicode \
    cups cups-bsd cups-client printer-driver-splix
success "i3 desktop packages installed"

# papirus-folders and clipnotify are not in the Apt repo (GitHub).
# lib/assets.sh installs them when online and defers them to the
# first-boot service when the installer has no network.
install_papirus_folders
install_clipnotify

if [[ -f "$SCRIPT_DIR/configs/scripts/clip-saver.sh" ]]; then
    mkdir -p "$TARGET_HOME/.config/scripts"
    cp "$SCRIPT_DIR/configs/scripts/clip-saver.sh" "$TARGET_HOME/.config/scripts/clip-saver.sh"
    chmod +x "$TARGET_HOME/.config/scripts/clip-saver.sh"
fi

install_bibata

systemd_safe enable bluetooth
systemd_safe start bluetooth

if [[ "${SNOWFOX_PHASE:-full}" != "full" ]]; then
    info "ISO install: bluetui stays optional (snowfox stash)"
elif ask_install "bluetui (Bluetooth Terminal UI)" no; then
    apt-get install -y bluez bluez-tools dbus 2>/dev/null
    if [[ -z "${CHECKSUM_BLUETUI:-}" || "$CHECKSUM_BLUETUI" == "UNPINNED" ]]; then
        warn "bluetui skipped — pin CHECKSUM_BLUETUI in lib/checksums.sh"
    else
        BLUETUI_URL="https://github.com/pythops/bluetui/releases/download/${BLUETUI_VERSION}/bluetui-x86_64-linux-musl"
        if _fetch_verified "$BLUETUI_URL" /usr/local/bin/bluetui "$CHECKSUM_BLUETUI" "bluetui"; then
            chmod 0755 /usr/local/bin/bluetui
            success "bluetui installed"
        fi
    fi
fi

mkdir -p "$TARGET_HOME/.local/share/applications"

cat > "$TARGET_HOME/.local/share/applications/nmtui.desktop" <<'EOF'
[Desktop Entry]
Name=Network
Comment=Manage network connections (nmtui)
Exec=kitty -e nmtui
Icon=network-wireless
Type=Application
Categories=Network;System;
EOF

cat > "$TARGET_HOME/.local/share/applications/pcmanfm.desktop" <<'EOF'
[Desktop Entry]
Name=Files
Comment=File manager
Exec=pcmanfm %U
Icon=system-file-manager
Type=Application
Categories=System;FileManager;
EOF

chown -R "$TARGET_USER:$TARGET_USER" "$TARGET_HOME/.local/share/applications"
success "Desktop entries installed (Rofi-ready)"

mkdir -p /etc/X11/xorg.conf.d
if [[ -f "$SCRIPT_DIR/configs/xorg/30-touchpad.conf" ]]; then
    cp "$SCRIPT_DIR/configs/xorg/30-touchpad.conf" /etc/X11/xorg.conf.d/30-touchpad.conf
else
    cat > /etc/X11/xorg.conf.d/30-touchpad.conf <<'EOF'
Section "InputClass"
    Identifier      "libinput touchpad"
    MatchIsTouchpad "on"
    MatchDevicePath "/dev/input/event*"
    Driver          "libinput"
    Option          "Tapping"            "on"
    Option          "ClickMethod"        "clickfinger"
    Option          "NaturalScrolling"   "true"
    Option          "DisableWhileTyping" "on"
EndSection
EOF
fi

BASH_PROFILE="$TARGET_HOME/.bash_profile"
if ! grep -q "SnowFoxOS — start i3 automatically" "$BASH_PROFILE" 2>/dev/null; then
    {
        echo ''
        echo '# SnowFoxOS — start i3 automatically'
        echo '[ "$(tty)" = "/dev/tty1" ] && exec startx'
    } >> "$BASH_PROFILE"
fi

cat > "$TARGET_HOME/.xinitrc" <<'EOF'
#!/bin/sh
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:/usr/local/games:/usr/games
export QT_QPA_PLATFORMTHEME=qt5ct
export QT_STYLE_OVERRIDE=gtk2
export QT_AUTO_SCREEN_SCALE_FACTOR=0
export ELECTRON_OZONE_PLATFORM_HINT=auto
export _JAVA_AWT_WM_NONREPARENTING=1
export XDG_CURRENT_DESKTOP=i3

xsettingsd &

# Prefer the systemd user bus (dbus-user-session): PipeWire/WirePlumber, bluez
# and portals all live on it. A second private bus from dbus-launch would
# split the session in two; it is only the fallback.
if [ -S "/run/user/$(id -u)/bus" ]; then
    export DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$(id -u)/bus"
elif [ -f /usr/bin/dbus-launch ]; then
    eval $(/usr/bin/dbus-launch --sh-syntax --exit-with-session)
fi
dbus-update-activation-environment --systemd \
    DISPLAY XAUTHORITY XDG_CURRENT_DESKTOP QT_QPA_PLATFORMTHEME 2>/dev/null

exec i3
EOF
chown "$TARGET_USER:$TARGET_USER" "$TARGET_HOME/.xinitrc"
chmod +x "$TARGET_HOME/.xinitrc"

success "i3 desktop & autostart configured"

install_nerd_font
build_foxdock
drop_build_tools
