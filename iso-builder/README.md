# SnowFoxOS ISO Builder

Builds a **bootable Debian 12 (Bookworm) installer ISO** for SnowFoxOS
via `simple-cdd`. The ISO embeds a pristine repo snapshot
(`git archive HEAD`) and runs the same `install.sh` as the git-clone
path — in the non-interactive **phase mode** (`--phase`, `--defaults`).
The git-clone install path behaves 100% unchanged.

## Hard rules

1. Bash everywhere: `#!/usr/bin/env bash`, `set -euo pipefail`,
   meaningful errors, `shellcheck`-clean.
2. The ISO install must never prompt: phase mode implies `--defaults`.
3. The installed system must always boot, even fully offline: stock
   Debian kernel fallback; the first-boot service retries the GPU
   step later (exit code 75 = "network unavailable").
4. Never preseed passwords (public ISO).
5. Debian 12 only; amd64 only.

## Layout

```text
iso-builder/
├── build.sh                    # entry: runs scripts/00→40, tees to output/build-<ts>.log
├── .gitignore                  # output/, overlay/, cache/, mirror/
├── config/
│   ├── build.conf              # DIST, ARCH, mirrors, DISKTYPE,
│   │                           # MAX_ISO_GB, FIRSTBOOT_INSTALL_BROWSER, GPG_KEY
│   ├── snowfox.preseed → ../installer/preseed/snowfox.preseed
│   ├── packages.base.list      # GENERATED from lib/ (never hand-maintained)
│   ├── packages.firmware.list  # WLAN + GPU firmware needed during install
│   └── branding/               # installer GRUB theme (GRUB/UEFI) + BIOS
│                               # menu splash (isolinux/vesamenu)
├── scripts/
│   ├── lib.sh                  # shared paths, config load, helpers
│   ├── 00-check-env.sh         # Debian 12 host, tools, ≥25 GB free, network
│   ├── 10-prepare-overlay.sh   # git archive HEAD → repo/, build-stamp, tar.gz
│   ├── gen-package-list.sh     # lib/ package arrays → packages.base.list
│   ├── 20-build-iso.sh         # build-simple-cdd invocation
│   ├── 30-verify-iso.sh        # preseed/pool/size checks, SeaBIOS + OVMF boot
│   └── 40-sign.sh              # SHA256SUMS (+ GPG detach if GPG_KEY set)
└── output/                     # gitignored (build dir, mirror, ISO, logs)
```

The **runtime payload lives in `installer/`** (see `installer/README.md`):
`installer/preseed/snowfox.preseed` and `installer/overlay/` are the
single sources of truth; this folder only *assembles* them into the
image. Nothing is duplicated.

## Build host requirements

Debian 12 (Bookworm), ~25 GB free disk (the first build downloads a
partial mirror), network access, and:

```bash
sudo apt install simple-cdd xorriso rsync genisoimage reprepro \
    shellcheck qemu-system-x86 qemu-utils ovmf expect p7zip-full \
    curl git gnupg
```

`build-simple-cdd` refuses to run as root — run `./build.sh` as a
regular user.

## Usage

```bash
./iso-builder/build.sh                  # full: env check → overlay → ISO → verify → sign
./iso-builder/build.sh --from 20-build-iso.sh   # resume
./iso-builder/build.sh --no-verify      # build only
```

Environment overrides:

- `ISO_BUILDER_OUTPUT_DIR` — build/output directory (default `iso-builder/output`).
  The partial mirror needs ~25 GB, so point this elsewhere on small filesystems.
- `ISO_BUILDER_ALLOW_HOST=1` — skip the Debian 12 host check (CI runners).
- `ISO_BUILDER_SKIP_BOOT_TESTS=1` — skip the QEMU boot smoke test in
  `30-verify-iso.sh` (size, preseed, overlay and pool checks still run).
- `ISO_BUILDER_BOOT_TIMEOUT` — seconds the boot smoke test waits for the
  bootloader banner (default 120; CI: 180).
- `FIRSTBOOT_INSTALL_BROWSER` — exported value wins over `build.conf`
  (`none|zen`): browser that firstboot installs after the ISO install.

## CI / GitHub Actions

`.github/workflows/iso-build.yml` builds the ISO on GitHub's runners:

- **Button:** repository → *Actions* tab → **ISO build** → *Run workflow*.
  Inputs: `boot_test` (`smoke|none` — small QEMU boot smoke test on/off;
  deep install testing happens on real hardware) and `install_browser`
  (`none|zen`). Or via CLI:
  `gh workflow run iso-build.yml -f boot_test=smoke -f install_browser=zen`
- **Automatic:** every push of a `v*` tag builds an ISO and attaches it
  (≤ 2 GiB) plus `SHA256SUMS` to a GitHub release for that tag. Tag
  builds always run the boot smoke test.
