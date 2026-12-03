# SnowFoxOS ISO — Boot Reliability (iso-builder v2)

Why the v1 ISO passed CI but failed to boot from USB sticks on real
hardware, and how v2 proves every boot path in CI.

## TL;DR

- v1 **re-mastered the finished ISO** with xorriso (`scripts/branding.sh`).
  A xorriso modify run does not re-patch the isolinux boot-info-table, and
  any deviation in the isohybrid MBR / GPT / El Torito rewrite can produce
  an image that a CD drive or a permissive CI `-cdrom` boot still accepts
  but a firmware booting a dd-written USB stick rejects.
- v2 **never touches the finished ISO**. All branding and boot-menu surgery
  happens on the image *tree* via the debian-cd `DISC_END_HOOK`, before
  xorriso assembles the image. The ISO is mastered exactly once.
- v2 CI **boots the USB path**: the ISO is `dd`-written onto a raw disk
  image which is attached to QEMU as a *disk* (never `-cdrom`) and must
  reach the installer under SeaBIOS **and** OVMF. A CD (El Torito) boot
  test alone is not accepted as evidence.

## Boot paths

| Path | Firmware | What it reads | v2 structure |
|---|---|---|---|
| BIOS USB | SeaBIOS / legacy board firmware | MBR boot code (isohdpfx) → isolinux | isohybrid MBR with 0x55AA, boot-info-table patched by `-boot-info-table`, partition entry for the ISO area + one of type 0xEF |
| UEFI USB | OVMF / board UEFI | GPT → ESP (type 0xEF) → embedded `boot/grub/efi.img` (FAT) → GRUB | `-isohybrid-gpt-basdat` (GPT header at LBA 1), El Torito EFI entry `-e boot/grub/efi.img -no-emul-boot`, efi.img carries `EFI/boot/bootx64.efi`/`grubx64.efi` |
| CD / DVD | any optical firmware | El Torito catalog | BIOS entry `-b isolinux/isolinux.bin -no-emul-boot`, EFI entry as above |

debian-cd's `boot-x86` composes all of this with a single xorriso call
(`-isohybrid-mbr`, `-boot-info-table`, `-eltorito-alt-boot -e
boot/grub/efi.img -no-emul-boot -isohybrid-gpt-basdat
-isohybrid-apm-hfsplus`). v2 keeps that call untouched and adds nothing
after it.

## Why v1 broke on USB

`scripts/branding.sh` (v1) extracted the ISO tree, changed menu files and
re-mastered with xorriso in modify mode. Known failure modes of that
approach:

1. xorriso modify mode (`-boot_image any keep`) does **not** re-patch the
   isolinux boot-info-table → `Image checksum error, sorry...` on BIOS
   USB boot.
2. The re-master has to replay the original mkisofs/xorriso arguments
   exactly; any drift (missing `-isohybrid-mbr`, wrong `-partition_offset`,
   reordered El Torito flags) silently drops or corrupts a boot structure.
   CD boot via El Torito can keep working while the USB paths are broken.
3. The v1 CI test booted with `-cdrom`, which exercises only the El Torito
   path — none of the USB structures. That is why CI was green while real
   sticks failed.

## How v2 brands the image safely

Everything happens inside `scripts/disc-end-hook.sh`, registered as
debian-cd's `DISC_END_HOOK` (run by `make_disc_trees.pl` after the disc
tree is complete and **before** `make_image` runs xorriso; a non-zero exit
fails the build):

- text-mode-only menus, `menu default` inside `label install`, safe-mode
  entries (`noapic nolapic`, then `acpi=off nomodeset`), snowfox splash
  (which also brands the GRUB theme, since it points at
  `/isolinux/splash.png`), rebranded titles and F1/F3/F10 help with the
  Secure Boot note, kernel-parameter injection (idempotent, full append
  copy for the safe-mode entries), GTK installer binaries dropped,
  `md5sum.txt` refreshed.

## How CI proves each path (30-verify-iso.sh)

1. **Programmatic boot-structure gate** (no emulator, runs every build):
   MBR boot code non-empty, 0x55AA signature, ≥2 partition entries with
   the ESP type 0xEF present, GPT header (`EFI PART`) at LBA 1, El Torito
   catalog with BIOS (`-b isolinux/isolinux.bin`) **and** EFI
   (`-e boot/grub/efi.img -no-emul-boot`) entries, boot-info-table
   consistency (PVD LBA 16 + self LBA in range), and `efi.img` actually
   containing the EFI bootloaders. Any loss fails the build.
2. **USB boot tests, SeaBIOS and OVMF:** a raw disk file is truncated
   larger than the ISO, the ISO is `dd`-written onto it (exactly what a
   user does with `dd if=snowfoxos.iso of=/dev/sdX`), and the image is
   attached to QEMU with `-drive file=...,format=raw,media=disk -boot c`
   — never `-cdrom`. Each firmware must reach the d-i installer (bootloader
   banner or installer dialog on the serial console) within
   `ISO_BUILDER_BOOT_TIMEOUT` (default 120 s, CI 180 s). On failure the
   last 80 serial-log lines go to stderr and the log is attached to the
   artifacts.
3. **Content gates** (run before the emulators): auto-boot TIMEOUT in both
   menus, serial console parameters, no Graphical install entry, preseed +
   profile parameters on every boot path, branding and Secure Boot notes.

The full-install QEMU test (offline install → reboot → i3) stays a
separate opt-in job (`tests/qemu-install-test.sh --offline --usb`); the
verify boot tests only prove *reachability* of the installer, which is the
real-hardware failure v2 fixes.

Manual partitioning gets its own fast round-trip probe
(`tests/qemu-install-test.sh --partman-probe`, SeaBIOS + OVMF, nightly
plus opt-in via the workflow's `partman_probe` input): it selects
"Manual" in partman, picks the disk, creates an empty partition table
and asserts the partition overview comes back — the exact interaction
users have reported as a "selection loop". Note that returning to the
same overview after every selection is partman's normal UX; partitions
are only created under "FREE SPACE", and nothing is written until
"Finish partitioning and write changes to disk".

## Secure Boot

The image's kernels/modules (XanMod, NVIDIA DKMS) are **unsigned**. The
installer detects enabled Secure Boot (`late.sh` reads the SecureBoot
efivar) and warns loudly. "Disable Secure Boot" is documented in the GRUB
menu title, the BIOS F1 help screen, the README "ISO install" section and
the release notes.
