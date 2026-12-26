# mf601stc-v02 — silent reboot diagnosis via ramoops (2026-12-22)

Status: **no action needed** — both observed reboots were traced to
non-crash causes (power/flash state, then a deliberate EDL recovery).
This document records how to read the evidence and what each signature
means on this board, so future "why did it reboot?" questions can be
answered in minutes.

Related: `MF601STC_V02_SYSUPGRADE_N_INCIDENT.md` (the 2026-12-21 dark-boot
incident — same "silent cut" signature, different cause).

## TL;DR

| Signature in ramoops/dmesg | Meaning on this board |
|---|---|
| Log ends abruptly, **no** panic/oops/`reboot:`/shutdown, ECC clean | Hardware-level cut: power loss / brown-out / battery pull / flash-in-progress boot. **Never** a kernel crash. |
| `Kernel panic` / `Oops` / call trace present | Real kernel crash — investigate the trace. |
| `reboot: Restarting system` at the end | Clean software reboot (sysupgrade / `reboot` command). |
| `remoteproc*: Direct firmware load for *.mbn/*.mdt failed with error -2` | Firmware file missing from the running rootfs → the boot ran against an **incompletely written rootfs** (flashed mid-write, or stale partition). Modem/WiFi stay down; boot stalls and the unit drops. |

## Observed incident 1 — reboot at ~4.5 h uptime (old build 25.12.6-r10)

- `console-ramoops-0` (806 lines): log ends abruptly at t=16128 s with only
  repeating harmless noise (`bam-dmux: RX watchdog: quiesced ...`,
  `wcn36xx: WARNING BSS or STA ... not found`). No panic, no shutdown trace,
  ECC: no errors.
- Conclusion: hardware cut (power loss / brown-out / power key). The
  `wcn36xx` warnings are cosmetic driver noise, unrelated.

## Observed incident 2 — reboot ~31 s into boot (CI image flash window)

- Previous boot's ramoops (300 lines): starts at t=0, ends abruptly at
  t=31.36 s. Hard failures in the last seconds:
  - `remoteproc1: Direct firmware load for wcnss.mdt failed with error -2`
  - `remoteproc0: Direct firmware load for mba.mbn failed with error -2` → `Boot failed: -2`
- Next boot (after EDL rootfs_data wipe): same files load fine —
  `wcnss.mdt` boots, WiFi `phy0-ap0` up, modem `bam-dmux` up, `usb0` gadget up.
- Conclusion: the failing boot ran while the rootfs was still being
  written (or off a half-erased partition); `-2` = file-not-found on
  read-only squashfs proves the rootfs was incomplete, not that firmware
  packages are missing from the build.

## Benign markers seen on every boot (do not chase)

- `psci: [Firmware Bug]: failed to set PC mode: -3` — known harmless.
- `thermal thermal_zone0: Temperature check failed (-61)` — TSENS not
  calibrated on this board; cosmetic.
- `ramoops: uncorrectable error in header` ×4 — older records in the
  ramoops buffer are corrupt; the current record is still valid.
- `bam-dmux: RX watchdog: quiesced ...` every 60 s — informational idle
  spam, not an error.

## How to check (runbook)

```sh
ssh root@192.168.8.1 '
  ls -la /sys/fs/pstore/                     # console-ramoops-0 = previous boot
  F=/sys/fs/pstore/console-ramoops-0
  grep -inE "panic|oops|call trace|reboot|shutdown|restart" $F
  tail -30 $F                                 # last messages before the cut
  wc -l $F; head -2 $F | tail -1              # boot range
  dmesg | grep -iE "fail|error|panic|lockup"  # current boot health
'
```

Interpretation order: (1) any panic/oops → kernel bug; (2) clean
`reboot:` line → software reboot; (3) abrupt cut with firmware `-2`
errors → incomplete-rootfs boot; (4) abrupt cut otherwise → power/hardware.

## EDL recovery: wiping rootfs_data (factory clean)

The firehose loader on this device (`fhprg_peek.bin`) does **not** implement
the erase op — `edl e` / `edl ep` reply "No storage drive number", write
nothing, yet still print "Erased ..." and exit 0. Use the raw zero-write
instead (same trick as `msm89xx/image/flash.sh` `wipe_rootfs_data()`):

```sh
edl printgpt                      # find rootfs_data Offset (e.g. 0x12a04400)
START=$(( 0x12a04400 / 512 ))     # -> start sector
dd if=/dev/zero of=zeros bs=512 count=4096    # 2 MiB window
edl ws "$START" zeros             # zero-write the primary superblock
# verify: ext4 magic (53 ef at byte 56) must be gone from sector START+2
edl rs $((START + 2)) 1 sb.bin && od -An -tx1 -j 56 -N 2 sb.bin
```

On next boot `lib/preinit/79-check-rootfs-data` finds no primary
superblock and reformats with `mkfs.ext4 -q -F -L rootfs_data` — a true
factory-clean overlay. (Executed successfully 2026-12-22: superblock
`53 ef` → `00 00`, fresh firstboot followed; repeated 2026-12-26 T33.)

**Do not use `edl reset` to leave EDL after software EDL entry.** After
`/sbin/reboot-edl -f` the EDL boot cookie survives a firehose `reset`, so
the unit immediately re-enumerates as `05c6:9006` (QHSUSB/SBL1 DLOAD) and
never runs the new p13 image (observed T32/T33, 2026-12-26). Clear the
cookie with a physical power-cycle (battery + USB disconnected ~5 s) or use
the PR #247 hardware EDL testpoint (`FORCE_USB_BOOT` pad bridged to `FB`
via 1–4.7 kΩ while plugging USB). Likewise, lk2nd's 3-strike failover can
leave the unit in fastboot (`18d1:d00d`); a physical power-button reset
cleared it in T33.