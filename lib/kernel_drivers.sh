#!/usr/bin/env bash
# ============================================================
#  SnowFoxOS v4 — Kernel and Drivers Setup
#  Copyright (c) 2026 Alexander Valentin Ludwig (Xr7-Code)
# ============================================================

source "$SCRIPT_DIR/lib/utils.sh"

# iso-gpu: fail fast with exit 75
if [[ "${SNOWFOX_PHASE:-full}" == "iso-gpu" ]]; then
    if [[ "${SNOWFOX_NETWORK:-online}" == "offline" ]] || \
       ! curl -fsS --head --max-time 15 \
           "${DEBIAN_MIRROR:-https://deb.debian.org/debian}/dists/bookworm/Release" \
           >/dev/null 2>&1; then
        warn "Network unavailable — keeping the stock Debian kernel (exit 75)"
        install -d -m 0755 /var/lib/snowfox
        touch /var/lib/snowfox/firstboot-pending 2>/dev/null || true
        return 75 2>/dev/null || exit 75
    fi
fi

if [[ "${SNOWFOX_PHASE:-full}" == "full" ]]; then
    info "Configuring system locales (de_AT, en_US)..."
    apt-get install -y locales
    sed -i 's/^# *de_AT.UTF-8 UTF-8/de_AT.UTF-8 UTF-8/' /etc/locale.gen
    sed -i 's/^# *en_US.UTF-8 UTF-8/en_US.UTF-8 UTF-8/' /etc/locale.gen
    grep -q "^de_AT.UTF-8 UTF-8" /etc/locale.gen || echo "de_AT.UTF-8 UTF-8" >> /etc/locale.gen
    grep -q "^en_US.UTF-8 UTF-8" /etc/locale.gen || echo "en_US.UTF-8 UTF-8" >> /etc/locale.gen
    locale-gen
    update-locale LANG=de_AT.UTF-8
    success "Locales set (de_AT.UTF-8, en_US.UTF-8)"
else
    info "ISO phase: keeping installer-selected locale"
fi

info "Checking CPU & system compatibility..."
USE_XANMOD=false
grep -q "avx2" /proc/cpuinfo && USE_XANMOD=true \
    || warn "CPU does not support AVX2 — using standard Debian kernel"
if grep -qx 'xanmod=false' /etc/snowfox-answers 2>/dev/null; then
    USE_XANMOD=false
    info "XanMod not selected in the installer"
fi

# Only NVIDIA needs out-of-tree modules; clang/llvm are a large download.
if lspci 2>/dev/null | grep -iE 'vga|3d|display' | grep -qi nvidia; then
    info "Installing DKMS tools..."
    wait_apt
    apt-get install -y --no-install-recommends dkms libdw-dev clang lld llvm
    success "DKMS tools installed"
fi

if $USE_XANMOD; then
    info "Installing XanMod LTS kernel..."
    dpkg --configure -a 2>/dev/null || true
    apt-get -f install -y 2>/dev/null || true
    mkdir -p /etc/apt/keyrings
    if wget -qO - https://dl.xanmod.org/archive.key \
        | gpg --dearmor --yes -o /etc/apt/keyrings/xanmod-archive-keyring.gpg; then
        echo "deb [signed-by=/etc/apt/keyrings/xanmod-archive-keyring.gpg] http://deb.xanmod.org bookworm main" \
            > /etc/apt/sources.list.d/xanmod-release.list
        wait_apt; apt-get update -qq; wait_apt
        DEBIAN_FRONTEND=noninteractive apt-get install -y linux-xanmod-lts-x64v3 \
            && success "XanMod LTS kernel installed (active after reboot)" \
            || { warn "XanMod failed — falling back to Debian kernel"; USE_XANMOD=false; }
    else
        warn "XanMod GPG key download failed — falling back to Debian kernel"
        USE_XANMOD=false
    fi
fi

if ! $USE_XANMOD; then
    info "Installing standard Debian kernel (compatible with older hardware)..."
    apt-get install -y linux-image-amd64 linux-headers-amd64 firmware-linux
    success "Standard Debian kernel installed"
fi

# GRUB: kernel parameters, EliteDesk USB rules, GRUB_DEFAULT=0 and the
# fallback timeout live in apply_boot_params() (lib/system_setup.sh) so the
# ISO installer applies them in iso-base too. GRUB_THEME / TERMINAL / GFXMODE
# stay owned by set_grub_theme().
apply_boot_params "$USE_XANMOD"
success "Boot configuration updated (fallback entry preserved)"