- Artifacts (ISO + checksums + boot logs + the simple-cdd tool logs
  from `build/tmp/log/`, 14-day retention) are attached to every run.
  The partial Debian mirror is cached across runs
  (`simple-cdd-mirror-<os>-bookworm`), so only the first build is slow.
- The build runs in a `debian:12` container on an Ubuntu runner; the
  build/verify/sign steps execute as an unprivileged `builder` user and
  write to `/mnt` via `ISO_BUILDER_OUTPUT_DIR` because the workspace
  disk is small.
- **Boot smoke test (small by design):** `expect` boots the ISO in QEMU
  under SeaBIOS and OVMF (TCG — no KVM on hosted runners) and requires
  boot progress on the serial console
  (`ISO_BUILDER_BOOT_TIMEOUT`, CI: 180 s, bound: default 120 s): the
  BIOS path prints the ISOLINUX banner on serial, while the UEFI
  path's GRUB renders on VGA only (gfxterm is serial-silent) and the
  kernel boots quiet — there the first serial output is the d-i TUI
  itself, which counts as a pass. It does
  not drive the installer: the d-i menu system cannot be driven over
  serial at all, and full installs (partman, locales, late.sh) are
  validated on real hardware instead. Static gates before that check
  the extracted boot configuration: non-zero auto-boot `TIMEOUT`
  (`BOOT_TIMEOUT="50"` in the simple-cdd conf; d-i otherwise ships
  `timeout 0`), `console=ttyS0` in the kernel parameters, and no
  Graphical install entry left in either boot menu. On failure the
  last 80 serial-log lines are printed to stderr and the log is copied
  next to the ISO for the artifact upload.

### Real hardware

- **Boot menu branding:** both menus are rebranded by
  `scripts/branding.sh` — snowfox splash, menu titles and F-key help
  screens say SnowFoxOS (verify gates on it); the d-i startup splash is
  disabled via the preseed (`debian-installer/splash boolean false`).
  The d-i TUI header (`[!!] ...` dialogs) is installer-internal and
  stays stock.
- **Safe mode:** both menus carry an `Install (safe mode, ACPI off)`
  entry (`vga=normal acpi=off nomodeset`) for boards with broken ACPI
  firmware — the official d-i troubleshooting (installation guide
  §5.4.2/§5.4.4) recommends boot parameters when the kernel hangs
  during boot. If a machine hangs with ACPI BIOS errors, boot the safe
  entry first, then update the motherboard firmware.
- The QEMU smoke tests prove the image boots in BIOS and UEFI mode;
  a hang on one specific board is a firmware/ACPI issue on that board,
  not an image defect — cross-check with the stock Debian netinst.

## How the image is wired

- **Profile:** `profiles/snowfox.preseed` ← `installer/preseed/snowfox.preseed`;
  `profiles/snowfox.packages` ← `config/packages.base.list` +
  `config/packages.firmware.list`; `profiles/snowfox.extra` ← the
  overlay tarball. simple-cdd places `.extra` files under `/simple-cdd/`
  on the image, i.e. `/cdrom/simple-cdd/` in the installer environment.
- **Handover:** the preseed `late_command` extracts
  `/cdrom/simple-cdd/snowfox-overlay.tar.gz` to `/target/snowfox-install`
  and runs `in-target bash /snowfox-install/late.sh`, which orchestrates
  `10-apt-policy → 20-base → 30-gpu → 40-firstboot` (see
  `installer/phases.md`).
- **Pool:** simple-cdd sets `NORECOMMENDS=1` — the pool contains the
  explicit package closure only. That is why every required
  recommends-only package must appear explicitly in `lib/` arrays
  (audit: `docs/PACKAGES.md`).
- **Size:** target ≤ 4 GiB (FAT32-stick compatibility), enforced by
  `30-verify-iso.sh` via `MAX_ISO_GB`.

### Adaptations from the v3 work order (simple-cdd 0.6.9 realities)

