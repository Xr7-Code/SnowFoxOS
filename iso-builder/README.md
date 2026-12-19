# SnowFoxOS ISO Builder (v2)

Builds a **bootable Debian 12 (Bookworm) installer ISO** for SnowFoxOS
via `simple-cdd`. The ISO embeds a pristine repo snapshot
(`git archive HEAD`) and runs the same `install.sh` as the git-clone
path — in the non-interactive **phase mode** (`--phase`, `--defaults`).
The git-clone install path behaves 100% unchanged.

**v2 in one sentence:** the ISO is mastered exactly once by debian-cd;
nothing ever modifies the finished image, and CI proves BIOS *and* UEFI
boot from a dd-written USB stick. See [BOOT-RELIABILITY.md](BOOT-RELIABILITY.md)
for why v1 (post-build xorriso re-master in `branding.sh`) broke USB boot
on real hardware and how every boot path is now verified.

## Hard rules

1. Bash everywhere: `#!/usr/bin/env bash`, `set -euo pipefail`,
   meaningful errors, `shellcheck`-clean.
2. **Never modify a finished ISO.** All branding/boot-menu work happens
   on the disc tree via the debian-cd `DISC_END_HOOK`
   (`scripts/disc-end-hook.sh`) *before* xorriso assembles the image.
3. The ISO install must never prompt (except the deliberate d-i
   questions: language, location, keyboard, network incl. WLAN,
   username, passwords): phase mode implies `--defaults`.
4. The installed system must always boot, even fully offline: stock
   Debian kernel fallback; the first-boot service retries the GPU step
   later (exit code 75 = "network unavailable").
5. Never preseed passwords (public ISO).
6. Debian 12 only; amd64 only.
7. Size budget: the ISO must stay under `MAX_ISO_GB` (1.3 GiB) —
   FAT32-stick compatible, ~1 GB target. The verify step fails the
   build when over budget.

## Layout

```text
iso-builder/
├── build.sh                    # entry: runs scripts/00→40, tees to output/build-<ts>.log
├── BOOT-RELIABILITY.md         # boot paths (BIOS USB / UEFI USB / CD) + CI proof
├── .gitignore                  # output/, overlay/, cache/, mirror/, profiles/
├── config/
│   ├── build.conf              # DIST/ARCH/mirrors/ISO_VERSION/DISKINFO/VOLID/
│   │                           # DISKTYPE/SERIAL_CONSOLE/MAX_ISO_GB/BRANDING/
│   │                           # FIRSTBOOT_INSTALL_BROWSER/GPG_KEY
│   ├── packages.base.list      # GENERATED from lib/ (installed into /target; never hand-maintained)
│   ├── packages.pool.list      # GENERATED POOL_ONLY supplements (pool only, staged as snowfox.downloads)
│   ├── packages.firmware.list  # WLAN + GPU firmware needed during install
│   └── branding/snowfox-theme/ # installer menu theme + 640x480 splash
│                               # (BIOS isolinux menu AND GRUB/UEFI theme)
├── scripts/
│   ├── lib.sh                  # shared paths, config load, ib_* helpers
│   ├── setup-host.sh           # installs the build dependencies (apt, best-effort elsewhere)
│   ├── 00-check-env.sh         # x86_64 host, tools (incl. mtools/dosfstools),
│   │                           # OVMF, ≥25 GB, network, non-root, theme asset
│   ├── 10-prepare-overlay.sh   # git archive HEAD → repo/, build-stamp, tar.gz
│   ├── gen-package-list.sh     # lib/ arrays + apt-get install calls → packages.base.list
│   ├── 20-build-iso.sh         # simple-cdd workspace (profiles/conf) + two-stage
│   │                           # build; registers the DISC_END_HOOK; measures
│   │                           # pool size / package count / ISO size
│   ├── disc-end-hook.sh        # branding + boot-menu surgery on the disc TREE
│   │                           # (runs inside debian-cd, BEFORE xorriso)
│   ├── 30-verify-iso.sh        # size + boot-structure gates, content checks,
│   │                           # pool spot-check, USB boot tests (SeaBIOS+OVMF)
│   └── 40-sign.sh              # SHA256SUMS (+ gpg detach when GPG_KEY set)
└── output/                     # gitignored (build dir, mirror, ISO, logs)
```

The **runtime payload lives in `installer/`** (see `installer/README.md`):
`installer/preseed/snowfox.preseed` and `installer/overlay/` are the
single sources of truth; this folder only *assembles* them into the
image. Nothing is duplicated.

## Build host

