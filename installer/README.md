# `installer/` — ISO runtime payload

This folder contains everything the ISO install needs *at runtime*:

- `preseed/snowfox.preseed` — d-i preseed. Localization
  (language/country/keyboard), hostname (`snowfox`), and all passwords
  stay interactive where required; partitioning, network interface and
  boot-device selection are deliberately NOT preseeded (preseeding
  `grub-installer/bootdev=default` would write GRUB to the USB install
  stick instead of the target disk).
  The `late_command` extracts the overlay tarball from
  `/cdrom/simple-cdd/` into `/target/snowfox-install` and runs
  `in-target bash /snowfox-install/late.sh`.
- `preseed/default.preseed` — overrides simple-cdd's stock default
  profile preseed (which preseeded interface auto-selection and guided
  partitioning). It keeps only the early hook that loads the profile
  preseed (`anna-install simple-cdd-profiles`).
- `overlay/` — the scripts the `late_command` runs inside the
  target chroot:
  - `late.sh` — orchestrator (user detect, SecureBoot warning,
    build-stamp → `/etc/snowfox-build`, steps 10→40)
  - `10-apt-policy.sh` — APT policy + components + `apt-get update`
    (offline tolerated via `/var/lib/snowfox/net-offline`)
  - `20-base.sh` — repo snapshot → `/opt/snowfox-src`,
    `install.sh --phase iso-base --defaults`
  - `30-gpu.sh` — `install.sh --phase iso-gpu --defaults`
    (exit 75 = no network → `firstboot-pending` marker)
  - `40-firstboot.sh` — installs the firstboot payload + unit
  - `firstboot/` — the retry unit + script (also installs the
    browser chosen by `FIRSTBOOT_INSTALL_BROWSER`, default none)
- `phases.md` — what each phase does, and how `late.sh` maps to it.
- `apt/99-snowfox` — the APT policy file installed on both paths.

## Building the ISO

The simple-cdd build harness lives in [`iso-builder/`](../iso-builder/)
and consumes this folder as its single source of truth — nothing here
is duplicated there. Build with:

```bash
./iso-builder/build.sh
```

## Layout mapping

The v3 Work Order called the runtime folder
`iso-builder/overlay/snowfox/`. In v4 the runtime payload is
flattened to `installer/overlay/`; `iso-builder/scripts/10-prepare-overlay.sh`
re-assembles it at build time (together with `build-stamp` and the
`git archive HEAD` repo snapshot) into the tarball that simple-cdd
ships via `profiles/snowfox.extra` to `/cdrom/simple-cdd/`.