| Work order §6 says | Bookworm simple-cdd 0.6.9 actually supports | Done here |
|---|---|---|
| `--arch`, `--language`, `--country`, `--iso-volume` CLI flags | not offered as CLI options | set via the generated `--conf` file (`arch`); `language`/`country`/volume-id are not supported and stay at d-i defaults (localization stays fully interactive: standard Debian questions language → location → keyboard, answers inherited by the installed system via `lib/locale_setup.sh`) |
| `--extra-files overlay/` | not offered | overlay packed as `snowfox-overlay.tar.gz`, shipped via `profiles/snowfox.extra` → `/cdrom/simple-cdd/` |
| `cp -a /cdrom/snowfox` in late_command | files land under `/cdrom/simple-cdd/` | late_command extracts the tarball from `/cdrom/simple-cdd/` |
| ISO volume id settable | not supported at build time | set post-build by `scripts/branding.sh` (re-master, see below) |
| single `build-simple-cdd` call | partial mirror lacks DEP-11 metadata and some xorriso builds lack Jigdo support | two-stage build (`--mirror-only`, then dep11 files fetched from the upstream Release, then `--build-only`) with `NONFREE_COMPONENTS` exported and `MAXJIGDOS=0` |
| n/a | xorriso modify mode (`-boot_image any keep`) does not re-patch the isolinux boot info table → ISO dies with `Image checksum error` | branding re-masters from a full tree extract, replaying the original master command recorded by debian-cd in `/.disk/mkisofs` (needs the `isolinux` package for `isohdpfx.bin`) |
| n/a | simple-cdd's `use_serial_console` defaults to `console=ttyS0,115200` only — that would make `/dev/console` (and the interactive d-i UI) serial-only on real hardware | `serial_console_opts="ttyS0,115200 console=tty0"`: kernel log on both, d-i UI stays on VGA |
| n/a | the d-i boot menu (`vesamenu.c32`) does not support the serial console (syslinux advanced menu system): renders on VGA only, reads only the PS/2 keyboard — and d-i ships `timeout 0` (menu waits forever) | `BOOT_TIMEOUT="50"` in the simple-cdd conf: the menu auto-boots the default entry after 5 s (BIOS and UEFI) |
| d-i defaults to the Graphical install entry (`gtk.cfg` holds `menu default`; the first grub menuentry is GRUB's default); the text-mode TUI is the supported path | same | `scripts/branding.sh` removes every Graphical install entry from both boot menus (isolinux gtk cfgs + grub menuentries) and makes `label install` the explicit `menu default` |
| n/a | simple-cdd exports `KERNEL_PARAMS` for debian-cd to splice into the boot entries (preseed, profile, serial console) — but CI images provably reached the ISO without it | `scripts/branding.sh` injects the same parameters idempotently (guarded per line) into every isolinux `append` and grub `linux` line; simple-cdd tool logs (`build/tmp/log/`) are uploaded for diagnosis |
| n/a | the BIOS boot menu (isolinux/vesamenu) uses d-i's stock `splash.png` background — branding only covered GRUB (UEFI) | `scripts/branding.sh` replaces the isolinux `splash.png` with a 640x480 copy of the theme background; verify gates on its hash |
| n/a | d-i ships `timeout 0` and the boot entries carry no `menu default` | verify + branding add `menu default` **inside** the `label install` block (appending it at the file end would attach it to the `label menu` re-entry and make the BIOS menu re-display forever instead of booting) |
| n/a | the original `set theme=` line deep in `grub.cfg` overrides any earlier theme assignment | branding removes every original theme assignment; the snowfox theme prefix is the only one (gated) |
| n/a | boot menu titles and F1–F10 help screens say "Debian GNU/Linux"; the d-i startup splash shows the Debian logo | menu titles + help screens rebranded to SnowFoxOS (gated: no `Debian` string left in the BIOS menu or grub.cfg); `debian-installer/splash boolean false` in the preseed disables the d-i logo splash |
| n/a | nothing checks the boot configuration until the (slow) boot test runs | verify extracts `isolinux/*.cfg` + `boot/grub/grub.cfg` and gates on `console=ttyS0`, a non-zero auto-boot `TIMEOUT` and a Graphical-install-free menu before any emulator starts |

## Pool completeness (release blocker)

Any package missing from the no-recommends closure breaks the offline
install. `30-verify-iso.sh` spot-checks every package from both lists
against the ISO pool, and `tests/qemu-install-test.sh` runs full
offline (`-net none`) and online installs in QEMU. WLAN firmware must
be in the pool or the installer cannot see Wi-Fi cards.

## Secure Boot

XanMod and NVIDIA DKMS modules are unsigned. `late.sh` reads the
SecureBoot efivar and prints a loud warning when it is enabled.
Keep Secure Boot off for the full GPU experience.

## Package list rules

`config/packages.base.list` is **generated**
(`scripts/gen-package-list.sh`) from the `lib/` package arrays and
`apt-get install` calls of the ISO-path modules. Exclusions are
documented in the generator and in `docs/PACKAGES.md`:

- XanMod kernel (external repo; offline ISO boots the stock Debian kernel)
- `clang-19`/`lld-19` (not in bookworm; `kernel_drivers.sh` falls back)
- NVIDIA CUDA-repo packages (network-only path)
- `vlc`, `gimp`, `codium`, `onlyoffice-desktopeditors`, `yt-dlp`, `nodejs`,
  `gum` (interactive/full-phase optional; installed later via `snowfox stash`)
- no i386 packages in the pool (multiarch gets enabled in step 1; 32-bit
  libs arrive later via network for Steam)