Full support: **Debian 12 (Bookworm)**, Debian 11/13 and current Ubuntu
releases; ~25 GB free disk (the first build downloads a partial mirror),
network access, **x86_64**. On any other host the reliable route is an
x86_64 Debian 12 container or VM (the builder targets Debian 12 as the
*image* regardless of the host release).

```bash
bash iso-builder/scripts/setup-host.sh              # installs everything (apt; best-effort elsewhere)
# or manually:
sudo apt install simple-cdd xorriso rsync genisoimage reprepro \
    mtools dosfstools shellcheck qemu-system-x86 qemu-utils ovmf \
    expect p7zip-full curl git gnupg
```

`build-simple-cdd` refuses to run as root — run the build as a regular
user. A git checkout is preferred but **not required**: from a GitHub
zip / release tarball (no `.git`), the overlay carries a copy of the
working tree and the build-stamp records `commit=unknown`.

Notes:

- `--no-verify` builds without the qemu/OVMF/expect/p7zip stack —
  `00-check-env.sh` only demands those tools when the ISO will actually
  be verified (the same applies with `ISO_BUILDER_SKIP_BOOT_TESTS=1`
  for qemu/expect/OVMF alone).
- `shellcheck` and `qemu-img` are no longer hard build requirements
  (no build step uses them; keep them installed for development).

## Usage

```bash
bash iso-builder/build.sh                       # full: env → overlay → ISO → verify → sign
bash iso-builder/build.sh --from 20-build-iso.sh  # resume
bash iso-builder/build.sh --no-verify           # build only
```

Environment overrides:

- `ISO_BUILDER_OUTPUT_DIR` — build/output directory (default `iso-builder/output`).
  The partial mirror needs ~25 GB, so point this elsewhere on small filesystems.
- `ISO_BUILDER_ALLOW_HOST=1` — legacy no-op: non-Debian-12 hosts are only
  warned about now (the image is Debian 12 regardless of the host release).
- `ISO_BUILDER_SKIP_BOOT_TESTS=1` — skip the USB boot tests in
  `30-verify-iso.sh` (size, boot-structure, content and pool gates still run).
- `ISO_BUILDER_BOOT_TIMEOUT` — seconds the USB boot tests wait for the
  installer (default 120; CI: 180).
- `FIRSTBOOT_INSTALL_BROWSER` — exported value wins over `build.conf`
  (`none|zen`): browser that firstboot installs after the ISO install.

## CI / GitHub Actions

`.github/workflows/iso-build.yml` builds the ISO on GitHub's runners:

- **Button:** repository → *Actions* tab → **ISO build** → *Run workflow*.
  Inputs: `boot_test` (`smoke|none`) and `install_test`
  (`none|offline` — nightly/manual full offline install in QEMU from the
  dd-written stick). Or via CLI:
  `gh workflow run iso-build.yml -f boot_test=smoke -f install_test=none`
- **Automatic:** every push of a `v*` tag builds an ISO and attaches it
  plus `SHA256SUMS` to a GitHub release for that tag (release notes carry
  the Secure Boot note). Tag builds always run the boot tests. A nightly
  cron run (03:00 UTC) performs the full offline-install QEMU test.
- Artifacts (ISO + checksums + boot logs + simple-cdd tool logs, 14-day
  retention) are attached to every run; the partial Debian mirror is
  cached (`simple-cdd-mirror-<os>-bookworm`).
- The build runs in a `debian:12` container; build/verify/sign execute as
  an unprivileged `builder` user writing to `/mnt` via
  `ISO_BUILDER_OUTPUT_DIR`. Scripts are invoked with `bash` explicitly
  (git file modes are not preserved by all tooling).
- **Verify gates, in order:** size (≤ `MAX_ISO_GB`) → boot-structure gate
  (isohybrid MBR, 0x55AA, ESP partition entry, GPT, El Torito BIOS+EFI
  entries, boot-info-table consistency, efi.img contents) → content
  (preseed/overlay/package lists on the image, menus, branding, Secure
  Boot notes; the shipped preseeds must match the repo sources and must
  NOT preseed partitioning, interface or boot-device selection) → pool
  spot-check (every package from all lists present — release blocker) →
  **USB boot tests**: SeaBIOS
  and OVMF, each from a dd-written raw stick attached as a disk. The boot
  tests run on TCG (no KVM on hosted runners) and require the installer
  within `ISO_BUILDER_BOOT_TIMEOUT`. On failure the last 80 serial-log
  lines are printed and the log is copied next to the ISO for the
  artifact upload.

### Real hardware

- **Secure Boot must be OFF.** XanMod and NVIDIA DKMS modules are
  unsigned; the installer warns loudly when it detects enabled Secure
  Boot. The note is in both boot menus (GRUB title, F1 help), the README
  "ISO install" section and the release notes.
