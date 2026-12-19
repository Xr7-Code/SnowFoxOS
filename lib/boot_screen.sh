#!/usr/bin/env bash
# ============================================================
#  SnowFoxOS v4 — Boot Screen (Plymouth)
#  Copyright (c) 2026 Alexander Valentin Ludwig (Xr7-Code)
# ============================================================

source "$SCRIPT_DIR/lib/utils.sh"

VERSION="$(get_version)"

step "9/10 — Plymouth & Boot Screen"

apt-get install -y plymouth plymouth-themes 2>/dev/null || true
PLYMOUTH_DIR="/usr/share/plymouth/themes/snowfox"
mkdir -p "$PLYMOUTH_DIR"

cat > "$PLYMOUTH_DIR/snowfox.plymouth" <<EOF
[Plymouth Theme]
Name=SnowFox
Description=SnowFoxOS Boot Theme v${VERSION}
ModuleName=script
[script]
ImageDir=/usr/share/plymouth/themes/snowfox
ScriptFile=/usr/share/plymouth/themes/snowfox/snowfox.script
EOF

cat > "$PLYMOUTH_DIR/snowfox.script" <<'EOF'
wallpaper_image = Image("background.png");
screen_width = Window.GetWidth();
screen_height = Window.GetHeight();
wallpaper_sprite = Sprite(wallpaper_image);
wallpaper_sprite.SetX(screen_width / 2 - wallpaper_image.GetWidth() / 2);
wallpaper_sprite.SetY(screen_height / 2 - wallpaper_image.GetHeight() / 2);
logo_image = Image("logo.png");
logo_sprite = Sprite(logo_image);
logo_sprite.SetX(screen_width / 2 - logo_image.GetWidth() / 2);
logo_sprite.SetY(screen_height / 2 - logo_image.GetHeight() / 2);
EOF

[[ -f "$SCRIPT_DIR/assets/fuchs.png" ]] && \
    convert "$SCRIPT_DIR/assets/fuchs.png" -resize 200x200 "$PLYMOUTH_DIR/logo.png" 2>/dev/null || true
convert -size 1920x1080 xc:#15161A "$PLYMOUTH_DIR/background.png" 2>/dev/null || true

plymouth-set-default-theme snowfox 2>/dev/null || warn "plymouth-set-default-theme failed"
# Rebuild for ALL installed kernels so the logo is in the initramfs of the
# kernel that boots first (the later XanMod install builds its own).
update-initramfs -u -k all 2>/dev/null || warn "update-initramfs failed"

success "Boot screen ready"

set_grub_theme
# "splash" must be on the command line from the very first boot,
# otherwise Plymouth only shows up after the kernel phase ran.
apply_boot_params
info "GRUB theme and boot configuration complete"