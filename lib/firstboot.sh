#!/usr/bin/env bash
# ============================================================
#  SnowFoxOS v4 — First-boot completion (ISO installs)
#  Copyright (c) 2026 Alexander Valentin Ludwig (Xr7-Code)
# ============================================================

source "$SCRIPT_DIR/lib/utils.sh"

step "First-boot completion"

FIRSTBOOT_FAILED=false
USER_UID="$(id -u "$TARGET_USER" 2>/dev/null || true)"
USER_RUNTIME="/run/user/${USER_UID:-0}"

if systemctl is-enabled systemd-resolved >/dev/null 2>&1 || \
   systemctl is-active systemd-resolved >/dev/null 2>&1; then
    systemctl enable --now systemd-resolved >/dev/null 2>&1 || true
    if [[ -e /run/systemd/resolve/stub-resolv.conf ]]; then
        ln -sf /run/systemd/resolve/stub-resolv.conf /etc/resolv.conf
        success "DNS handed over to systemd-resolved"
    fi
fi

if [[ -f /var/lib/snowfox/net-offline ]]; then
    if timeout 10 bash -c 'exec 3<>/dev/tcp/deb.debian.org/80' 2>/dev/null; then
        rm -f /var/lib/snowfox/net-offline
        success "Network available — stale offline flag cleared"
    else
        warn "Still offline — GPU/extras stay deferred"
    fi
fi

if [[ ! -f /var/lib/snowfox/net-offline ]] && declare -F ensure_debian_sources >/dev/null; then
    ensure_debian_sources || true
fi

# The AIDE baseline hashes /usr and /etc and takes minutes. Build it in the
# background at idle priority instead of holding up the login prompt. The
# unit stays enabled, so an interrupted run is repeated on the next boot.
if command -v aideinit >/dev/null 2>&1 && [[ ! -f /var/lib/aide/aide.db ]]; then
    cat > /etc/systemd/system/snowfox-aide-init.service <<'EOF'
[Unit]
Description=SnowFoxOS AIDE baseline (background)
ConditionPathExists=!/var/lib/aide/aide.db

[Service]
Type=simple
Nice=19
IOSchedulingClass=idle
ExecStart=/bin/sh -c 'aideinit -y -f && mv /var/lib/aide/aide.db.new /var/lib/aide/aide.db && chmod 0600 /var/lib/aide/aide.db'

[Install]
WantedBy=multi-user.target
EOF
    systemctl daemon-reload 2>/dev/null || true
    if systemctl enable snowfox-aide-init.service >/dev/null 2>&1 \
       && systemctl start --no-block snowfox-aide-init.service; then
        success "AIDE baseline is being built in the background"
    else
        warn "AIDE baseline not started — run 'sudo aideinit' later"
    fi
fi

if [[ -f /var/lib/snowfox/firstboot-pending && "${SNOWFOX_SKIP_GPU_RETRY:-0}" != "1" ]]; then
    info "First-boot marker found — retrying kernel/GPU phase..."
    if bash "$SCRIPT_DIR/install.sh" --phase iso-gpu; then
        success "Kernel/GPU phase completed on first boot"
        rm -f /var/lib/snowfox/firstboot-pending
    else
        rc=$?
        warn "Kernel/GPU phase still failing (exit $rc) — will retry on next boot"
        FIRSTBOOT_FAILED=true
    fi
fi

# ── Firewall: make sure it is really active on the live system ──
snowfox_enable_ufw || warn "Firewall not active — check: sudo ufw status"

# ── Boot configuration: verify, repair when missing ──────────
_grub_ok() {
    [[ -f /etc/default/grub ]] || return 0
    grep -q 'GRUB_THEME=.*snowfox' /etc/default/grub \
        && grep -q 'splash' /etc/default/grub \
        && grep -q 'usbcore.autosuspend=-1' /etc/default/grub \
        && [[ -x /etc/grub.d/06_snowfox_theme ]] \
        && grep -q 'themes/snowfox/theme.txt' /boot/grub/grub.cfg 2>/dev/null \
        && grep -q 'usbcore.autosuspend=-1' /boot/grub/grub.cfg 2>/dev/null
}
if ! _grub_ok; then
    warn "SnowFox boot configuration incomplete — re-applying"
    _xan=auto
    dpkg -l 'linux-xanmod*' 2>/dev/null | grep -q '^ii' && _xan=true
    set_grub_theme || warn "set_grub_theme failed"
    apply_boot_params "$_xan" || warn "apply_boot_params failed"