- **Safe mode:** both menus carry the d-i troubleshooting ladder
  (installation guide §5.4.2/§5.4.4):
  `Install (safe mode, no APIC)` (`noapic nolapic`) and, as the last
  resort, `Install (safe mode, ACPI off)` (`acpi=off nomodeset`). Try
  the no-APIC entry first for disk/partitioner or network errors:
  `acpi=off` also disables ACPI disk and NIC enumeration on many
  boards, which makes partman list the disk but fail on it, and cuts
  the offline installer off from the network. If a machine hangs with
  ACPI BIOS errors, boot the ACPI-off entry first, then update the
  motherboard firmware.
- The QEMU USB boot tests prove the image boots in BIOS and UEFI mode
  from a dd-written stick; a hang on one specific board is a
  firmware/ACPI issue on that board, not an image defect — cross-check
  with the stock Debian netinst.

## How the image is wired

- **Profile:** `profiles/snowfox.preseed` ← `installer/preseed/snowfox.preseed`;
  `profiles/default.preseed` ← `installer/preseed/default.preseed`, which
  overrides simple-cdd's stock default profile preseed (the stock one
  preseeded `netcfg/choose_interface=auto`, `partman-auto/method=regular`,
  the recipe and `partman/choose_partition`, silently skipping the
  interactive interface and partitioning questions; our version keeps only
  `preseed/early_command` to load the profile preseed);
  `profiles/snowfox.packages` ← `config/packages.base.list` +
  `config/packages.firmware.list`; `profiles/snowfox.downloads` ←
  `config/packages.pool.list` (POOL_ONLY UEFI bootloader supplements:
  downloaded into the ISO pool for d-i's grub-installer, never
  apt-installed into `/target`); `profiles/snowfox.extra` ← the
  overlay tarball. simple-cdd places `.extra` files under `/simple-cdd/`
  on the image, i.e. `/cdrom/simple-cdd/` in the installer environment.
  The profiles/ directory is **generated** by `20-build-iso.sh`
  (gitignored).
- **Handover:** the preseed `late_command` extracts
  `/cdrom/simple-cdd/snowfox-overlay.tar.gz` to `/target/snowfox-install`
  and runs `in-target bash /snowfox-install/late.sh`, which orchestrates
  `10-apt-policy → 20-base → 30-gpu → 40-firstboot` (see
  `installer/phases.md`).
- **Pool:** simple-cdd sets `NORECOMMENDS=1` — the pool contains the
  explicit package closure only. That is why every required
  recommends-only package must appear explicitly in `lib/` arrays
  (audit: `docs/PACKAGES.md`).
- **Size:** the build log prints pool size, .deb count and ISO size; the
  verify step enforces `MAX_ISO_GB=1.3`. If the pool ever exceeds the
  budget, cut exotic firmware and non-essential packages — never the
  offline-install capability.

## Adaptations from the v3 work order (simple-cdd 0.6.9 realities, re-verified for v2)

