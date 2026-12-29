# Alpine Linux dual-boot on msm89xx dongles — DESIGN PLAN (PARKED)

Status: **PARKED** — design updated 2026-12-29 for the extlinux boot
partition; implement later. Nothing in this plan blocks or touches the current
OpenWrt images.  The original 2026-10-24 notes are kept below for history.

## Update 2026-12-29 — extlinux dual-boot design (deferred, not implemented yet)

The shared-firmware branch now uses an ext2/extlinux boot partition.  The
dual-boot design is updated accordingly; implementation is deferred until the
single-OS boot path and stock bootloader policy have been tested across the
boards.

### Chosen partition layout (4 GB eMMC classes)

| Partition | Size | Purpose |
| :--- | ---: | :--- |
| `p13` boot | **256 MiB** | shared ext2: kernels, initrds, all DTBs, extlinux fragments/config |
| `p14` rootfs | 128 MiB | OpenWrt squashfs |
| `p15` rootfs_data | **768 MiB** | OpenWrt writable overlay (chosen over 512 MiB to leave room for Domoticz/heavy packages) |
| `p16` misc | 1 MiB | boot-failover cookie + spare one-shot boot-selector block |
| `p17` recovery | 16 MiB | OpenWrt rescue image (unchanged) |
| `p18` linux | remainder (~2.4 GiB on a 7,634,944-sector eMMC; ~2.33 GiB on 7,400,000 sectors) | Alpine or Debian rootfs |

The 256 MiB boot partition leaves room for several kernels and initramfs
images.  The sizes are configurable in the dual-boot GPT generator; the
existing single-OS layout stays unchanged until dual boot is enabled.

### Kernel and boot files

- Use **Alpine Linux's latest kernel package/source** with our board DTS
  patch set ported and applied; do not reuse the OpenWrt kernel binary for the
  distro.
- Build Alpine kernel, modules, initramfs and firmware, then place in `p13`:

  ```text
  /boot/vmlinuz-openwrt
  /boot/vmlinuz-alpine
  /boot/initramfs-alpine
  /dtbs/qcom/...
  /extlinux/board-id
  /extlinux/openwrt.cfg
  /extlinux/alpine.cfg
  /extlinux/extlinux.conf       # regenerated from per-OS fragments
  ```

- lk2nd extlinux label `append` must take precedence over the board node's
  `lk2nd,cmdline` so each OS can specify its own `root=` (fallback to
  `lk2nd,cmdline` when a label has no `append`).
- Default label remains `openwrt`.  Add a one-shot boot selector stored in a
  spare 512-byte block of `p16 misc`: a helper writes the requested label;
  lk2nd reads it, clears it, and boots that label once.  A failed Alpine boot
  therefore falls back to OpenWrt on the next reset.
- Alpine/Debian init must clear the boot-failover cookie in the last 512 bytes
  of `p16 misc` after a healthy boot.

### OpenWrt sysupgrade on a dual-boot layout

Do not write a raw bootfs image over `p13`.  Instead:

- Package only the OpenWrt boot files (kernel, DTBs, `openwrt.cfg` fragment) in
  the sysupgrade payload, not a 256 MiB ext2 image.
- In sysupgrade stage 2, mount `p13` read-write and atomically replace only
  OpenWrt-owned files and its fragment, regenerate `extlinux.conf`, and leave
  Alpine/Debian files, labels and `p18` untouched.
- Mark a dual-boot `p13` (for example `/extlinux/shared-boot`) so the script
  never falls back to raw overwrite.  Keep the existing raw-image path for
  legacy single-boot layouts.
- `p17 recovery` stays the rescue path; `p16 misc` and `p18` are never touched
  by an OpenWrt sysupgrade.

### Alpine-side updates

Alpine's kernel package scripts update only `vmlinuz-alpine`,
`initramfs-alpine`, `alpine.cfg`, and regenerate `extlinux.conf`; OpenWrt files
are preserved.  Build and validate Alpine first, then repeat for Debian.

## Goal

Run Alpine Linux as an alternative OS on the msm8916 dongles (512 MB RAM, 4 GB
eMMC) alongside OpenWrt, selectable per boot, without bootloader risk.

## Why it is realistic

- Alpine already runs on msm8916: postmarketOS is Alpine + mainline kernel on
  this exact SoC. The userland port is proven; only the device glue is ours.
- 512 MB RAM is plenty for Alpine; 4 GB eMMC has room (stock userdata alone is
  2.37 GB; the port re-partitions anyway).
