

## Real-hardware black screen after GRUB ("Install" selected, then nothing)

Symptom: QEMU boots the dd-written stick fine (SeaBIOS and OVMF), but on
real hardware the display goes black right after selecting "Install".

Cause: the installer kernel starts, then the GPU's KMS driver (nouveau,
amdgpu, i915, ast, ...) takes over the display and hangs or re-programs
the output into a mode the panel never shows. This is the single most
common real-hardware installer failure; it reproduced on the target
board with every d-i-based ISO.

Mitigation (default in v2): every install entry carries `nomodeset`.
The text-mode installer does not need KMS; the framebuffer console
(vesafb on BIOS, efifb on UEFI) is enough. Safe mode additionally
carries the d-i troubleshooting ladder: `noapic nolapic` first, then
`acpi=off` for boards with broken ACPI firmware (last resort — it also
takes down ACPI disk/NIC enumeration on many boards).

If even the safe-mode entry stays black: press TAB in the isolinux menu
(or `e` in GRUB) and add parameters at the `boot:` prompt, e.g.
`vga=normal` or `modprobe.blacklist=<driver>`. The QEMU USB boot tests
in 30-verify-iso.sh (SeaBIOS + OVMF) separate firmware/USB problems from
display problems.