| Work order §6 says | Bookworm simple-cdd 0.6.9 actually supports | Done here (v2) |
|---|---|---|
| `--arch`, `--language`, `--country`, `--iso-volume` CLI flags | not offered as CLI options | set via the generated `--conf` file (`ARCH`); `language`/`country` stay unsupported (localization stays fully interactive: standard Debian questions language → location → keyboard, answers inherited by the installed system via `lib/locale_setup.sh`); volume id / disk info set PRE-ASSEMBLY via `VOLID`/`DISKINFO` (debian-cd `start_new_disc`) |
| `--extra-files overlay/` | not offered | overlay packed as `snowfox-overlay.tar.gz`, shipped via `profiles/snowfox.extra` → `/cdrom/simple-cdd/` |
| `cp -a /cdrom/snowfox` in late_command | files land under `/cdrom/simple-cdd/` | late_command extracts the tarball from `/cdrom/simple-cdd/` |
| ISO volume id settable | not supported at build time *by simple-cdd*; `start_new_disc` even overwrites `DISKINFO`/`VOLID` with Debian defaults | set pre-assembly by the DISC_END_HOOK (rewrites `/.disk/info`, `README.diskdefines` and the `.diskinfo`/`.volid` files `make_image` feeds to xorriso — **no post-build re-master anywhere**; v1's `branding.sh` xorriso modify run is gone — it failed to re-patch the isolinux boot-info-table and is the prime suspect for the USB boot breakage) |
| single `build-simple-cdd` call | partial mirror lacks DEP-11 metadata and some xorriso builds lack Jigdo support | two-stage build (`--mirror-only`, then dep11 files fetched from the upstream Release, then `--build-only`) with `NONFREE_COMPONENTS` exported and `MAXJIGDOS=0` |
| n/a | simple-cdd exports `KERNEL_PARAMS` (preseed, serial console, profiles) for debian-cd to splice into the boot entries | `20-build-iso.sh` writes the exact same string as `SNOWFOX_KERNEL_PARAMS`; the disc-end hook verifies both menus carry it and injects it idempotently if the splice did not happen |
| n/a | `use_serial_console` defaults to `console=ttyS0,115200` only — that would make `/dev/console` (and the interactive d-i UI) serial-only on real hardware | `serial_console_opts="ttyS0,115200 console=tty0"`: kernel log on both, d-i UI stays on VGA |
| n/a | the d-i boot menu (`vesamenu.c32`) does not support the serial console (syslinux advanced menu system): renders on VGA only — and d-i ships `timeout 0` (menu waits forever) | `BOOT_TIMEOUT="50"` in the conf: the menu auto-boots the default entry after 5 s (BIOS and UEFI) |
| d-i defaults to the Graphical install entry | same | disc-end hook removes every Graphical install entry from both boot menus and makes `label install` the explicit `menu default` **inside** the `label install` block (appending at file end would attach it to the `label menu` re-entry and make the BIOS menu re-display forever) |
| n/a | the BIOS boot menu uses d-i's stock `splash.png` background | `SPLASHPNG` makes boot-x86 install the theme splash; the hook enforces it — the GRUB theme's `desktop-image` points at `/isolinux/splash.png`, so one file brands both menus |
| n/a | the original `set theme=` line deep in `grub.cfg` overrides any earlier theme assignment | hook keeps the parse_isolinux-generated theme files (whose title-text is rebranded incl. the Secure Boot note) and gates on the result |
| n/a | boot menu titles and F1–F10 help screens say "Debian GNU/Linux" | titles + help screens rebranded to SnowFoxOS (gated: no `Debian` string left in the BIOS menu or grub.cfg); F1/F3/F10 carry the Secure Boot note |
| n/a | nothing checks the boot configuration until the (slow) boot test runs | verify extracts `isolinux/*` + `boot/grub/*` and gates on serial console, non-zero auto-boot TIMEOUT, no Graphical install, kernel params, branding and boot structure before any emulator starts |

## Pool completeness (release blocker)

Any package missing from the no-recommends closure breaks the offline
install. `30-verify-iso.sh` spot-checks every package from both lists
against the ISO pool, and the optional `install_test=offline` workflow
run does a full offline install in QEMU. WLAN firmware must be in the
pool or the installer cannot see Wi-Fi cards.

## Secure Boot

XanMod and NVIDIA DKMS modules are unsigned. `late.sh` reads the
SecureBoot efivar and prints a loud warning when it is enabled.
"Disable Secure Boot" is documented in both boot menus, the README
"ISO install" section and the release notes. Keep Secure Boot off for
the full GPU experience.

## Package list rules

`config/packages.base.list` is **generated**
(`scripts/gen-package-list.sh`) from the `lib/` package arrays and
`apt-get install` calls of the ISO-path modules; it is installed into
`/target`. The generator also writes the `POOL_ONLY` supplements to
`config/packages.pool.list` (UEFI bootloader packages that must be in
the pool for d-i's grub-installer but must not be installed into
`/target`: `efibootmgr`, `grub-efi-amd64-signed`, `shim-signed` — see
the generator header). `20-build-iso.sh` stages that list as
`profiles/snowfox.downloads` so simple-cdd downloads the packages into
the ISO pool without `simple-cdd-profiles` installing them into
`/target` (which broke BIOS installs: `grub-installer` failed purging
`grub-efi-amd64-bin` while `shim-signed` depended on it). Exclusions are
documented in the generator and in `docs/PACKAGES.md`:

- XanMod kernel (external repo; offline ISO boots the stock Debian kernel)
- `clang`, `lld`, `llvm` (+ `clang-19`/`lld-19`): kernel/DKMS build
  toolchain — no kernel is compiled during the offline install
  (~500 MB saved; decisive for the 1.3 GB budget)
- NVIDIA CUDA-repo packages (network-only path)
- `vlc`, `gimp`, `codium`, `onlyoffice-desktopeditors`, `yt-dlp`, `nodejs`,
  `gum` (interactive/full-phase optional; installed later via `snowfox stash`)
- no i386 packages in the pool (multiarch gets enabled in step 1; 32-bit
  libs arrive later via network for Steam)