apt-get install -y firmware-misc-nonfree 2>/dev/null || true
# Intel Sound Open Firmware: laptops from Tiger Lake / Alder Lake on (and many
# AMD ones) get no sound card at all without it; PipeWire then shows only
# "Dummy Output". Separate call so one missing package cannot block the other.
apt-get install -y firmware-sof-signed 2>/dev/null || warn "firmware-sof-signed not installed (no sound on newer laptops until it is)"

if lsusb 2>/dev/null | grep -qi "fritz\|0bda\|2357"; then
    modprobe mt76x2u 2>/dev/null \
        && success "Fritz USB AC 860 driver loaded" \
        || warn "Fritz USB driver not found — verify after reboot"
fi

cat > /etc/udev/rules.d/70-usb-wlan-power.rules <<'EOF'
ACTION=="add", SUBSYSTEM=="usb", ATTR{idVendor}=="057c", ATTR{power/control}="on"
ACTION=="add", SUBSYSTEM=="usb", DRIVER=="mt76x2u", ATTR{power/control}="on"
EOF

if lspci -k 2>/dev/null | grep -qi "RTL8821CE"; then
    cat > /etc/modprobe.d/rtw88.conf <<'EOF'
options rtw88_core disable_lps_deep=y
options rtw88_pci disable_aspm=y
EOF
    modprobe rtw88_8821ce 2>/dev/null \
        && success "rtw88_8821ce module loaded" \
        || warn "rtw88_8821ce module not found — verify after reboot"
    echo "rtw88_8821ce" > /etc/modules-load.d/rtw88-8821ce.conf
fi

if grep -qi "AuthenticAMD" /proc/cpuinfo; then
    apt-get install -y amd64-microcode
    success "AMD CPU microcode installed"
else
    apt-get install -y intel-microcode
    success "Intel CPU microcode installed"
fi

step "2/10 — Hardware analysis & drivers"

GPU_INFO=$(lspci 2>/dev/null | grep -iE 'vga|3d|display')
HAS_NVIDIA=false; HAS_AMD=false; HAS_INTEL=false
echo "$GPU_INFO" | grep -qi "nvidia" && HAS_NVIDIA=true
echo "$GPU_INFO" | grep -qi "amd"    && HAS_AMD=true
echo "$GPU_INFO" | grep -qi "intel"  && HAS_INTEL=true

if $HAS_NVIDIA; then
    info "NVIDIA GPU detected: selecting the matching Debian driver..."

    # XanMod kernels are built with clang/LLD: out-of-tree modules (DKMS)
    # need the same toolchain.
    apt-get install -y clang lld || true
    for alt in clang clang++ lld ld.lld; do
        [[ -x "/usr/bin/${alt}-19" ]] && \
            update-alternatives --install "/usr/bin/$alt" "$alt" "/usr/bin/${alt}-19" 100 2>/dev/null || true
    done

    if $HAS_AMD; then
        cat > /etc/modprobe.d/amdgpu.conf <<'EOF'
