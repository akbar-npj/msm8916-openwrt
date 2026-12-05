> 📖 **Full build & flashing guide →** <https://github.com/akbar-npj/msm8916-openwrt/wiki/Build-and-Flashing-Reference>

## v25.12.6-r10 (2026-12-06) — built from `main`

> 🆕 **Rebuilt r10.** This test image rolls up every fix merged since the first r10
> build (2026-11-24): Wi-Fi defaults and stability, the LCD dashboard, VoLTE
> provisioning, flow offload and Tailscale. Devices on r9 are unaffected until it
> is promoted.

- 🆕 **New board: HM-MIFIB-V18** (`mifid`) — a battery MiFi with a 1.8" ST7735R LCD on SPI5,
  a PM8916 MPP backlight and SIM-rail GPIO hogs. It ships a framebuffer status dashboard
  (signal, battery, SIM/SMS/call tiles and popups) with a LuCI editor; the LuCI page is gated
  on the framebuffer, so boards without an LCD do not show it. The VoLTE stack is enabled on
  this image by default, and the modem's A2 power domain is pinned so the quiesce race that
  dropped the bearer on the V12 cannot fire on this board.

- 📶 **Wi-Fi: faster, and it no longer wedges.**
  - **WPA2 by default.** A secured AP now comes up as WPA2 (`psk2`, `ieee80211w=0`). The WCN3620
    firmware refuses AP Action frames to a keyed peer while PMF is on, so ADDBA never completes
    and downlink collapses from ~31.8 to ~6.6 Mbit/s. WPA3 stays opt-in; the LuCI update-notify
    page warns while a WPA3/PMF AP is active and remembers the dismissed config.
  - **20 dBm TX power on every board** (was mac80211 `auto`, which settled at the 25 dBm
    regulatory maximum). An existing override is kept.
  - **RA start rate is MCS 7 (135) on the WCN3620**, so rate adaptation no longer sticks at
    MCS 1 under PMF; an A/B on a WPA2 AP shows no regression.
  - **The A-MPDU start latch is released on a failed BA start**, so a refused aggregation no
    longer disables that TID until the station is re-added.
  - **A stale scan message no longer blocks the whole radio.** A scan in flight when the STA
    interface was recreated left `scan_msg` set forever and every later scan returned `-EBUSY`;
    it is now flushed when the interface is removed.
  - **Station recovery** (from the first r10): a wedged 4-way handshake recovers in ~30 s
    instead of nine minutes, and a default-on probe-TX recovery keeps the WCN3620 TX path alive.

- 📞 **VoLTE works on weak 4G and provisions out of the box.**
  - **Silent calls on a 3G fallback** (first r10): the voice daemon now picks the DSP session
    from the call's actual radio access, not the IMS registration state, so a call that drops
    to 3G no longer routes into an unregistered VoLTE session and goes silent both ways.
  - **IMS-capable carrier profile.** Carrier rows that shipped a data-only MCFG profile never
    published the IMS service, so VoLTE could never register. They now use the IMS-capable
    profile and pin the RAT to 4G. Verified on the MFIB-V12: IMS registers and the bearer comes
    up dual-stack.
  - **Default SIP password `1234567890`** for the built-in `100`/`101` accounts, so phones are
    trivial to provision. An existing password (UCI or `pjsip.conf`) is left alone and can be
    changed per account.
  - **Clean call teardown** (first r10): the DSP's benign STOP status `1` is no longer logged as
    `q6voice ... command 0x11239 failed with error 1`.

- 🔋 **Battery charge-limit logging** (first r10). The monitor logs every state transition
  (waiting / hold / charge / idle / unplugged) instead of only once at startup, and a stop or
  restart while holding restores the real charge current instead of capturing the 90 mA hold
  floor. It is in the shared `luci-app-battery` package, so it applies to **HM-MIFIB-V12** and
  HM-MIFIB-V18 alike.

- 🌐 **Networking.**
  - **Software flow offloading is on by default** — the only offload this SoC can do (no
    forwarding engine, and no driver in the path implements `ndo_setup_tc`). A user who turned
    it off keeps that value.
  - **Tailscale exit nodes work** — `tailscale0` is added to the LAN zone so fw4 forwards peer
    traffic out the uplink instead of dropping it.
  - **IPv4 policy routing is enabled** (`IP_ADVANCED_ROUTER`, `IP_MULTIPLE_TABLES`,
    `IP_MROUTE_MULTIPLE_TABLES`), fixing builds that relied on multiple routing tables (#149).
  - **IPv6-only carriers get native IPv4 via CLAT (464XLAT)** (first r10): a bearer that comes up
    without an IPv4 address gets a NAT64/IPv4 translation path.

- 🖥️ **LCD dashboard (`mifid`).**
  - **Correct colours** — the ST7735R panels are BGR-wired but the driver programs MADCTL in RGB
    order, so red and blue were swapped; converted once in the renderer.
  - **Rotation** 0/90/180/270 via UCI and a LuCI selector, and the fbcon blinking cursor at the
    panel corner is hidden.
  - **New tiles: VPN state and CPU temperature**, plus a boot logo.
  - **128×128 panel offset fixed** (GRAM `(2,1)`) and the border noise cleared.

- 🧰 **Also**: mac80211 `kmod` release r4, and `hmuf02v5` keeps `kmod-wcn36xx` in the shipped
  image; a `cfgwrite` debugfs node (`echo "226 0" > .../wcn36xx/cfgwrite`) for the #122
  power-save sweep (a diagnostic, not a default); carrier provisioning provisions the modem's
  default profile, refreshes the LTE attach context and activates the carrier MCFG; the
  VoLTE/IMS stack ships on `jz0145` too; the publish-kmod workflow bumps the package that owns
  each kmod; a per-unit baseband identity recorder and manifests are added; and shared LCD
  base-files changes carry board markers so the board-profile gate stays accurate.
