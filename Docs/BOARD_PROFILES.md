# Board profiles and shared rootfs

> **Status (r2):** implemented for the 25.12.7-r2 release. Board manifests
> drive runtime profiles, OpenWrt device blocks, the lk2nd control DTB, the
> ext2/extlinux boot partition and the single shared rootfs build. Boot path
> validated on spare units (2026-12-29):
>
> - **MF601STC_V02**: Android-to-OpenWrt migration, extlinux DTB selection via
>   `/extlinux/board-id`, shared default cmdline, reset-to-EDL GPIO34, recovery
>   partition boot, clean reboot and sysupgrade.
> - **HM-MIFIB-V12 (`mifib-v12`)**: migration to unified lk2nd/extlinux,
>   runtime reset-to-EDL GPIO102 verified on hardware, and stock `sbl1`/`rpm`
>   preserved/verified after restoring the other stock partitions and the
>   saved configuration.
>
> Other boards still need hardware validation before relying on board-specific
> runtime paths.

## Why

Today board knowledge is repeated across `diffconfigs/`, device profiles in
`msm89xx/image/msm8916.mk`, DTS patches, base-files scripts and the lk2nd
firmware generator. Per-board firmware also means a new board adds another
build and release path.

The target is one shared rootfs and one release bundle, with the bootloader
selecting the right DTB and userspace applying the board-specific runtime
configuration. This directory of manifests is the single source of truth for
that work.

## Manifest

One JSON file per supported board lives in `msm89xx/boards/<alias>.json`:

```json
{
  "schema": 1,
  "alias": "mf800b-lcd",
  "device": "generic-mf800b-lcd",
  "vendor": "Generic",
  "model": "MF800B-LCD 4G MiFi",
  "dts": "msm8916-generic-mf800b-lcd",
  "compatibles": ["mf800b-lcd,generic"],
  "packages": ["msm89xx-scripts", "..."],
  "features": ["battery", "lcd"],
  "gpt": {"sectors": 7634944, "recovery": true},
  "boot": {
    "key_kind": "recovery",
    "key_gpio": 23,
    "key_active_low": true,
    "failover": "recovery",
    "keep_stock_sbl1_rpm": true
  }
}
```

Fields:

- `alias` — diffconfig name and manifest filename.
- `device` — OpenWrt device profile (`define Device/<device>`).
- `vendor`, `model`, `dts`, `compatibles` — identity; first compatible must
  match the DTS and `SUPPORTED_DEVICES`.
- `cmdline` (optional) — per-board boot command line override. No board
  currently overrides the shared default (`earlycon console=tty0
  console=ttyMSM0,115200 root=/dev/mmcblk0p14 rootfstype=squashfs rootwait`).
- `packages` — the OpenWrt `DEVICE_PACKAGES` list, including any `-pkg`
  removal tokens; this is the input for the shared rootfs build.
- `features` — runtime capabilities consumed by the profile helper:
  `battery`, `lcd`, `voice`, `ap_ims`, `qmi_raw`, `qmi_utils`, `qcom_time`,
  `sim_hotplug`, `sim_select`, `modem_autoconnect`,
  `modem_factory_mode_fix`, `modem_keepalive`, `pwrkey_hold_actions`,
  `ufi_lcd`. `ufi_lcd` marks a board whose LCD is driven by `ufi-lcd`
  instead of `lcd-dashboard` (currently only `mifid`); such a board has no
  `lcd` feature, so the stock dashboard stays inert there.
  `ap_ims` is an explicit exception for boards whose modem has no native IMS
  stack and may use the AP-side IMS data service (currently only `hmuf02v5`).
  Do not infer it from `battery`: most batteryless boards (UF896, UFI001B,
  UFI003, UF02, UZ801, JZ0145) have native IMS too. It must not be combined
  with `battery`.
- `gpt` — eMMC sector count and whether the 17-partition recovery layout is
  used.
- `boot` — lk2nd boot key/failover. `failover` is `"recovery"` when
  `gpt.recovery` is `true`, and `"fastboot"` when the board has no recovery
  partition (validated against `gpt.recovery`; the lk2nd control DTB carries
  the matching `lk2nd,failover` property). `keep_stock_sbl1_rpm` is `true` on
  every board: `flash.sh` saves this unit's stock `sbl1`/`rpm` and writes them
  back after rewriting the GPT; firmware bundles contain only `aboot`, `hyp`
  and `tz` overrides. Every board with a software-visible reset button uses
  `key_kind = "edl"` so holding reset at power-on enters EDL; `jz02` has no
  software-visible reset button (`key_kind = "none"`).

`python3 scripts/board-profiles.py write` regenerates the shell database at
`msm89xx/base-files/usr/share/board-profiles.sh` and the marked device-block
section of `msm89xx/image/msm8916.mk` from the manifests. `check` validates the
manifests against `diffconfigs/`, the DTS patches and the generated files; run
it through `tests/board-profiles/run.sh --self-check`. Edit the manifest and
regenerate rather than editing the marked section by hand.
`packages` prints the normalized package union for all boards (with `-pkg`
removal tokens applied), the input for the shared rootfs;
`packages --board <alias>` prints one board's raw list. `device-mk` renders
the OpenWrt `Device/...` blocks from the manifests so the build metadata stays
in sync with them. `diffconfig-all` emits the merged multi-device diffconfig
(`TARGET_MULTI_PROFILE`, per-device rootfs disabled) with the shared package
union. `lk2nd-dts` renders the lk2nd control device tree (board identity,
per-board boot GPIO/failover, kernel cmdline and optional autodetect match)
from the manifests.