options amdgpu bpc=8
options amdgpu dc=1 dcfeaturemask=0x8
options amdgpu dpm=1
options amdgpu audio=0
options amdgpu runpm=0
EOF
        success "amdgpu hybrid freeze fix installed"
    fi

    # Hardware-specific driver from Debian's own non-free archive (no CUDA
    # repo): nvidia-detect names the package for THIS card, e.g.
    # nvidia-driver (current cards), nvidia-tesla-470-driver or
    # nvidia-legacy-390xx-driver (older cards).
    NVIDIA_PKG=""
    wait_apt
    if apt-get install -y nvidia-detect >/dev/null 2>&1; then
        NVIDIA_PKG="$(nvidia-detect 2>/dev/null \
            | awk '/recommended to install the/ { getline; gsub(/^[ \t]+|[ \t]+$/, ""); print; exit }')"
    fi
    [[ "$NVIDIA_PKG" =~ ^nvidia-[a-z0-9.-]+$ ]] || NVIDIA_PKG=""

    if [[ -z "$NVIDIA_PKG" ]]; then
        warn "nvidia-detect gave no driver recommendation: keeping the open Nouveau driver"
    else
        info "nvidia-detect recommends: $NVIDIA_PKG"

        # DKMS builds the module while the package installs, so the headers
        # of every installed kernel must already be there.
        for kdir in /lib/modules/*/; do
            kver="$(basename "$kdir")"
            apt-get install -y "linux-headers-${kver}" 2>/dev/null \
                || warn "No headers package for ${kver}: DKMS cannot build for it"
        done

        wait_apt
        if DEBIAN_FRONTEND=noninteractive apt-get install -y --install-recommends \
                "$NVIDIA_PKG" vulkan-tools; then
            _nvidia_dkms_ok() {   # $1 = kernel version
                dkms status -k "$1" 2>/dev/null | grep -qi 'nvidia.*installed'
            }
            _nvidia_missing_for=()
            for kdir in /lib/modules/*/; do
                kver="$(basename "$kdir")"
                [[ -e "/lib/modules/${kver}/build" ]] || continue
                _nvidia_dkms_ok "$kver" && continue
                dkms autoinstall -k "$kver" >/dev/null 2>&1 || true
                _nvidia_dkms_ok "$kver" || _nvidia_missing_for+=("$kver")
            done

            if (( ${#_nvidia_missing_for[@]} == 0 )); then
                success "NVIDIA driver ($NVIDIA_PKG) built for all installed kernels"
            elif printf '%s\n' "${_nvidia_missing_for[@]}" | grep -qi xanmod; then
                # The Debian driver branch cannot be built for this XanMod
                # kernel. A working GPU driver beats a faster kernel, so
                # fall back to the stock Debian kernel (which DKMS can build for).
                warn "NVIDIA module does not build for: ${_nvidia_missing_for[*]}"
                warn "Falling back to the stock Debian kernel so the NVIDIA driver works"
                apt-get install -y linux-image-amd64 linux-headers-amd64 || true
                apt-get purge -y $(dpkg -l | awk '/^ii/ && /xanmod/ {print $2}') 2>/dev/null || true
                apt-get autoremove -y >/dev/null 2>&1 || true
                USE_XANMOD=false
                install -d -m 0755 /var/lib/snowfox
                echo "xanmod-removed: NVIDIA ($NVIDIA_PKG) does not build for it" \
                    > /var/lib/snowfox/nvidia-kernel-fallback
                dkms autoinstall >/dev/null 2>&1 || true
                update-initramfs -u -k all >/dev/null 2>&1 || true
            else
                warn "NVIDIA module missing for: ${_nvidia_missing_for[*]} (after reboot: sudo dkms autoinstall)"
            fi
        else
            warn "Installing $NVIDIA_PKG failed: keeping the open Nouveau driver"
        fi
    fi
    success "NVIDIA stack configured"

elif $HAS_AMD; then
    apt-get install -y \
        firmware-amd-graphics \
        mesa-vulkan-drivers \
        mesa-va-drivers \
        libvulkan1 \
        vulkan-tools \
        libgl1-mesa-dri
    cat > /etc/modprobe.d/amdgpu.conf <<'EOF'
options amdgpu bpc=8
options amdgpu dc=1
options amdgpu dpm=1
EOF
    success "AMD stack installed"

elif $HAS_INTEL; then
    apt-get install -y \
        intel-media-va-driver-non-free \
        i965-va-driver \
        libva-drm2 libva-x11-2 vainfo \
        libvulkan1 \
        vulkan-tools \
        mesa-vulkan-drivers \
        libgl1-mesa-dri \
        libosmesa6 2>/dev/null || true
    success "Intel stack installed"
fi

IS_LAPTOP=false
CHASSIS=$(cat /sys/class/dmi/id/chassis_type 2>/dev/null || echo 0)
[[ "$CHASSIS" =~ ^(8|9|10|14)$ ]] && IS_LAPTOP=true
compgen -G "/sys/class/power_supply/BAT*" >/dev/null && IS_LAPTOP=true
export IS_LAPTOP

if $IS_LAPTOP; then
    # thermald protects against overheating; TLP is deliberately not installed
    # (SnowFoxOS runs without power saving).
    apt-get install -y thermald xserver-xorg-input-libinput
    systemd_safe enable thermald
fi

# The NVIDIA fallback may have swapped XanMod for the stock kernel.
apply_boot_params "$USE_XANMOD"
success "GPU drivers configured"