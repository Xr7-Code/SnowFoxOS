# SnowFoxOS v4 — Project Structure

```text
SnowFoxOS/
├── VERSION                         # single source of truth for the version (semver, e.g. "4.0.0-dev");
│                                   # read via lib/utils.sh:get_version() — no hardcoded versions elsewhere
├── install.sh                      # entry point: interactive full flow (default) or --phase <name> [--defaults]
│                                   #   source order: utils.sh → phase.sh → phase_parse_args → dns_setup.sh
├── snowfox                         # CLI dispatcher → /usr/local/bin/snowfox (uses only cli/)
├── lib/                            # installer runtime modules (sourced by install.sh, no set -e here)
│   ├── utils.sh                    #   colors, logging, ask_install (defaults-aware), wait_apt, get_version
│   ├── phase.sh                    #   --phase/--defaults parsing, phase_modules(), chroot guards:
│   │                               #   require_systemd_session, systemd_safe, chroot systemctl shim,
│   │                               #   detect_target_user (uid 1000 in phase mode)
│   ├── dns_setup.sh                #   DNS + DoT bootstrap (runs before any apt install)
│   ├── locale_setup.sh             #   locale/keyboard (interactive in full mode, d-i defaults in phases)
│   ├── checksums.sh                #   pinned checksums for downloaded artifacts (fail-closed)
│   ├── base_system.sh              #   step 1: BASE_PACKAGES array, apt, i386, Xwrapper, audit_recommends()
│   ├── kernel_drivers.sh           #   step 2: AVX2 → XanMod LTS / Debian fallback, GPU stacks, exit 75 offline
│   ├── desktop_environment.sh      #   step 3: i3, polybar, rofi, dunst, picom, foxdock build
│   ├── audio_terminal.sh           #   step 4: PipeWire/WirePlumber, kitty
│   ├── default_apps.sh             #   step 5: PCManFM, geany, flameshot, mpv (+ interactive optional)
│   ├── performance_security.sh     #   step 8: zram, sysctl, UFW, unattended-upgrades, AIDE
│   ├── boot_screen.sh              #   step 9: Plymouth + GRUB theme (installed system)
│   ├── theming_finishing.sh        #   step 10: theme engine setup, GTK 2/3/4, MIME, fonts, cursor
│   ├── cleanup_final.sh            #   autoremove, purge build deps
│   ├── firstboot.sh                #   phase "firstboot": session completion, GPU retry, AIDE baseline
│   ├── theme_engine.sh             #   palette engine used by cli/theme.sh
│   ├── system_setup.sh             #   GRUB/Plymouth helpers (set_grub_theme), loaded before modules
│   ├── browser_selection.sh        #   not part of any phase (v4: browsers via `snowfox stash`)
│   ├── mesh_module.sh              #   not part of any phase
│   └── gaming_ai.sh                #   not part of any phase
├── cli/                            # snowfox CLI modules (system runtime; never sources lib/)
├── foxdock/                        # dock in C (Xlib + Imlib2), built during install
├── configs/                        # desktop configurations → ~/.config/ (i3, polybar, rofi, kitty,
│                                   # dunst, picom, gtk*, snowfox/themes, scripts, foxdock/dock.conf)
├── completions/                    # bash completion
├── assets/  wallpapers/            # logo assets, wallpaper (also used as ISO branding background)
├── installer/                      # ISO runtime payload (single source of truth)
│   ├── README.md
│   ├── phases.md                   # phase table + chroot rules + ISO handover documentation
│   ├── preseed/snowfox.preseed     # d-i preseed (localization/passwords stay interactive);
│   │                               # late_command extracts the overlay tarball from /cdrom/simple-cdd/
│   ├── overlay/                    # shipped to /target/snowfox-install by late_command, run in-target:
│   │   ├── late.sh                 #   orchestrator (user detect, SecureBoot warning, build-stamp, steps)
│   │   ├── 10-apt-policy.sh        #   99-snowfox policy, components, apt-get update (offline tolerated)
│   │   ├── 20-base.sh              #   repo snapshot → /opt/snowfox-src, install.sh --phase iso-base
│   │   ├── 30-gpu.sh               #   install.sh --phase iso-gpu (exit 75 → firstboot-pending marker)
│   │   ├── 40-firstboot.sh         #   firstboot payload + systemd unit (symlink fallback for chroot)
│   │   └── firstboot/              #   snowfox-firstboot.service + firstboot.sh (retry, browser option)
│   └── apt/99-snowfox              # APT policy (no recommends/suggests), installed on both paths
├── iso-builder/                    # builds the bootable Debian 12 installer ISO (simple-cdd, v2:
│   │                               # single xorriso master run, no post-build ISO modification)
│   ├── README.md                   # layout, build host, CI, simple-cdd 0.6.9 adaptations (re-verified)
│   ├── BOOT-RELIABILITY.md         # boot paths (BIOS USB / UEFI USB / CD) + how CI proves each
│   ├── build.sh                    # entry: steps 00→40, tees to output/build-<ts>.log
│   ├── .gitignore                  # output/, overlay/, cache/, mirror/, profiles/
│   ├── config/
│   │   ├── build.conf              # DIST/ARCH/mirrors/ISO_VERSION/DISKINFO/VOLID/DISKTYPE/
│   │   │                           # SERIAL_CONSOLE/MAX_ISO_GB (1.3)/BRANDING/FIRSTBOOT_INSTALL_BROWSER/GPG_KEY
│   │   ├── packages.base.list      # GENERATED from lib/ (gen-package-list.sh) — installed into /target; never hand-edited
│   │   ├── packages.pool.list      # GENERATED POOL_ONLY UEFI bootloader supplements — pool only, staged as snowfox.downloads
│   │   ├── packages.firmware.list  # WLAN + GPU firmware for the installer environment
│   │   └── branding/snowfox-theme/ # installer menu theme + splash (BIOS isolinux AND GRUB/UEFI)
│   ├── scripts/
│   │   ├── lib.sh                  # shared paths, config load, ib_* helpers
│   │   ├── 00-check-env.sh         # Debian 12 host, tools (incl. mtools/dosfstools), OVMF, ≥25 GB, network
│   │   ├── 10-prepare-overlay.sh   # git archive HEAD → overlay/snowfox/repo/, build-stamp, tar.gz
│   │   ├── gen-package-list.sh     # lib/ arrays + apt-get install calls → packages.base.list (--check)
│   │   ├── 20-build-iso.sh         # simple-cdd workspace (generated profiles/conf) + two-stage build;
│   │   │                           # measures pool size / package count / ISO size vs MAX_ISO_GB
│   │   ├── disc-end-hook.sh        # DISC_END_HOOK: branding + boot-menu surgery on the disc TREE
│   │   │                           # (runs inside debian-cd BEFORE xorriso — replaces v1's branding.sh)
│   │   ├── 30-verify-iso.sh        # size + boot-structure gates (isohybrid MBR, GPT, El Torito BIOS+EFI,
│   │   │                           # boot-info-table), content checks, pool spot-check, USB boot tests
│   │   │                           # (dd-written stick as disk: SeaBIOS + OVMF)
│   │   └── 40-sign.sh              # SHA256SUMS (+ gpg detach when GPG_KEY set)
│   └── output/                     # gitignored: build dir, partial mirror, ISO, logs
├── tests/
│   ├── qemu-install-test.sh        # QEMU harness: --smoke (SeaBIOS+OVMF boot), --offline, --online,
│   │                               # --usb (dd-written stick attached as disk — the real USB path)
│   └── expect-install.exp          # d-i driver over serial console (language/keyboard/user/partman)
├── docs/PACKAGES.md                # recommends-off audit method + ISO pool exclusions
├── .github/workflows/iso-build.yml # CI: workflow_dispatch + nightly cron + v* tags; build → verify
│                                   # (boot-structure gates + USB boot tests) → sign → upload;
│                                   # optional/nightly full offline install test from the stick
├── PROJECT_STRUCTURE.md            # this file
├── master-plan.md                  # v4 master plan (spec, prompts, roadmap)
├── README.md  LICENSE
```

## Install paths

| Path | Invocation | Mode |
|---|---|---|
| git-clone | `sudo bash install.sh` | interactive full flow (unchanged) |
| ISO | d-i preseed → `install.sh --phase iso-base/iso-gpu --defaults` → firstboot service | never prompts |

Package arrays in `lib/` are the single source of truth;
`iso-builder/config/packages.base.list` (installed into `/target`) and
`iso-builder/config/packages.pool.list` (ISO pool only, staged as
`profiles/snowfox.downloads`) are generated from them
(`gen-package-list.sh --check` verifies freshness).