## Shared-rootfs build

`./build.sh build-all` is the r2 release build. One OpenWrt invocation builds
all devices selected in `TARGET_MULTI_PROFILE` with
`TARGET_PER_DEVICE_ROOTFS` disabled:

- the package union is resolved once and built into one squashfs;
- the image Makefile emits one
  `msm8916-openwrt-msm89xx-msm8916-shared-squashfs-system.img` (metadata
  `supported_devices` lists every board compatible) instead of a per-board
  `*-squashfs-system.img` copy;
- per-board `*-squashfs-boot.img`, `*-squashfs-sysupgrade.bin`, GPT,
  `flash.sh` and `firmware.zip` artifacts are still emitted because bootfs
  carries the board-id/cmdline selection and the firmware bundle is per-board
  metadata.

The release workflow runs `./build.sh build-all` in one build job and uploads
that single shared rootfs. `flash.sh` prefers the shared rootfs image and keeps
the per-board filename as a compatibility fallback for older local builds.
`sysupgrade` remains a per-board archive whose `root` member is the same shared
squashfs.

Because the shared rootfs installs the package union on every board, packages
whose service/config behaviour is board-specific must gate at runtime through
`board-profile` (not by being absent from the image):

- LCD packages (`lcd-dashboard`, `luci-app-lcd-dashboard` services, boot logo
  and defaults) check `board-profile has lcd`.
- Battery services and the LuCI page check `board-profile has battery`.
- The AP-side IMS data service (`imsdcm`, `ims-profile-watch` and
  `volte-setup apply`) checks `board-profile has ap_ims` and
  `ufivoice.main.volte=1` (seeded default `0` on `ap_ims` boards, `1`
  elsewhere). Native-IMS boards (battery or batteryless) never run the AP
  data service, even if an old config still has `volte=1`.
- Early `ims` WDS profile creation (`ims-profile-setup`, the `ims-profile`
  init and the `20-ims-profile` hotplug) is needed by the modem's own IMS
  stack on every native-IMS board (the carrier MCFG declares that PDN
  `Override_Type:API`), so it is enabled on every non-`ap_ims` board and on
  `ap_ims` boards only when `ufivoice.main.volte=1`.
- Call-audio services (`ufi-voiced`, `hfp-ag`, Asterisk) check
  `board-profile has voice`.

Wi-Fi uses the shared patch-464 default `ra_start_rate=135` on every board.
The r1 MF601-only `wcn36xx-mf601` package (`ra_start_rate=-1`) was removed for
r2 after the MF601 WCN3620 (CRM `00110`) accepted `135` on hardware cold boot
and with Wi-Fi traffic.

`qcom-time-daemon` keeps its existing board-name init gate; CLI-only packages
such as `qmi-raw`, `qmi-utils` and `alsa-utils` are inert without their
hardware/helpers. Board-dependent base-files scripts already use
`board-profile` / profile features.

## Boot partition (extlinux)

Each board's `boot.img` is now a 16 MiB ext2 filesystem instead of an Android
`ANDROID!` image:

- `/boot/vmlinuz` — gzip kernel (the same kernel for every board)
- `/dtbs/qcom/<dts>.dtb` — all board DTBs
- `/extlinux/extlinux.conf` — `fdtdir /dtbs` selection and board cmdline
- `/extlinux/board-id` — this board's first compatible string

For migration via sysupgrade from the previous per-board lk2nd, the per-board
bootfs also carries the board's own DTB under the old hardcoded
`msm8916-yiming-uz801v3.dtb` name and puts the board cmdline in
`extlinux.conf`; the old lk2nd can therefore still boot after a sysupgrade.
New lk2nd ignores that alias and selects the DTB from `board-id` and
`lk2nd,cmdline`.

The unified lk2nd/lk1st reads `/extlinux/board-id` before matching its control
DTB, then gets the board's kernel cmdline, recovery/EDL key GPIO and failover
target from that node. If the board-id file is missing or invalid, lk2nd falls
back to automatic matching (`lk2nd,match-cmdline` etc.); installs made through
`flash.sh` or sysupgrade always carry the correct board-id. Recovery images
are still packed as `ANDROID!` images with the board DTB appended, so existing
recovery/failover paths are unchanged.

The free-form `autodetect` manifest object may carry `cmdline`, `bootloader`
or `device` match patterns for boards that can be identified from the previous
bootloader. Boards sharing a stock cmdline rely on the persistent board-id.

## Runtime query

`/usr/bin/board-profile` reads the profile by `board_name` (or
`/proc/device-tree/compatible` during early boot):

```sh
board-profile get alias
board-profile get hostname
board-profile get device
board-profile has battery && echo "battery board"
board-profile features
board-profile show
```

Scripts should use this helper instead of repeating board-name lists. Unknown
boards fail closed with a non-zero exit status.

## Next stages

1. MF601STC_V02 (GPIO34) and HM-MIFIB-V12 (GPIO102) validated. Validate on
   one more recovery-key board (for example mf800b-lcd, GPIO23) and one
   batteryless stick to cover the other boot-key paths; boards without a
   recovery partition exercise the fastboot failover path.
2. Add hardware probes to lk2nd for boards that share the same stock cmdline
   so the automatic fallback can identify them without a board-id file.
3. Consider a single universal bootfs artifact in a future release, keeping
   the per-board bootfs/board-id as the migration fallback. The shared rootfs
   and package union are already shipped in r2.