- The bootloader is **lk2nd** (open source, built by this repo with our patches,
  `msm89xx/image/lk2nd-patches/`), NOT the locked vendor aboot. It supports the
  BCB/recovery flow, reboot reasons, fastboot, and a boot-failover counter.
- A second bootable kernel slot already exists and is wired up (see below).

## What the port already ships (verified 2026-10-24, hmuf02v5)

| piece | state |
|---|---|
| `recovery` GPT partition (p17, 16 MiB) + `misc` (p16, 1 MiB) | present on all gated boards |
| `/sbin/reboot-recovery` | works: graceful teardown -> `reboot-mode-raw recovery` -> lk2nd boots the recovery slot once |
| rescue-image builder | `msm89xx/recovery/build-recovery.sh` -> `<board>.img` (kernel + initramfs, USB ACM/NCM console, SSH, web UI, EDL escape) |
| 3-strike failover | lk2nd counts boots that never reach userspace (cookie = last 512 B of misc); after `BOOT_FAILOVER_COUNT` (3) it boots the recovery slot; `S99recovery-bootcount` clears the cookie on every healthy boot |
| EDL recovery path | proven repeatedly; full stock dump retained (`GitIgnore/MelbonWhiteStock_Dump/`) |

Vendor-aboot string check (stock dump, 2026-10-24): `boot-recovery`,
`Recovery command: %d %s`, `error in emmc_recovery_init`, `recoveryfs`,
`bootselect`, `fastboot` — the standard Qualcomm lk misc/recovery flow is
compiled in; lk2nd supersedes it on the running boards anyway.

## Design (when implemented)

- `boot` partition keeps OpenWrt. The `recovery` slot carries the Alpine boot
  image (Alpine initramfs + mainline kernel + USB-gadget console).
- Selection = one-shot: `reboot-recovery` boots Alpine once; Alpine's init MUST
  1. clear the reboot reason / BCB so the NEXT reboot returns to OpenWrt,
  2. clear the misc failover cookie (or a failing Alpine would 3-strike into
     itself),
  3. bring up the USB ACM/NCM gadget console early (headless device).
- Persistent mode (phase 2): repartition ~1 GB for an Alpine rootfs, point the
  Alpine initramfs at it, add a `boot-alpine` / `boot-openwrt` toggle command.
  The misc failover then acts as the safety net (3 failed Alpine boots ->
  OpenWrt automatically) — the wiring already exists.
- Alternative zero-flash test: lk2nd has fastboot — `fastboot boot alpine.img`
  boots once from RAM. Requires reaching fastboot on a headless unit (USB).

## Explicitly rejected

- Modifying lk/aboot itself (brick risk, needs RE of the signed bootloader).
- VM/kexec-first approach (Qualcomm peripheral state across kexec is dicey;
  revisit only as an experiment).
- Interactive boot menus (no keys/screen on the dongles; flags only).

## Alpine-side TODO checklist (for implementation day)

1. Kernel: reuse the patched OpenWrt 6.12 source or the pmOS msm8916 kernel
   config; must include the USB configfs gadget + ncm/acm for the console.
2. Initramfs: Alpine `mkinitfs` profile with USB gadget + SSH (dropbear) and
   the BCB/cookie clearing above.
3. boot.img packing: gzip Image + board DTB + mkbootimg (same as the rescue
   image recipe in `msm89xx/recovery/README.md`).
4. Rootfs layout: Alpine base (~200 MB) + a data partition; decide ext4.
5. Toggle UX: `reboot-alpine` from OpenWrt (reuses reboot-mode infra) and a
   `reboot-openwrt` from Alpine (writes the same flag the way lk2nd expects).
6. Failover interplay test: boot-fail cookie behavior with recovery = Alpine.
7. Documentation: extend `msm89xx/recovery/README.md` + this file.

## Safety envelope

Never write: sbl1, tz, hyp, rpm, aboot (or their .bak twins), modem*, modemst*,
fsg, fsc, sec, persist. Everything else (boot, recovery, misc, rootfs) is
EDL-recoverable with the retained stock dump.

## References

- `msm89xx/recovery/README.md` — recovery image builder + failover details
- `msm89xx/image/lk2nd-patches/` — lk2nd failover patches
- `/sbin/reboot-mode.sh`, `/sbin/reboot-mode-raw`, `/etc/init.d/recovery-bootcount`
  (on-device, hmuf02v5)
- Session 2026-10-24: aboot.bin/GPT string analysis, misc=p16 / recovery=p17
  verification, Android-unit misc dump (empty — no vendor BCB ground truth).
