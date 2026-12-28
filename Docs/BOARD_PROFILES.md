# Board profiles

> **Status (test branch):** this is the first slice of the shared-firmware
> plan. The manifests and runtime query helper are in place and validated
> against the current tree. Package/build integration and boot-time DTB
> selection are still to come; per-board images remain the supported default.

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
    "failover": "fastboot",
    "keep_stock_sbl1_rpm": false
  }
}
```

Fields:

- `alias` — diffconfig name and manifest filename.
- `device` — OpenWrt device profile (`define Device/<device>`).
- `vendor`, `model`, `dts`, `compatibles` — identity; first compatible must
  match the DTS and `SUPPORTED_DEVICES`.
- `cmdline` (optional) — per-board boot command line override (currently only
  `mf601stc-v02`).
- `packages` — the OpenWrt `DEVICE_PACKAGES` list, including any `-pkg`
  removal tokens; this is the input for the future shared rootfs build.
- `features` — runtime capabilities consumed by the profile helper:
  `battery`, `lcd`, `voice`, `qmi_raw`, `qmi_utils`, `qcom_time`,
  `sim_hotplug`, `sim_select`, `modem_autoconnect`,
  `modem_factory_mode_fix`, `modem_keepalive`, `pwrkey_hold_actions`.
- `gpt` — eMMC sector count and whether the 17-partition recovery layout is
  used.
- `boot` — lk2nd boot key/failover and whether stock `sbl1`/`rpm` are kept.

`python3 scripts/board-profiles.py write` regenerates the shell database at
`msm89xx/base-files/usr/share/board-profiles.sh` and the marked device-block
section of `msm89xx/image/msm8916.mk` from the manifests. `check` validates the
manifests against `diffconfigs/`, the DTS patches and the generated files; run
it through `tests/board-profiles/run.sh --self-check`. Edit the manifest and
regenerate rather than editing the marked section by hand.
`packages` prints the normalized package union for all boards (with `-pkg`
removal tokens applied), the input for a future shared rootfs;
`packages --board <alias>` prints one board's raw list. `device-mk` renders
the OpenWrt `Device/...` blocks from the manifests so the build metadata can be
switched over one step at a time. `diffconfig-all` emits a merged multi-device
diffconfig (`TARGET_MULTI_PROFILE`, per-device rootfs disabled) for prototyping
a single-job build with the shared package union. `./build.sh build-all`
implements that prototype end-to-end; it is experimental and still emits
per-board boot images (each with its own DTB) from the shared rootfs.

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

1. Move existing board-name checks and UCI defaults onto `board-profile`.
2. Expand the manifest to generate the OpenWrt device block and boot/GPT
   metadata, then build all boards in one job.
3. Add boot-time multi-DTB selection in lk2nd and move to one shared boot
   payload + rootfs, keeping per-board boot images as the fallback until the
   selector is validated on hardware.
