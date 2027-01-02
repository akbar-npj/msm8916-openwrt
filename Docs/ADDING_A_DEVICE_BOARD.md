# Adding a New Device Board to msm8916-openwrt

**Current workflow: 25.12.7-r2 and later.** Since r2, a board is described by a
JSON manifest in `msm89xx/boards/`, which generates the runtime profile and the
OpenWrt device block. All boards share one kernel and one SquashFS rootfs; board
differences come from DTBs, boot selection and runtime-gated features.

If you are maintaining or backporting to **25.12.7-r1 or earlier**, use the
[legacy r1 workflow](#appendix-a--legacy-workflow-25127-r1-and-earlier) at the
bottom. Do not mix the two: the r1 manual `Device/<profile>` and per-board
rootfs workflow is superseded on `main`.

> Mental model: adding a board means adding **one DTS patch + one manifest +
> one diffconfig**, then regenerating the profile database/device blocks. The
> kernel, rootfs package union, extlinux bootfs and unified lk2nd then pick the
> board up automatically. For the manifest/build internals, see
> [BOARD_PROFILES.md](BOARD_PROFILES.md).

---

## 0. Prerequisites — know your hardware

Collect these facts before writing code:

| What | Why | Where to find it |
|------|-----|------------------|
| SoC is **MSM8916** (Snapdragon 410) | The whole tree targets this SoC | Board label / stock firmware |
| Board uses the **`msm8916-ufi.dtsi`** layout | All current boards share this base | Confirm stock Android/Linux boots with the ufi layout |
| **LED GPIOs** (TLMM pins, active-high/low) | DTS LED/GPIO nodes and LED role scripts | Stock DTS or live `/sys/kernel/debug/gpio` |
| **Reset / power keys** GPIO + polarity + active-low | EDL reset mapping, failsafe and power button | Stock DTS `gpio-keys`, key silkscreen, probe |
| **EDL entry method** (test pads / reset hold / `reboot-edl`) | Required to flash and recover | Board schematic / test pads |
| **eMMC size** in 512-byte sectors | Sets manifest `gpt.sectors` | `cat /sys/block/mmcblk0/size` on stock |
| **Battery / charger** present? | Manifest `battery` feature, `simple-battery`, LBC/BMS nodes | Stock DTS / pack label |
| **LCD / voice / SIM switch hardware** | Manifest `features`, `runtime` and packages | Stock DTS, panel/connector, voice routing |
| **Recovery partition?** | `gpt.recovery` and frozen recovery policy | Partitioning plan / `GPT_RECOVERY` equivalent |

If the board is not a ufi-layout device, the DTS work gets harder (different
base `.dtsi` and possibly different peripherals); the rest of this guide
assumes the common stick/MiFi form factor.

---

## 1. The Device Tree source (a new kernel patch)

Create:

```
msm89xx/patches/8XX-arm64-dts-qcom-add-msm8916-generic-<board>.patch
```

Pick the **next free number in the 8xx range** (check `msm89xx/patches/` and
the `series` file; `801` is the qcom Makefile patch). The patch adds one new
`.dts` under `arch/arm64/boot/dts/qcom/msm8916-generic-<board>.dts`.

Template (condensed from the MF800B/MF800B-LCD style boards):

```dts
// SPDX-License-Identifier: GPL-2.0-only

/dts-v1/;

#include "msm8916-ufi.dtsi"
#include <dt-bindings/gpio/gpio.h>
#include <dt-bindings/input/linux-event-codes.h>
#include <dt-bindings/leds/common.h>

/ {
        model = "<Board> 4G ...";
        compatible = "<board>,generic", "qcom,msm8916";

        battery: battery {
                compatible = "simple-battery";
                device-chemistry = "lithium-ion-polymer";
                voltage-min-design-microvolt = <3350000>;
                voltage-max-design-microvolt = <4350000>;
                charge-full-design-microamp-hours = <2100000>;
                constant-charge-current-max-microamp = <1000000>;
                constant-charge-voltage-max-microvolt = <4350000>;
        };
};

/* Persistent kernel log (ramoops) — use the common reserved-memory region. */
&reserved_memory {
        ramoops@8db00000 {
                compatible = "ramoops";
                reg = <0x0 0x8db00000 0x0 0x00100000>;
                record-size = <0x00040000>;
                console-size = <0x00040000>;
                pmsg-size   = <0x00040000>;
                ecc-size = <16>;
        };
};

/* Delete the generic led-r/g/b nodes and define the real lamps. */
&{/leds} {
        /delete-node/ led-r;
        /delete-node/ led-g;
        /delete-node/ led-b;

        led-wlan-green { function = LED_FUNCTION_WLAN; color = <LED_COLOR_ID_GREEN>; gpios = <&tlmm 73 GPIO_ACTIVE_HIGH>; };
        led-wlan-red   { function = LED_FUNCTION_WLAN; color = <LED_COLOR_ID_RED>;   gpios = <&tlmm 84 GPIO_ACTIVE_HIGH>; };
        led-wwan-green { function = LED_FUNCTION_WAN;  color = <LED_COLOR_ID_GREEN>; gpios = <&tlmm 85 GPIO_ACTIVE_HIGH>; };
        led-wwan-red   { function = LED_FUNCTION_WAN;  color = <LED_COLOR_ID_RED>;   gpios = <&tlmm 72 GPIO_ACTIVE_HIGH>; };
};

&gpio_leds_default {
        pins = "gpio72", "gpio73", "gpio84", "gpio85";
};

/* Reset key: match the board wiring and polarity. */
&button_restart {
        gpios = <&tlmm 102 GPIO_ACTIVE_HIGH>;
};
&button_default {
        pins = "gpio102";
        bias-pull-down;
};

/* Example battery board: disable usbin extcon, enable PM8916 LBC + BMS. */
&pm8916_usbin   { status = "disabled"; };
&pm8916_charger {
        monitored-battery = <&battery>;
        qcom,fast-charge-safe-voltage = <4350000>;
        qcom,fast-charge-safe-current = <1000000>;
        status = "okay";
};
&pm8916_bms {
        monitored-battery = <&battery>;
        power-supplies = <&pm8916_charger>;
        status = "okay";
};

&usb         { dr_mode = "peripheral"; extcon = <&pm8916_charger>; };
&usb_hs_phy  { extcon = <&pm8916_charger>; };

/* Hold the modem A2 rail on every board except the known MF800B exception. */
&bam_dmux {
        qcom,a2-pin;
};
```

Rules:

- Keep the **first compatible** (`"<board>,generic"`) stable; it becomes
  `board_name` and is the board identity used by `board-profile`, sysupgrade
  metadata and lk2nd.
- Keep the common **ramoops** region so panics and pstore survive.
- Do not enable both `pm8916_usbin` and `pm8916_charger` extcon paths on a
  battery board; they share PMIC USB detection resources.
- Add `qcom,a2-pin` on `&bam_dmux` unless the board is a documented exception
  (currently only MF800B).
- If the board has a **SIM hot-swap line**, expose the standard
  `/sim-presence/sim_hotplug` GPIO114 node (see existing board patches 805/853/
  877/882) and add `sim_hotplug` to the manifest features.
- For an LCD board, use the appropriate panel compatible/patch
  (`sitronix,st7735s-128128` / `o32` variants, PM8916 MPP or GPIO backlight)
  and set the manifest `lcd` feature/runtime fields.
- For a voice board, include the voice DTS/audio wiring and add `voice` to the
  manifest features/packages.
- Add `usb_host_fallback` only after USB OTG host role switching is verified
  on the board (currently only UF896 v1.1); the gadget fallback option is
  opt-in and defaults off.
- Do **not** add `ap_ims` just because a board is batteryless: most
  batteryless boards (UF896, UFI001B, UFI003, UF02, UZ801, JZ0145) have a
  modem-native IMS stack. Add `ap_ims` only when hardware is confirmed to
  lack native IMS (currently only `hmuf02v5`); it may then opt into the
  AP-side IMS data service, which defaults off. Never combine `ap_ims` with
  `battery`.

Then register the DTB in the qcom Makefile patch:

`msm89xx/patches/801-arm64-dts-qcom-add-devices-makefile.patch`

```diff
 dtb-$(CONFIG_ARCH_QCOM) += msm8916-samsung-j5.dtb
+dtb-$(CONFIG_ARCH_QCOM) += msm8916-generic-<board>.dtb
```

Add the new patch filename to `msm89xx/patches/series` (the patch guard checks
that every patch is queued). If you add a new patch, update
[`Docs/Patches/README.md`](Patches/README.md) in the same change; CI's
`docs-coverage` check enforces that.

---

## 2. The board manifest — `msm89xx/boards/<alias>.json`

The manifest is the **single source of truth** for board identity, packages,
runtime capabilities, GPT and boot policy. Use an existing board as a template,
or scaffold from a stock DTB:

```sh
scripts/new-board.py --dtb stock.dtb --inspect
scripts/new-board.py --dtb stock.dtb --name <board> --reference uf02
# only after reviewing every TODO:
scripts/new-board.py --dtb stock.dtb --name <board> --reference uf02 --write
```

A manifest must contain:

```json
{
  "schema": 1,
  "alias": "<board>",
  "device": "generic-<board>",
  "vendor": "Generic",
  "model": "<Board model>",
  "dts": "msm8916-generic-<board>",
  "compatibles": ["<board>,generic"],
  "packages": [
    "msm89xx-scripts", "wpad-basic-wolfssl", "rmtfs",
    "uci-usb-gadget", "block-mount", "f2fs-tools", "tar",
    "msm-firmware-dumper", "reboot-edl", "qcom-carrier-autocfg",
    "464xlat", "kmod-nat46", "diag-efs", "diag-logtool",
    "msm89xx-firmware-upgrade", "luci-app-update-notify"
  ],
  "features": [
    "battery", "lcd", "voice", "sim_hotplug", "qmi_raw",
    "modem_autoconnect", "pwrkey_hold_actions"
  ],
  "gpt": {
    "sectors": 7634944,
    "recovery": true
  },
  "boot": {
    "key_kind": "edl",
    "key_gpio": 102,
    "key_active_low": true,
    "failover": "recovery",
    "keep_stock_sbl1_rpm": true
  }
}
```

Key fields (full schema in [BOARD_PROFILES.md](BOARD_PROFILES.md)):

- `alias` — manifest filename and diffconfig name.
- `device` — OpenWrt device profile (`Device/generic-<board>`), emitted into
  `msm8916.mk`.
- `compatibles` — first entry must match the DTS and `SUPPORTED_DEVICES`.
- `packages` — per-board package list, matching the former `DEVICE_PACKAGES`.
  The shared r2 rootfs builds the **union** of all manifests' packages.
- `features` — runtime capability flags consumed by `board-profile`:
  `battery`, `lcd`, `voice`, `ap_ims`, `qmi_raw`, `qmi_utils`, `qcom_time`,
  `sim_hotplug`, `sim_select`, `modem_autoconnect`, `modem_factory_mode_fix`,
  `modem_keepalive`, `pwrkey_hold_actions`, `usb_host_fallback`. `ap_ims`
  is an explicit exception for boards without a native IMS stack (currently
  only `hmuf02v5`) and is mutually exclusive with `battery`; batteryless
  boards normally use their modem's native IMS stack too.
- `gpt.sectors` — eMMC size in 512-byte sectors; `gpt.recovery: true` adds
  `misc` + `recovery` (17-partition layout).
- `boot` — lk2nd/unified boot selection: `key_kind` (`edl`, `recovery`,
  `none`), `key_gpio`, `key_active_low`, `failover` (`recovery` when
  `gpt.recovery` is `true`, otherwise `fastboot`), and
  `keep_stock_sbl1_rpm: true` (all boards; `flash.sh` preserves the unit's
  own stock `sbl1`/`rpm`).
- Optional: `cmdline` (override; no current board uses one),
  `runtime` (`lcd_colour_order`, `lcd_icon_set`, `lcd_timeout`, `lcd_level`,
  `lcd_layout`, tiles), `autodetect` (`cmdline`/`bootloader`/`device` match
  patterns for lk2nd fallback), `notes`.

Regenerate the derived files after every manifest change:

```sh
python3 scripts/board-profiles.py check
python3 scripts/board-profiles.py write
```

This updates:

- `msm89xx/base-files/usr/share/board-profiles.sh` — runtime profile database
  used by `board-profile`
- the marked `# BEGIN generated device blocks` section of
  `msm89xx/image/msm8916.mk` — generated `Device/generic-<board>` blocks and
  `STICK_BOOT_DTS`/`STICK_SUPPORTED_DEVICES`

**Never hand-edit those generated files** — edit the manifest and regenerate.

---

## 3. The board diffconfig — `diffconfigs/<board>`

The manifest lists packages; the diffconfig still exists because the build and
CI enumerate boards from `diffconfigs/` and each board has its own OpenWrt
config symbols:

```sh
cp diffconfigs/uf02 diffconfigs/<board>
```

Edit:

- the device selection:
  ```sh
  CONFIG_TARGET_msm89xx=y
  CONFIG_TARGET_msm89xx_msm8916=y
  CONFIG_TARGET_msm89xx_msm8916_DEVICE_generic-<board>=y
  ```
- Keep the failsafe block (`CONFIG_IMAGEOPT`, `CONFIG_PREINITOPT`,
  `CONFIG_TARGET_PREINIT_*`) and the shared `=m` optional kmod feed block.
- Do not duplicate `DEFAULT_PACKAGES` or board packages here; board package
  selection belongs to the manifest (`packages`), and the shared r2 build uses
  the package union. `./build.sh guard` checks that the `=m` block matches
  every other board and does not re-select a `DEFAULT_PACKAGES` entry.
- Add the new board to `.github/workflows/build.yml` choice list (CI checks it
  against `diffconfigs/`).

The OpenWrt device block itself is generated from the manifest; there is no
manual `DEVICE_PACKAGES` edit in `msm8916.mk`.

---

## 4. Runtime features and shared-rootfs gating

Because r2 installs the **package union** on every board, a package present in
the rootfs must not assume it is active on every device. Use the runtime
profile helper from `board-profile` (see
[BOARD_PROFILES.md](BOARD_PROFILES.md)):

```sh
board-profile has lcd || return 0
board-profile has battery || exit 0
board-profile has voice || return 0
board-profile has ap_ims || return 0
[ "$(board-profile get alias)" = "<board>" ] || exit 0
order="$(board-profile get lcd_colour_order 2>/dev/null)"
```

- Add a new capability on the manifest `features` list and gate the shared
  service/config path with `board-profile has <feature>`.
- Do **not** add new board-name `case` lists to shared scripts when a feature
  flag can express it; the runtime profiles are the source of truth.
- If a base-files change truly must be board-specific without a feature flag,
  add a `# BOARDS: <list>` marker in the file header (or a runtime
  `board_name`/`board_match`/`board-profile`/`/proc/device-tree/compatible`
  gate). `tests/board-profile/run.sh` enforces the shared-file gate in CI.
- Packages whose service behaviour is board-specific must remain inert on
  boards without the feature; add a new `features` flag rather than gating by
  package absence (the union installs packages everywhere).

For package-specific work, follow
[`Docs/Custom Packages/README.md`](Custom%20Packages/README.md) (§ Adding a
package) and update that catalogue plus `Kernel-Modules.md` if you add a kmod.

---

## 5. Recovery, bootloader and flash policy

- **Stock `sbl1`/`rpm` are preserved on every board.** Keep
  `"keep_stock_sbl1_rpm": true` in the manifest. `flash.sh --mode migrate`
  backs up/writes back the unit's own stock copies; `firmware.zip` contains
  only `aboot`, `hyp` and `tz`.
- **Unified lk2nd + extlinux bootfs:** `generate_bootfs.sh` creates each
  board's 16 MiB ext2 bootfs with the shared gzip kernel, all board DTBs,
  `/extlinux/extlinux.conf` and `/extlinux/board-id`; unified lk2nd selects the
  DTB/cmdline/recovery/EDL/failover data from the manifest-generated control
  DTB. No manual boot.img or per-board kernel is needed.
- **Recovery partition:** set `gpt.recovery` and `boot.key_kind` correctly,
  and set `boot.failover` to `recovery` when `gpt.recovery` is true or
  `fastboot` when the board has no recovery partition. A
  frozen `recovery-<board>.img` is required for stock migration/repartition;
  add its size/sha256/verification to
  [`msm89xx/recovery/README.md`](../msm89xx/recovery/README.md) and the source
  release if hardware-verified. **Never substitute another board's recovery
  image.** Until a verified image exists, migration can be tested with the
  explicit `flash.sh --allow-missing-recovery` option (leaves the recovery
  partition empty) and the real image installed later with
  `flash.sh --mode bootloader`.
- Reset-to-EDL mapping comes from `boot.key_kind`/GPIO in the manifest; boards
  without a software-visible reset use `key_kind: "none"` (currently JZ02).
- Flashing/update commands and the full recovery layout are in
  [`Docs/MIGRATION_25.12.7-r1_TO_25.12.7-r2.md`](MIGRATION_25.12.7-r1_TO_25.12.7-r2.md)
  and [`Docs/RECOVERY/README.md`](RECOVERY/README.md).

---

## 6. Documentation and board metadata

In the same change:

- Add a row to the **README supported-devices table** and the per-board feature
  matrices (battery, power button, recovery, SIM hot-swap, LCD, voice).
- Add/update a board page under `Docs/Boards/` and link it in
  [`Docs/Boards/README.md`](Boards/README.md).
- Update [`Docs/Patches/README.md`](Patches/README.md) with any new patch(es),
  and [`Docs/Custom Packages/README.md`](Custom%20Packages/README.md) /
  [`Kernel-Modules.md`](Custom%20Packages/Kernel-Modules.md) with new packages.
- If the board needs migration caveats or a new recovery asset, update the
  migration guide, recovery README and release notes.
- Keep the wiki pages in sync (`Adding-A-Device-Board`, `Home`,
  `The-Patches-Explained`, `Custom-Packages`, `Recovery`, `Modem-Stability`).

---

## 7. Build, flash and verify on hardware

```sh
# static checks and build
python3 scripts/board-profiles.py check
./build.sh guard
./build.sh build-all
bash tests/board-profiles/run.sh --self-check
bash tests/board-profile/run.sh --self-check
bash tests/shared-rootfs/run.sh
bash tests/lk2nd-extlinux/run.sh
bash tests/lk2nd-fastboot-failover/run.sh
bash tests/docs-coverage/run.sh
```

`./build.sh build-all` is the r2 release build: one shared
`*-shared-squashfs-system.img` plus per-board bootfs/sysupgrade/GPT/flash.sh/
firmware.zip artifacts. A quick `./build.sh build <board>` is useful while
iterating, but release validation must use `build-all`.

Flash:

```sh
# from the output directory, with the complete board asset set:
./msm8916-openwrt-msm89xx-msm8916-generic-<board>-flash.sh --mode migrate --yes
# repairs/updates after an install:
./...-flash.sh --mode update --keep-config --yes
./...-flash.sh --mode bootloader --yes        # aboot/hyp/tz/[recovery] only
```

Verify on hardware and paste the evidence into the PR:

```sh
cat /tmp/sysinfo/board_name              # <board>,generic
board-profile show
ls /sys/class/leds/
mmcli -L && mmcli -m any                 # modem registration/data
iw dev                                   # AP (and Station Mode if applicable)
cat /etc/openwrt_release                 # DISTRIB_RELEASE
reboot-edl                               # warm reboot into EDL (if supported)
```

Run `tests/board-profile/signoff.sh <board>` for the expected evidence checklist
and attach boot logs, recovery boot, Wi-Fi AP/client test and sysupgrade test.
Mark the board as hardware-verified only after the signoff is real; keep
unverified features marked as such in the board page.

---

## 8. Common pitfalls

1. **Forgot the DTB registration in patch 801** → DTS exists but the DTB is
   never compiled. The board-profile test fails.
2. **Manifest and generated files drift** → edit JSON, then run
   `python3 scripts/board-profiles.py write`; never hand-edit the generated
   `board-profiles.sh` or `Device/...` blocks.
3. **`SUPPORTED_DEVICES` / first compatible mismatch** → sysupgrade refuses the
   image or lk2nd selects the wrong DTB. Keep the manifest, DTS and generated
   metadata identical.
4. **Shared package not runtime-gated** → a service or LuCI page appears on
   boards without the hardware. Add a manifest `features` flag and check
   `board-profile has <feature>`.
5. **New base-files change without a board gate** → `tests/board-profile`
   fails the shared-file gate. Use `board-profile`/compatible gate or a
   `# BOARDS:` marker.
6. **Wrong GPT sectors or recovery policy** → set `gpt.sectors` from the real
   eMMC and use `gpt.recovery: true` only with the correct boot key/failover;
   never substitute another board's recovery image.
7. **`sbl1`/`rpm` in `firmware.zip`** → forbidden. Keep stock copies on the
   unit; firmware.zip carries only `aboot`/`hyp`/`tz`.
8. **Missing diffconfig or build.yml entry** → build/CI cannot enumerate the
   board. Add both and run the guard/tests.
9. **Docs and wiki not updated** → CI `docs-coverage` checks the patch/package
   catalogues; update the board page, README matrices and wiki in the same
   series.
10. **No hardware signoff** → a build passing is not a supported board. Test
    migration, sysupgrade, LEDs/keys, modem, Wi-Fi, battery/LCD/voice if
    present, and recovery on the actual unit.

---

## 9. Checklist

> `tests/board-profiles/run.sh` validates manifests, generated profile DB and
> generated device blocks. `tests/board-profile/run.sh` validates the
> manifest/diffconfig/DTS/DTB/SUPPORTED_DEVICES/board-page invariants, file
> modes, patch queuing and the shared-file gate. `tests/docs-coverage/run.sh`
> verifies that every queued patch and package/module is documented.

- [ ] **DTS patch** `msm89xx/patches/8XX-...-generic-<board>.patch`
  - [ ] `#include "msm8916-ufi.dtsi"`, stable first compatible, ramoops
  - [ ] LEDs/buttons/key polarity, battery/charger if present, A2 pin policy
  - [ ] LCD/voice/SIM hot-swap wiring if present
- [ ] **DTB registration** in patch 801 and **queued in `series`**
- [ ] **Manifest** `msm89xx/boards/<alias>.json`
  - [ ] identity, packages, features, gpt.sectors/recovery, boot key/failover
        (`recovery` if `gpt.recovery` else `fastboot`)
  - [ ] `keep_stock_sbl1_rpm: true`
  - [ ] `python3 scripts/board-profiles.py write` run; generated files committed
- [ ] **Runtime gates** use `board-profile` for every shared feature; no stale
      board-name-only branches; shared-file gate passes
- [ ] **diffconfig** `diffconfigs/<alias>` (device line, failsafe block, `=m`
      block) and `.github/workflows/build.yml` entry
- [ ] **Docs**: README matrices, `Docs/Boards/` page + index, Patches README,
      Custom Packages/Kernel-Modules if applicable, wiki pages
- [ ] **Recovery**: frozen image hashes/table updated if applicable; no
      cross-board substitution
- [ ] `python3 scripts/board-profiles.py check`, `./build.sh guard`,
      `./build.sh build-all` and all tests above pass
- [ ] Hardware signoff (`tests/board-profile/signoff.sh <board>`) and evidence
      posted in the PR

---

## Appendix A — Legacy workflow (25.12.7-r1 and earlier)

This is the frozen pre-r2 workflow, kept for maintaining/backporting to the
`v25.12.7-r1` tag. **Do not use it for new boards on current `main`.**

In r1 and earlier:

- There was **no `msm89xx/boards/*.json` manifest** and no `board-profile`
  runtime database.
- A board was added by hand-writing a `define Device/generic-<board>` block in
  `msm89xx/image/msm8916.mk` with explicit `DEVICE_DTS`, `SUPPORTED_DEVICES`,
  `DEVICE_PACKAGES`, `GPT_TOT_SECTORS` and `DEVICE_VARS`.
- Every board had its **own SquashFS rootfs** (`*-squashfs-system.img`) and
  built with `./build.sh build <board>`; there was no shared rootfs union.
- Booting used the old per-board `ANDROID!` `boot.img` and per-board lk2nd,
  not the 16 MiB extlinux bootfs or unified lk2nd.
- `flash.sh` migration used the old bootloader bundle rules; `--mode
  bootloader`, `--allow-missing-recovery` and stock `sbl1`/`rpm` preservation
  on every board were not yet present (r1 preserved stock bootloader only on
  MF601STC_V02).
- Board changes were edited in the shared `base-files` files directly, with
  board-name checks; there was no runtime `features` manifest.

For the exact old procedure, check out the `v25.12.7-r1` tag and read
`Docs/ADDING_A_DEVICE_BOARD.md` at that tag. New work must use the current
manifest workflow above.