else
    success "GRUB theme, splash and USB parameters present"
fi
# Rebuilding every initramfs is slow: only do it when the theme was wrong.
if command -v plymouth-set-default-theme >/dev/null 2>&1; then
    if [[ "$(plymouth-set-default-theme 2>/dev/null)" != "snowfox" ]]; then
        plymouth-set-default-theme snowfox 2>/dev/null || true
        update-initramfs -u -k all >/dev/null 2>&1 \
            && success "initramfs rebuilt (Plymouth logo)" \
            || warn "initramfs rebuild failed"
    fi
fi

if [[ -n "$USER_UID" ]]; then
    loginctl enable-linger "$TARGET_USER" 2>/dev/null || true

    if [[ -d "$USER_RUNTIME" ]]; then
        sudo -u "$TARGET_USER" env \
            HOME="$TARGET_HOME" \
            XDG_RUNTIME_DIR="$USER_RUNTIME" \
            DBUS_SESSION_BUS_ADDRESS="unix:path=${USER_RUNTIME}/bus" \
            gsettings set org.gnome.desktop.interface color-scheme 'prefer-dark' \
            2>/dev/null || true
        sudo -u "$TARGET_USER" env \
            HOME="$TARGET_HOME" \
            XDG_RUNTIME_DIR="$USER_RUNTIME" \
            DBUS_SESSION_BUS_ADDRESS="unix:path=${USER_RUNTIME}/bus" \
            gsettings set org.gnome.desktop.interface gtk-theme 'Arc-Dark' \
            2>/dev/null || true
        sudo -u "$TARGET_USER" env \
            HOME="$TARGET_HOME" \
            XDG_RUNTIME_DIR="$USER_RUNTIME" \
            DBUS_SESSION_BUS_ADDRESS="unix:path=${USER_RUNTIME}/bus" \
            systemctl --user mask xdg-desktop-portal-gnome.service \
            2>/dev/null || true
    else
        info "No active user runtime yet — session settings will apply on login"
    fi

    timeout 60 sudo -u "$TARGET_USER" xdg-user-dirs-update </dev/null 2>/dev/null || \
        warn "xdg-user-dirs-update failed — run it once as $TARGET_USER"
else
    warn "User $TARGET_USER has no UID — skipping session setup"
fi

fc-cache -f 2>/dev/null || true

SAVED_THEME=""
if [[ -f "$TARGET_HOME/.config/snowfox/theme" ]]; then
    SAVED_THEME="$(head -n1 "$TARGET_HOME/.config/snowfox/theme" | tr -d '[:space:]')"
fi
[[ -z "$SAVED_THEME" ]] && SAVED_THEME="nightfox"
if [[ -x /usr/local/bin/snowfox ]]; then
    # Always re-render: fonts, cursor and icons may have arrived after the
    # installer rendered the configs (picom corners, rofi, polybar icons).
    # No stdin, hard timeout: a stuck helper (sudo/papirus-folders waiting for
    # a password nobody can type) must never block the first-boot screen.
    timeout 180 sudo -n -u "$TARGET_USER" env \
        HOME="$TARGET_HOME" \
        XDG_CONFIG_HOME="$TARGET_HOME/.config" \
        XDG_RUNTIME_DIR="$USER_RUNTIME" \
        DBUS_SESSION_BUS_ADDRESS="unix:path=${USER_RUNTIME}/bus" \
        /usr/local/bin/snowfox theme "$SAVED_THEME" </dev/null &>/dev/null \
        && success "Color theme applied: $SAVED_THEME" \
        || warn "Could not apply color theme: $SAVED_THEME"
fi

if command -v snowfox >/dev/null 2>&1; then
    timeout 30 snowfox status </dev/null >/dev/null 2>&1 \
        && success "snowfox status works" \
        || warn "snowfox status returned an error — check: snowfox doctor"
fi

if $FIRSTBOOT_FAILED; then
    warn "First-boot completion incomplete — service keeps retrying"
    exit 1
fi

success "First-boot completion finished"