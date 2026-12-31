#!/usr/bin/env python3
"""Render the real lcd-dashboard binary offline for a matrix of states.

The renderer is compiled by run.sh with an ioctl shim and run under bwrap with
a scratch file bound over /dev/fb0.  Each case writes the same view/state key
files the collector produces, runs the one-shot renderer, and converts the
65536-byte BGRA framebuffer to a PPM image.  No device or real framebuffer is
touched.  Exits non-zero if any case fails to render or produces a blank frame.
"""
import os
import pathlib
import struct
import subprocess
import sys
import tempfile

ROOT = pathlib.Path(os.environ.get("ROOT", pathlib.Path(__file__).resolve().parents[2]))
BIN = os.environ.get("BIN")
if not BIN:
    sys.exit("BIN must point to the shim-wrapped renderer binary")
OUT = pathlib.Path(os.environ.get("PREVIEW_OUT", pathlib.Path(__file__).resolve().parent / "out"))
OUT.mkdir(parents=True, exist_ok=True)


def view(iset, extra="", tiles=None, bottom=None, top_left="signal",
         top_right="operator", lang="en", rotation="0"):
    if tiles is None:
        tiles = "tile1=sim\ntile2=wifi\ntile3=traffic\ntile4=battery\n"
    if bottom is None:
        bottom = "bottom1=none\nbottom2=none\n"
    return (
        f"rotation={rotation}\ncolour_order=rgb\n"
        f"icon_set={iset}\nlang={lang}\n"
        f"top_left={top_left}\ntop_right={top_right}\n" + tiles +
        bottom + extra
    )


def state(sim="present", clients="3", rx="1", tx="1", bat="85", chg="0",
          sms="0", call="0", missed="0", wifi_mode="AP", wifi_error="0",
          operator="TEST", speed="0", cpu_temp="49", lte_dbm="", extra=""):
    return (
        f"operator={operator}\nsignal=4\nlte_dbm={lte_dbm}\n"
        f"sim={sim}\nwifi_mode={wifi_mode}\nwifi_error={wifi_error}\nclients={clients}\n"
        f"rx_active={rx}\ntx_active={tx}\nspeed={speed}\n"
        f"battery={bat}\ncharging={chg}\n"
        f"sms_unread={sms}\ncall_active={call}\nmissed_calls={missed}\n"
        f"cpu_temp={cpu_temp}\n" + extra
    )


AUX_TILES = "tile1=vpn\ntile2=cpu_temp\ntile3=sms\ntile4=missed\n"
SMS_TILES = "tile1=sms\ntile2=wifi\ntile3=traffic\ntile4=battery\n"

MIDDLE_PAGES = [
    "sms,missed,vpn,cpu_temp",
    "sim,wifi,traffic,battery",
    "operator,cpu_temp,custom1,custom2",
]
BOTTOM_PAGES = ["ssid,key", "ip,custom1"]
PAGE_STATE = dict(
    sms="2", call="0",
    extra=("vpn=on\nssid=SSID-TEST\nkey=KEY-TEST\n"
           "ip=192.0.2.7\ncustom1=ALPHA\ncustom2=BETA\n"),
)


def tiles_for(page):
    sources = page.split(",")
    return "".join(f"tile{i + 1}={src}\n" for i, src in enumerate(sources))


def bottom_for(page):
    sources = page.split(",")
    return "".join(f"bottom{i + 1}={src}\n" for i, src in enumerate(sources))


def pages_view(iset, middle=None, bottom=None, interval=10):
    extra = ""
    if middle:
        extra += f"tile_rotate=1\ntile_pages={middle}\nrotate_interval={interval}\n"
    if bottom:
        extra += f"bottom_rotate=1\nbottom_pages={bottom}\nrotate_interval={interval}\n"
    return view(iset, extra)


MIDDLE_LIST = ";".join(MIDDLE_PAGES)
BOTTOM_LIST = ";".join(BOTTOM_PAGES)
LONG_LEFT = "LEFT-LABEL-LONG-0123456789"

CASES = [
    ("01-modern", view("modern"), state()),
    ("02-sim-absent", view("modern"),
     state(sim="absent", clients="0", rx="0", tx="0", bat="15", sms="2")),
    ("03-charging-rx", view("modern"),
     state(chg="1", rx="1", tx="0", bat="40")),
    ("04-classic", view("classic"), state()),
    ("05-sms-badge", view("modern"), state(sms="1")),
    ("06-tile-pages",
     view("modern", "tile_rotate=1\n"
                    "tile_pages=sms,missed,vpn,cpu_temp\n"
                    "bottom_rotate=0\n"),
     state()),
    ("07-traffic-idle", view("modern"), state(rx="0", tx="0")),
    ("08-classic-aux", view("classic", tiles=AUX_TILES), state()),
    ("09-modern-aux", view("modern", tiles=AUX_TILES), state()),
    ("10-wifi-error", view("modern"),
     state(clients="0", wifi_mode="none", wifi_error="1", bat="60")),
    ("11-sms-arrived", view("modern", tiles=AUX_TILES), state(sms="2")),
    ("12-active-call", view("modern", tiles=AUX_TILES), state(call="1")),
    ("13-middle-page-0", pages_view("modern", middle=MIDDLE_LIST),
     state(**PAGE_STATE), 0),
    ("14-middle-page-1", pages_view("modern", middle=MIDDLE_LIST),
     state(**PAGE_STATE), 10),
    ("15-middle-page-2", pages_view("modern", middle=MIDDLE_LIST),
     state(**PAGE_STATE), 20),
    ("16-middle-control-0", view("modern", tiles=tiles_for(MIDDLE_PAGES[0])),
     state(**PAGE_STATE)),
    ("17-middle-control-1", view("modern", tiles=tiles_for(MIDDLE_PAGES[1])),
     state(**PAGE_STATE)),
    ("18-middle-control-2", view("modern", tiles=tiles_for(MIDDLE_PAGES[2])),
     state(**PAGE_STATE)),
    ("19-bottom-page-0", pages_view("modern", bottom=BOTTOM_LIST),
     state(**PAGE_STATE), 0),
    ("20-bottom-page-1", pages_view("modern", bottom=BOTTOM_LIST),
     state(**PAGE_STATE), 10),
    ("21-bottom-control-0", view("modern", bottom=bottom_for(BOTTOM_PAGES[0])),
     state(**PAGE_STATE)),
    ("22-bottom-control-1", view("modern", bottom=bottom_for(BOTTOM_PAGES[1])),
     state(**PAGE_STATE)),
    ("23-hidden-sms", view("modern"), state(sms="2")),
    ("24-hidden-call", view("modern"), state(call="1")),
    ("25-hidden-sms-count", view("modern"), state(sms="12")),
    ("26-hidden-both", view("modern"), state(sms="2", call="1")),
    ("27-sms-shown", view("modern", tiles=SMS_TILES), state(sms="2")),
    ("28-both-shown", view("modern", tiles=AUX_TILES),
     state(sms="2", call="1")),
    ("29-sms-shown-call-hidden", view("modern", tiles=SMS_TILES),
     state(sms="2", call="1")),
    ("30-top-left-long-clear", view("modern", top_left="custom1"),
     state(extra=f"custom1={LONG_LEFT}\n")),
    ("31-top-left-long-sms", view("modern", top_left="custom1"),
     state(sms="2", extra=f"custom1={LONG_LEFT}\n")),
    ("32-top-left-long-call", view("modern", top_left="custom1"),
     state(call="1", extra=f"custom1={LONG_LEFT}\n")),
    ("33-top-left-short-sms", view("modern", top_left="custom1"),
     state(sms="2", extra="custom1=LEFT\n")),
    ("34-top-bg-101010-sms", view("modern", "color_top_bg=#101010\n"),
     state(sms="2")),
    ("35-top-bg-000000-call", view("modern", "color_top_bg=#000000\n"),
     state(call="1")),
    ("36-hidden-sms-99", view("modern"), state(sms="99")),
    ("37-hidden-sms-100", view("modern"), state(sms="100")),
    ("38-ru-hidden-sms", view("modern", lang="ru"), state(sms="2")),
    ("39-ru-hidden-call", view("modern", lang="ru"), state(call="1")),
    ("40-rot90-hidden-sms", view("modern", rotation="90"), state(sms="2")),
    ("41-rot180-hidden-call", view("modern", rotation="180"), state(call="1")),
    ("42-rot270-hidden-both", view("modern", rotation="270"),
     state(sms="2", call="1")),
    ("43-top-left-short-clear", view("modern", top_left="custom1"),
     state(extra="custom1=LEFT\n")),
    ("44-top-left-short-call", view("modern", top_left="custom1"),
     state(call="1", extra="custom1=LEFT\n")),
    ("45-top-bg-ffffff-sms", view("modern", "color_top_bg=#ffffff\n"),
     state(sms="2")),
    ("46-top-left-ip-sms", view("modern", top_left="ip"),
     state(sms="2", extra="ip=192.168.8.123\n")),
    ("47-top-left-ssid-call", view("modern", top_left="ssid"),
     state(call="1", extra="ssid=SSID-TEST\n")),
    ("48-compact-bottom",
     view("modern", "layout=compact\n",
          bottom="bottom1=ssid\nbottom2=key\n"),
     state(extra="ssid=SSID-TEST\nkey=KEY-TEST\n")),
    ("49-standard-bottom",
     view("modern", bottom="bottom1=ssid\nbottom2=key\n"),
     state(extra="ssid=SSID-TEST\nkey=KEY-TEST\n")),
    ("50-status-on",
     view("modern", "layout=status\n",
          bottom="bottom1=ssid\nbottom2=key\n"),
     state(sms="2", call="1",
           extra="vpn=on\nssid=SSID-TEST\nkey=KEY-TEST\n")),
    ("51-status-off",
     view("modern", "layout=status\n",
          bottom="bottom1=ssid\nbottom2=key\n"),
     state(sms="0", call="0",
           extra="vpn=off\nssid=SSID-TEST\nkey=KEY-TEST\n")),
    ("52-no-network",
     view("modern", bottom="bottom1=ssid\nbottom2=key\n"),
     state(operator="No Network", extra="ssid=SSID-TEST\nkey=KEY-TEST\n")),
    ("53-no-sim",
     view("modern", bottom="bottom1=ssid\nbottom2=key\n"),
     state(operator="No SIM", extra="ssid=SSID-TEST\nkey=KEY-TEST\n")),
    ("54-ru-no-network",
     view("modern", lang="ru", bottom="bottom1=ssid\nbottom2=key\n"),
     state(operator="No Network", extra="ssid=SSID-TEST\nkey=KEY-TEST\n")),
    ("55-temp-warn",
     view("modern", tiles=AUX_TILES, bottom="bottom1=ssid\nbottom2=key\n"),
     state(cpu_temp="65", extra="ssid=SSID-TEST\nkey=KEY-TEST\n")),
    ("56-temp-hot",
     view("modern", tiles=AUX_TILES, bottom="bottom1=ssid\nbottom2=key\n"),
     state(cpu_temp="82", extra="ssid=SSID-TEST\nkey=KEY-TEST\n")),
    ("57-data-speed",
     view("modern", bottom="bottom1=ssid\nbottom2=key\n"),
     state(speed="1536000", extra="ssid=SSID-TEST\nkey=KEY-TEST\n")),
    ("58-classic-charging", view("classic"), state(bat="99", chg="1")),
    ("59-classic-not-charging", view("classic"), state(bat="99", chg="0")),
    ("60-modern-charging", view("modern"), state(bat="99", chg="1")),
    ("61-modern-not-charging", view("modern"), state(bat="99", chg="0")),
    ("62-classic-wifi-idle", view("classic"), state(clients="0")),
    ("63-status-vpn-down",
     view("modern", "layout=status\n",
          bottom="bottom1=ssid\nbottom2=key\n"),
     state(sms="0", call="0",
           extra="vpn=down\nssid=SSID-TEST\nkey=KEY-TEST\n")),
    ("64-classic-vpn-down", view("classic", tiles=AUX_TILES),
     state(extra="vpn=down\n")),
    ("65-modern-vpn-down", view("modern", tiles=AUX_TILES),
     state(extra="vpn=down\n")),
    ("66-classic-vpn-on", view("classic", tiles=AUX_TILES),
     state(extra="vpn=on\n")),
    ("67-classic-traffic-idle", view("classic"),
     state(rx="0", tx="0", speed="0")),
    ("68-classic-low-charging", view("classic"),
     state(bat="14", chg="1")),
    ("69-classic-low-idle", view("classic"),
     state(bat="14", chg="0")),
    ("70-modern-low-charging", view("modern"),
     state(bat="14", chg="1")),
    ("71-modern-low-idle", view("modern"),
     state(bat="14", chg="0")),
    ("72-long-ssid",
     view("modern", "layout=status\n",
          bottom="bottom1=ssid\nbottom2=key\n"),
     state(extra="ssid=mf601-router\nkey=shayesha\n")),
    ("76-battery-5", view("modern"), state(bat="5", chg="0")),
    ("77-battery-50", view("modern"), state(bat="50", chg="0")),
    ("78-battery-95", view("modern"), state(bat="95", chg="0")),
    ("79-lte-dbm-green", view("modern"), state(lte_dbm="-82")),
    ("80-lte-dbm-yellow", view("modern"), state(lte_dbm="-98")),
    ("81-lte-dbm-red", view("modern"), state(lte_dbm="-112")),
    ("82-lte-dbm-with-alert", view("modern"), state(lte_dbm="-112", sms="2")),
    ("84-status-sms-no-badge",
     view("modern", "layout=status\n",
          bottom="bottom1=ssid\nbottom2=key\n"),
     state(sms="3", call="0", lte_dbm="-104",
           extra="ssid=SSID-TEST\nkey=KEY-TEST\n")),
]


READER_PAGE = (
    "title=SMS 1/3\n"
    "header=AD-AIRBNK-S 29/12 21:58\n"
    "line1=Rs 35 paid at Banglaore-\n"
    "line2=for **9965 on 29/12/26\n"
    "line3=Txn ID: PH612292122904940\n"
    "line4=In case of emergency,\n"
    "line5=call NHAI helpline 1033\n"
    "line6=Airtel Payments Bank\n"
    "hint1=1 TAP: NEXT PAGE 1/1\n"
    "hint2=2 TAP: BACK\n"
)
READER_MENU = (
    "title=INBOX\n"
    "header=3 SMS  2 MISSED\n"
    "select=2\n"
    "line1=SMS (3)\n"
    "line2=Missed calls (2)\n"
    "line3=Back to dashboard\n"
    "hint1=1 TAP: NEXT ITEM\n"
    "hint2=2 TAP: OPEN\n"
)
READER_CASES = [
    ("83-reader-menu",
     view("modern", "layout=status\n", bottom="bottom1=ssid\nbottom2=key\n"),
     state(), READER_MENU),
    ("73-reader-sms",
     view("modern", "layout=status\n", bottom="bottom1=ssid\nbottom2=key\n"),
     state(), READER_PAGE),
    ("74-reader-sms-rot180",
     view("modern", "layout=status\n",
          bottom="bottom1=ssid\nbottom2=key\n", rotation="180"),
     state(), READER_PAGE),
    ("75-missed-count",
     view("modern", "layout=status\n"),
     state(missed="2", sim="absent", clients="0", rx="0", tx="0"), None),
]


def bwrap_cmd(fb, run_dir, at=None):
    cmd = [
        "bwrap", "--die-with-parent",
        "--ro-bind", "/", "/",
        "--dev", "/dev",
        "--bind", str(fb), "/dev/fb0",
        "--tmpfs", "/run",
        "--ro-bind", str(run_dir), "/run/lcd-dashboard",
    ]
    if at is not None:
        cmd += ["--setenv", "LCD_PREVIEW_TIME", str(at)]
    return cmd + [BIN]


def to_ppm(data, path):
    ppm = bytearray(b"P6\n128 128\n255\n")
    for i in range(0, len(data), 4):
        b, g, r, _a = data[i:i + 4]
        ppm.extend((r, g, b))
    path.write_bytes(ppm)


def pixel(data, x, y):
    return struct.unpack_from("<I", data, (y * 128 + x) * 4)[0]


def mask(data, x0, x1, y0, y1, bg=0x101010):
    return {
        (x, y)
        for y in range(y0, y1 + 1)
        for x in range(x0, x1 + 1)
        if pixel(data, x, y) != bg
    }


def topmost_non_bg(data, x0, x1, y0=32, y1=63, bg=0x101010):
    for y in range(y0, y1 + 1):
        for x in range(x0, x1 + 1):
            if pixel(data, x, y) != bg:
                return y
    return None


def unrotate_frame(data, degrees):
    out = bytearray(65536)
    for y in range(128):
        for x in range(128):
            if degrees == 90:
                px, py = 127 - y, x
            elif degrees == 180:
                px, py = 127 - x, 127 - y
            elif degrees == 270:
                px, py = y, 127 - x
            else:
                px, py = x, y
            src = (py * 128 + px) * 4
            dst = (y * 128 + x) * 4
            out[dst:dst + 4] = data[src:src + 4]
    return bytes(out)


def check_layout_and_states(rendered):
    compact = rendered["48-compact-bottom"]
    standard = rendered["49-standard-bottom"]
    status_on = rendered["50-status-on"]
    status_off = rendered["51-status-off"]
    MID_BG = 0x101010
    TILE_ON = 0x3fb34f
    TILE_OFF = 0xff5252
    TILE_IDLE = 0x1e6fe0

    def has_colour(data, x0, x1, y0, y1, colour):
        return any(pixel(data, x, y) == colour
                   for x in range(x0, x1 + 1) for y in range(y0, y1 + 1))

    def has_bright(data, x0, x1, y0, y1, minimum=200):
        for y in range(y0, y1 + 1):
            for x in range(x0, x1 + 1):
                c = pixel(data, x, y)
                if min((c >> 16) & 0xff, (c >> 8) & 0xff, c & 0xff) >= minimum:
                    return True
        return False

    def has_neutral(data, x0, x1, y0, y1, minimum=180):
        for y in range(y0, y1 + 1):
            for x in range(x0, x1 + 1):
                c = pixel(data, x, y)
                r, g, b = (c >> 16) & 0xff, (c >> 8) & 0xff, c & 0xff
                if r == g == b and r >= minimum:
                    return True
        return False

    def has_tint(data, x0, x1, y0, y1, channel):
        for y in range(y0, y1 + 1):
            for x in range(x0, x1 + 1):
                c = pixel(data, x, y)
                r, g, b = (c >> 16) & 0xff, (c >> 8) & 0xff, c & 0xff
                if channel == "red" and r >= 90 and r >= 1.5 * g and r >= 1.5 * b:
                    return True
                if channel == "green" and g >= 90 and g >= 1.4 * r and g >= 1.4 * b:
                    return True
        return False

    def non_bg_bbox(data, x0, x1, y0, y1, bg):
        pts = [(x, y) for y in range(y0, y1 + 1)
               for x in range(x0, x1 + 1) if pixel(data, x, y) != bg]
        if not pts:
            return None
        xs = [p[0] for p in pts]
        ys = [p[1] for p in pts]
        return min(xs), max(xs), min(ys), max(ys)

    def tile_has(data, tile, colour, y0=33, y1=78):
        return has_colour(data, tile * 32, tile * 32 + 31, y0, y1, colour)

    for y in range(104, 128):
        for x in range(128):
            if pixel(compact, x, y) != 0:
                sys.exit(f"compact layout drew below its 104-row viewport at {x},{y}")
    if pixel(standard, 10, 104) != 0x1e6fe0:
        sys.exit("standard layout no longer uses the full 128x128 frame")
    for label, y0, y1 in (("line 1", 71, 84), ("line 2", 87, 100)):
        bbox = non_bg_bbox(compact, 0, 127, y0, y1, 0x1e6fe0)
        if bbox is None:
            sys.exit(f"compact bottom {label} is not visible above the bezel")

    if pixel(status_on, 0, 104) != MID_BG or pixel(status_on, 127, 127) != MID_BG:
        sys.exit("status strip does not fill the bottom 24-row strip")
    for y in range(104, 128):
        if pixel(status_on, 42, y) != MID_BG or pixel(status_on, 85, y) != MID_BG:
            sys.exit("status strip cells spill across their separators")
    cells = ((0, 41), (43, 84), (86, 127))
    for x0, x1 in cells:
        if not has_neutral(status_on, x0, x1, 106, 115, 180):
            sys.exit("status strip label is missing")
        if not has_colour(status_on, x0, x1, 115, 125, TILE_ON):
            sys.exit("active status-strip value is not green")
    if not has_colour(status_off, 0, 41, 115, 125, TILE_IDLE):
        sys.exit("VPN OFF status-strip value is not blue")
    status_down = rendered["63-status-vpn-down"]
    if not has_colour(status_down, 0, 41, 115, 125, TILE_OFF):
        sys.exit("VPN enabled-but-down status-strip value is not red")
    for x0, x1 in cells[1:]:
        if not has_neutral(status_off, x0, x1, 115, 125, 170):
            sys.exit("inactive call/SMS status-strip value is not neutral")

    modern = rendered["01-modern"]
    classic = rendered["04-classic"]
    for tile in range(4):
        if not tile_has(modern, tile, TILE_ON):
            sys.exit(f"modern tile {tile + 1} is missing its active icon colour")
        if not tile_has(classic, tile, TILE_ON):
            sys.exit(f"classic tile {tile + 1} is missing its active icon colour")
    if modern[65536 // 2:] == classic[65536 // 2:]:
        sys.exit("modern and classic icon sets are identical")

    classic_aux = rendered["08-classic-aux"]
    modern_aux = rendered["09-modern-aux"]
    if not tile_has(classic_aux, 0, TILE_IDLE):
        sys.exit("classic VPN icon/label is not blue when off")
    if not tile_has(modern_aux, 0, TILE_IDLE):
        sys.exit("modern VPN shield/label is not blue when off")
    if not tile_has(rendered["64-classic-vpn-down"], 0, TILE_OFF):
        sys.exit("classic VPN icon/label is not red when enabled but down")
    if not tile_has(rendered["65-modern-vpn-down"], 0, TILE_OFF):
        sys.exit("modern VPN shield/label is not red when enabled but down")
    if not tile_has(rendered["66-classic-vpn-on"], 0, TILE_ON):
        sys.exit("classic VPN icon/label is not green when connected")
    keyhole = pixel(modern_aux, 16, 47)
    if ((keyhole >> 16) & 0xff) > 100:
        sys.exit("modern VPN shield lost its lock keyhole")
    if topmost_non_bg(classic_aux, 32, 63, 33, 57, MID_BG) != 34:
        sys.exit("classic CPU temperature icon is not at the expected row")
    if topmost_non_bg(modern_aux, 32, 63, 33, 57, MID_BG) != 37:
        sys.exit("modern CPU temperature icon is not at the expected row")
    if not tile_has(classic_aux, 1, TILE_ON) or not tile_has(modern_aux, 1, TILE_ON):
        sys.exit("healthy temperature icon/value is not green")
    if not tile_has(rendered["55-temp-warn"], 1, 0xf9a825):
        sys.exit("warm temperature icon/value is not yellow")
    if not tile_has(rendered["56-temp-hot"], 1, TILE_OFF):
        sys.exit("hot temperature icon/value is not red")
    speed_bbox = non_bg_bbox(rendered["57-data-speed"], 64, 95, 62, 74, MID_BG)
    if speed_bbox is None:
        sys.exit("network speed value is missing")
    if speed_bbox[0] < 64 or speed_bbox[1] > 95:
        sys.exit(f"network speed value spills across its tile: {speed_bbox}")

    for chg_name, idle_name in (
            ("58-classic-charging", "59-classic-not-charging"),
            ("60-modern-charging", "61-modern-not-charging"),
            ("68-classic-low-charging", "69-classic-low-idle"),
            ("70-modern-low-charging", "71-modern-low-idle")):
        chg = rendered[chg_name]
        noc = rendered[idle_name]
        diff = {(x, y) for y in range(33, 58) for x in range(96, 128)
                if pixel(chg, x, y) != pixel(noc, x, y)}
        if not diff:
            sys.exit(f"{chg_name}: charging bolt is not drawn inside the battery")
        if not any(pixel(chg, x, y) == 0xf9a825 for x, y in diff):
            sys.exit(f"{chg_name}: charging bolt is not yellow in the battery")
        if "low" in chg_name and not tile_has(chg, 3, TILE_OFF):
            sys.exit(f"{chg_name}: low battery is no longer red")

    # Larger battery: 24x20 cell, green charge fill proportional to percent
    # over a white empty area (5% -> 1 green row, 95% -> 19 green rows).
    for name, want_rows in (("76-battery-5", 1), ("77-battery-50", 10),
                            ("78-battery-95", 19)):
        frame = rendered[name]
        green_rows = []
        white_px = 0
        for y in range(33, 60):
            row_green = 0
            for x in range(96, 128):
                c = pixel(frame, x, y)
                if c == TILE_ON:
                    row_green += 1
                elif c == 0xffffff:
                    white_px += 1
            if row_green:
                green_rows.append(y)
        if len(green_rows) != want_rows:
            sys.exit(f"{name}: expected {want_rows} green battery rows, got {len(green_rows)}")
        if white_px < 20:
            sys.exit(f"{name}: battery empty area is not white")
        if not any(pixel(frame, x, y) == TILE_ON
                   for x in range(96, 120) for y in range(33, 60)):
            sys.exit(f"{name}: battery charge fill is missing")
        if max(green_rows) - min(green_rows) + 1 != len(green_rows):
            sys.exit(f"{name}: battery charge fill is not contiguous from the bottom")

    # A 17-character SSID is 129 px in the large font; it must be condensed
    # into the 128 px band instead of dropping the whole line to the tiny
    # fallback font.
    long_ssid = rendered["72-long-ssid"]
    bbox = non_bg_bbox(long_ssid, 0, 127, 68, 85, 0x1e6fe0)
    if bbox is None:
        sys.exit("long SSID line is missing")
    minx, maxx, miny, maxy = bbox
    if maxy - miny + 1 < 8:
        sys.exit(f"long SSID fell back to the small font (height {maxy - miny + 1})")
    if minx < 0 or maxx > 127:
        sys.exit(f"long SSID spills outside the panel: {bbox}")

    # LTE dBm readout under signal bars: color tracks RSRP strength.
    def dbm_has(data, colour):
        return any(pixel(data, x, y) == colour
                   for y in range(23, 29) for x in range(0, 43))
    if not dbm_has(rendered["79-lte-dbm-green"], TILE_ON):
        sys.exit("green LTE dBm readout is not green")
    if not dbm_has(rendered["80-lte-dbm-yellow"], 0xf9a825):
        sys.exit("medium LTE dBm readout is not yellow")
    if not dbm_has(rendered["81-lte-dbm-red"], TILE_OFF):
        sys.exit("weak LTE dBm readout is not red")
    if not dbm_has(rendered["82-lte-dbm-with-alert"], TILE_OFF):
        sys.exit("LTE dBm readout disappears when alert plate is shown")
    no_dbm_band = pixel(rendered["01-modern"], 0, 0)
    if any(pixel(rendered["01-modern"], x, y) != no_dbm_band
           for y in range(23, 29) for x in range(0, 43)):
        sys.exit("LTE dBm plate appears without lte_dbm state")

    sim_absent = rendered["02-sim-absent"]
    error = rendered["10-wifi-error"]
    if not tile_has(modern, 1, TILE_ON):
        sys.exit("connected Wi-Fi icon is not green")
    if not has_colour(sim_absent, 32, 63, 33, 57, TILE_ON):
        sys.exit("idle Wi-Fi AP icon is not green")
    if not has_tint(sim_absent, 32, 63, 58, 78, "red"):
        sys.exit("Wi-Fi client-count label is not red with zero clients")
    classic_wifi = rendered["62-classic-wifi-idle"]
    if not has_colour(classic_wifi, 32, 63, 33, 57, TILE_ON):
        sys.exit("classic Wi-Fi AP icon is not green")
    if not has_tint(classic_wifi, 32, 63, 58, 78, "red"):
        sys.exit("classic W0 label is not red with zero clients")
    if not tile_has(error, 1, TILE_OFF):
        sys.exit("Wi-Fi error icon is not red")
    wifi_shapes = {
        name: mask(rendered[name], 32, 63, 34, 57, MID_BG)
        for name in ("01-modern", "02-sim-absent", "10-wifi-error")
    }
    if len(set(frozenset(v) for v in wifi_shapes.values())) != 3:
        sys.exit("Wi-Fi connected/idle/error icons do not use distinct shapes")
    if not tile_has(sim_absent, 0, TILE_OFF):
        sys.exit("absent SIM icon/label is not red")
    if not tile_has(sim_absent, 3, TILE_OFF):
        sys.exit("low battery percentage label is not red")
    if not tile_has(sim_absent, 3, 0xffffff):
        sys.exit("discharging battery has no white empty area")
    if not tile_has(sim_absent, 3, TILE_ON):
        sys.exit("discharging battery has no green charge fill")
    if not tile_has(sim_absent, 2, TILE_ON):
        sys.exit("idle traffic icon/label is not full-brightness green")

    plain = rendered["09-modern-aux"]
    sms_active = rendered["11-sms-arrived"]
    call_active = rendered["12-active-call"]
    for tile in (2, 3):
        if not tile_has(plain, tile, 0x1e6fe0):
            sys.exit(f"inactive modern tile {tile + 1} is not blue")
    if not tile_has(sms_active, 2, TILE_ON):
        sys.exit("arrived SMS icon is not green")
    if not tile_has(sms_active, 3, 0x1e6fe0) or tile_has(sms_active, 3, TILE_ON):
        sys.exit("SMS state changed the inactive call colour")
    if mask(plain, 64, 95, 33, 57, MID_BG) == mask(sms_active, 64, 95, 33, 57, MID_BG):
        sys.exit("arrived SMS icon did not change shape")
    if not tile_has(call_active, 3, TILE_ON):
        sys.exit("active call icon is not green")
    if not tile_has(call_active, 2, 0x1e6fe0) or tile_has(call_active, 2, TILE_ON):
        sys.exit("active call state changed the inactive SMS colour")
    if mask(plain, 96, 127, 33, 57, MID_BG) == mask(call_active, 96, 127, 33, 57, MID_BG):
        sys.exit("active call icon did not change shape")

    active = rendered["01-modern"]
    idle = rendered["07-traffic-idle"]
    for label, x0, x1 in (("up", 81, 91), ("down", 68, 78)):
        a = mask(active, x0, x1, 37, 52, MID_BG)
        i = mask(idle, x0, x1, 37, 52, MID_BG)
        if len(a) <= len(i) or not (a & i):
            sys.exit(f"modern {label} arrow does not gain weight when active")
    if not tile_has(idle, 2, TILE_ON):
        sys.exit("idle traffic icon/label is not full-brightness green")
    classic_idle = rendered["67-classic-traffic-idle"]
    if not has_colour(classic_idle, 68, 91, 34, 49, TILE_ON):
        sys.exit("classic idle traffic arrows are not full-brightness green")
    dim_traffic = (0x3fb34f >> 1) & 0x7f7f7f
    if has_colour(classic_idle, 64, 95, 33, 57, dim_traffic):
        sys.exit("classic idle traffic arrows are still dimmed")

    middle_pages = ["13-middle-page-0", "14-middle-page-1", "15-middle-page-2"]
    middle_controls = ["16-middle-control-0", "17-middle-control-1",
                       "18-middle-control-2"]
    for index, (page_name, control_name) in enumerate(zip(middle_pages,
                                                           middle_controls)):
        if rendered[page_name] != rendered[control_name]:
            sys.exit(f"middle page {index} does not match its requested sources")
    if len({rendered[name] for name in middle_pages}) != len(middle_pages):
        sys.exit("middle pages do not change content in order")

    bottom_pages = ["19-bottom-page-0", "20-bottom-page-1"]
    bottom_controls = ["21-bottom-control-0", "22-bottom-control-1"]
    for index, (page_name, control_name) in enumerate(zip(bottom_pages,
                                                           bottom_controls)):
        if rendered[page_name] != rendered[control_name]:
            sys.exit(f"bottom page {index} does not match its requested sources")
    if len({rendered[name] for name in bottom_pages}) != len(bottom_pages):
        sys.exit("bottom pages do not change content in order")

    def channel(value):
        value /= 255.0
        return value / 12.92 if value <= 0.03928 else ((value + 0.055) / 1.055) ** 2.4

    def luminance(colour):
        return (0.2126 * channel((colour >> 16) & 0xff) +
                0.7152 * channel((colour >> 8) & 0xff) +
                0.0722 * channel(colour & 0xff))

    def contrast(a, b):
        high, low = sorted((luminance(a), luminance(b)), reverse=True)
        return (high + 0.05) / (low + 0.05)

    def expect_pixel(data, x, y, colour, label):
        if pixel(data, x, y) != colour:
            sys.exit(f"{label}: pixel at {x},{y} is {pixel(data, x, y):06x}, wanted {colour:06x}")

    def band_colour(data):
        return pixel(data, 0, 0)

    def check_clean_top(name):
        data = rendered[name]
        band = band_colour(data)
        for y in range(0, 11):
            for x in range(30, 128):
                if pixel(data, x, y) != band:
                    sys.exit(f"{name}: unexpected alert plate at {x},{y}")
        bbox = non_bg_bbox(data, 32, 127, 11, 31, band)
        if bbox is None:
            sys.exit(f"{name}: operator text is missing")
        minx, maxx, miny, maxy = bbox
        if not 11 <= miny <= 13:
            sys.exit(f"{name}: operator text starts on row {miny}, expected 12")
        if maxx - minx < 12 or maxy - miny < 5:
            sys.exit(f"{name}: operator text is missing or clipped")
        if abs((minx + maxx) / 2 - 85.5) > 4:
            sys.exit(f"{name}: operator text is not centred in its 96px zone")

    def check_operator_below(name, signal_left=True):
        data = rendered[name]
        band = band_colour(data)
        visible = contrast(band, 0xffffff) >= 3.0
        x0, x1, centre = (44, 127, 85.5) if signal_left else (64, 123, 93.5)
        if visible:
            bbox = non_bg_bbox(data, x0, x1, 16, 31, band)
            if bbox is None:
                sys.exit(f"{name}: operator text below the alert plate is missing")
            minx, maxx, miny, maxy = bbox
            if not 16 <= miny <= 19 or maxy - miny < 5 or maxx - minx < 12:
                sys.exit(f"{name}: operator text below the alert plate is misplaced")
            if abs((minx + maxx) / 2 - centre) > 4:
                sys.exit(f"{name}: lower operator text is not centred")
            if signal_left and not has_bright(data, 3, 29, 3, 24, 200):
                sys.exit(f"{name}: signal bars are missing next to the alert plate")

    def badge_box(data, kind, name):
        band = band_colour(data)
        plate = pixel(data, 126, 8)
        if kind == "sms":
            x = 126
            while x >= 0 and pixel(data, x, 0) == plate:
                x -= 1
            left = x + 1
        else:
            xs = [x for x in range(128) if pixel(data, x, 0) == plate]
            if not xs:
                sys.exit(f"{name} {kind} plate has no top-row pixels")
            left = min(xs) - 3
        if left < 0 or left > 118:
            sys.exit(f"{name} {kind} plate left edge is out of range")
        return left, 127 - left, plate, band

    def check_badge_text(name, data, kind, left, bw, plate):
        bh = 16
        right = left + bw - 1
        band = band_colour(data)
        if contrast(plate, band) < 3.0:
            sys.exit(f"{name} {kind} plate contrast against the top band is below 3:1")
        if kind == "sms":
            for x, y in ((left, 0), (right, 0), (left, bh - 1), (right, bh - 1)):
                expect_pixel(data, x, y, plate, f"{name} SMS plate corner")
            for y in range(bh):
                expect_pixel(data, left, y, plate, f"{name} SMS plate left padding")
                expect_pixel(data, left + 1, y, plate, f"{name} SMS plate left padding")
                expect_pixel(data, right, y, plate, f"{name} SMS plate right padding")
            for x in range(left, right + 1):
                expect_pixel(data, x, 0, plate, f"{name} SMS plate top edge")
                expect_pixel(data, x, bh - 1, plate, f"{name} SMS plate bottom edge")
        else:
            for x, y in ((left, 0), (right, 0), (left, bh - 1), (right, bh - 1)):
                expect_pixel(data, x, y, band, f"{name} call plate corner")
            expect_pixel(data, left + 3, 0, plate, f"{name} call plate top edge")
            expect_pixel(data, right - 3, 0, plate, f"{name} call plate top edge")
            expect_pixel(data, left, 3, plate, f"{name} call plate side edge")
            expect_pixel(data, right, 3, plate, f"{name} call plate side edge")
            expect_pixel(data, left, 8, plate, f"{name} call plate left padding")
            expect_pixel(data, right, 8, plate, f"{name} call plate right padding")

        fg = []
        for y in range(2, bh - 2):
            for x in range(left + 2, right - 1):
                c = pixel(data, x, y)
                if c != plate:
                    fg.append((x, y, c))
        if not fg:
            sys.exit(f"{name} {kind} badge text is empty")
        max_contrast = max(contrast(c, plate) for _x, _y, c in fg)
        if max_contrast < 7.0:
            sys.exit(f"{name} {kind} badge text contrast is below 7:1")
        ink = [(x, y) for x, y, c in fg if contrast(c, plate) >= 1.5]
        if not ink:
            sys.exit(f"{name} {kind} badge has no visible text")
        minx = min(x for x, _y in ink)
        maxx = max(x for x, _y in ink)
        miny = min(y for _x, y in ink)
        maxy = max(y for _x, y in ink)
        if maxx - minx < 10 or maxy - miny < 5:
            sys.exit(f"{name} {kind} badge text is missing or clipped")

    def check_sms_badge(name, text, signal_left=True):
        data = rendered[name]
        left, bw, plate, _band = badge_box(data, "sms", name)
        check_badge_text(name, data, "sms", left, bw, plate)
        check_operator_below(name, signal_left)
        return left, bw

    def check_call_badge(name, text, signal_left=True):
        data = rendered[name]
        left, bw, plate, _band = badge_box(data, "call", name)
        check_badge_text(name, data, "call", left, bw, plate)
        check_operator_below(name, signal_left)
        return left, bw

    def check_left_label(name, expect_y):
        data = rendered[name]
        band = band_colour(data)
        bbox = non_bg_bbox(data, 3, 60, 0, 28, band)
        if bbox is None:
            sys.exit(f"{name} left label is missing")
        minx, maxx, miny, maxy = bbox
        if abs(miny - expect_y) > 1:
            sys.exit(f"{name} left label starts on row {miny}, expected {expect_y}")
        if maxy - miny < 4 or maxx - minx < 6:
            sys.exit(f"{name} left label is too small")

    def check_clipped_left_label(name, full_text, alert_text):
        data = rendered[name]
        band = band_colour(data)
        kind = "call" if alert_text == "CALL" else "sms"
        left, _bw, _plate, _band = badge_box(data, kind, name)
        bbox = non_bg_bbox(data, 3, left - 1, 0, 12, band)
        if bbox is None:
            sys.exit(f"{name} left label is missing")
        minx, maxx, miny, maxy = bbox
        if maxx > left - 5:
            sys.exit(f"{name} left label runs into the alert plate")
        if miny > 3 or maxy - miny < 4:
            sys.exit(f"{name} left label is misplaced")
        for y in range(0, 13):
            for x in range(left - 4, left):
                expect_pixel(data, x, y, band, f"{name} alert gap")

    check_clean_top("01-modern")
    sms2 = check_sms_badge("23-hidden-sms", "SMS 2")
    sms12 = check_sms_badge("25-hidden-sms-count", "SMS 12")
    check_call_badge("24-hidden-call", "CALL")
    check_call_badge("26-hidden-both", "CALL")
    if rendered["23-hidden-sms"] == rendered["24-hidden-call"]:
        sys.exit("SMS and call alert plates are not distinct")
    if sms12[1] <= sms2[1]:
        sys.exit("SMS plate did not grow for a two-digit count")
    expect_pixel(rendered["26-hidden-both"], 65, 0,
                 band_colour(rendered["26-hidden-both"]), "26-hidden-both")
    check_clean_top("27-sms-shown")
    check_clean_top("28-both-shown")
    check_call_badge("29-sms-shown-call-hidden", "CALL")

    clear_bbox = non_bg_bbox(rendered["30-top-left-long-clear"], 3, 16, 10, 27,
                             band_colour(rendered["30-top-left-long-clear"]))
    if clear_bbox is None:
        sys.exit("long top_left label is missing")
    check_sms_badge("31-top-left-long-sms", "SMS 2", signal_left=False)
    check_clipped_left_label("31-top-left-long-sms", LONG_LEFT, "SMS 2")
    check_call_badge("32-top-left-long-call", "CALL", signal_left=False)
    check_clipped_left_label("32-top-left-long-call", LONG_LEFT, "CALL")
    check_sms_badge("33-top-left-short-sms", "SMS 2", signal_left=False)
    check_left_label("33-top-left-short-sms", 2)

    expect_pixel(rendered["34-top-bg-101010-sms"], 0, 0, 0x101010,
                 "34 top band background")
    check_sms_badge("34-top-bg-101010-sms", "SMS 2")
    expect_pixel(rendered["35-top-bg-000000-call"], 0, 0, 0x000000,
                 "35 top band background")
    check_call_badge("35-top-bg-000000-call", "CALL")
    sms99 = check_sms_badge("36-hidden-sms-99", "SMS 99")
    sms99p = check_sms_badge("37-hidden-sms-100", "SMS 99+")
    if sms99p[1] <= sms99[1]:
        sys.exit("SMS plate did not grow for the 99+ badge")
    ru_sms = check_sms_badge("38-ru-hidden-sms", "СМС 2")
    if ru_sms[1] < 20:
        sys.exit("Russian SMS badge is too narrow for its text")
    ru_call = check_call_badge("39-ru-hidden-call", "ВЫЗОВ")
    if ru_call[1] < 30:
        sys.exit("Russian call badge is too narrow for its text")
    if unrotate_frame(rendered["40-rot90-hidden-sms"], 90) != rendered["23-hidden-sms"]:
        sys.exit("rotated 90 hidden SMS alert does not match the unrotated frame")
    if unrotate_frame(rendered["41-rot180-hidden-call"], 180) != rendered["24-hidden-call"]:
        sys.exit("rotated 180 hidden call alert does not match the unrotated frame")
    if unrotate_frame(rendered["42-rot270-hidden-both"], 270) != rendered["26-hidden-both"]:
        sys.exit("rotated 270 both-alert frame does not match the unrotated frame")
    check_left_label("43-top-left-short-clear", 12)
    check_call_badge("44-top-left-short-call", "CALL", signal_left=False)
    check_left_label("44-top-left-short-call", 2)
    expect_pixel(rendered["45-top-bg-ffffff-sms"], 0, 0, 0xffffff,
                 "45 top band background")
    check_sms_badge("45-top-bg-ffffff-sms", "SMS 2")
    check_sms_badge("46-top-left-ip-sms", "SMS 2", signal_left=False)
    check_clipped_left_label("46-top-left-ip-sms", "192.168.8.123", "SMS 2")
    check_call_badge("47-top-left-ssid-call", "CALL", signal_left=False)
    check_clipped_left_label("47-top-left-ssid-call", "SSID-TEST", "CALL")
    check_clean_top("52-no-network")
    check_clean_top("53-no-sim")
    check_clean_top("54-ru-no-network")
    # layout=status already shows SMS count in the bottom strip; no duplicate
    # top-right SMS alert plate.
    status_sms = rendered["84-status-sms-no-badge"]
    status_band = pixel(status_sms, 0, 0)
    if any(pixel(status_sms, x, y) != status_band
           for y in range(0, 13) for x in range(112, 128)):
        sys.exit("layout=status still draws the top-right SMS alert plate")

def check_reader(rendered):
    page = rendered["73-reader-sms"]
    if pixel(page, 0, 0) != 0x3fb34f:
        sys.exit("reader header band is not top_bg")
    if pixel(page, 0, 110) != 0x1e6fe0:
        sys.exit("reader footer band is not bottom_bg")
    # Title, header, body lines and footer must all carry visible ink.
    def has_white(data, y0, y1):
        return any(pixel(data, x, y) == 0xffffff
                   for y in range(y0, y1 + 1) for x in range(128))
    for label, y0, y1 in (("title", 0, 13), ("header", 17, 25),
                          ("body", 30, 102), ("footer", 110, 125)):
        if not has_white(page, y0, y1):
            sys.exit(f"reader {label} text is missing")
    if unrotate_frame(rendered["74-reader-sms-rot180"], 180) != page:
        sys.exit("rotated reader page does not match the unrotated page")
    menu = rendered["83-reader-menu"]
    # Selected menu row (line 2) gets the blue highlight bar.
    if pixel(menu, 2, 38) != 0x1e6fe0 or pixel(menu, 2, 40) != 0x1e6fe0:
        sys.exit("reader menu selection bar is missing")
    if pixel(menu, 2, 30) == 0x1e6fe0:
        sys.exit("reader menu highlights the wrong row")
    # Both footer hint lines must carry text (single and double tap legend).
    for label, y0, y1 in (("hint1", 107, 114), ("hint2", 117, 124)):
        if not any(pixel(menu, x, y) == 0xffffff
                   for y in range(y0, y1 + 1) for x in range(128)):
            sys.exit(f"reader menu {label} text is missing")

    missed = rendered["75-missed-count"]
    # The CALL value in the status strip turns red with a missed-call count.
    if not any(pixel(missed, x, y) == 0xff5252
               for y in range(115, 126) for x in range(43, 85)):
        sys.exit("missed-call status value is not red")


def main():
    rendered = {}
    with tempfile.TemporaryDirectory(prefix="lcd-render-") as tmp:
        tmp = pathlib.Path(tmp)
        run_dir = tmp / "run" / "lcd-dashboard"
        run_dir.mkdir(parents=True)
        fb = tmp / "fb"
        fb.write_bytes(bytes(65536))

        for case in CASES:
            name, v, s = case[:3]
            at = case[3] if len(case) > 3 else None
            (run_dir / "view").write_text(v)
            (run_dir / "state").write_text(s)
            (run_dir / "notify").unlink(missing_ok=True)
            (run_dir / "reader").unlink(missing_ok=True)
            fb.write_bytes(bytes(65536))
            proc = subprocess.run(bwrap_cmd(fb, run_dir, at),
                                  stdout=subprocess.PIPE, stderr=subprocess.PIPE)
            if proc.returncode != 0:
                err = proc.stderr.decode(errors="replace")[:500]
                sys.exit(f"{name}: renderer exited {proc.returncode}\n{err}")
            data = fb.read_bytes()
            if len(data) != 65536 or not any(data):
                sys.exit(f"{name}: bad or blank framebuffer ({len(data)} bytes)")
            to_ppm(data, OUT / f"{name}.ppm")
            rendered[name] = data
            print(f"ok {name}")

        for name, v, s, reader in READER_CASES:
            (run_dir / "view").write_text(v)
            (run_dir / "state").write_text(s)
            (run_dir / "notify").unlink(missing_ok=True)
            if reader is None:
                (run_dir / "reader").unlink(missing_ok=True)
            else:
                (run_dir / "reader").write_text(reader)
            fb.write_bytes(bytes(65536))
            proc = subprocess.run(bwrap_cmd(fb, run_dir),
                                  stdout=subprocess.PIPE, stderr=subprocess.PIPE)
            if proc.returncode != 0:
                err = proc.stderr.decode(errors="replace")[:500]
                sys.exit(f"{name}: renderer exited {proc.returncode}\n{err}")
            data = fb.read_bytes()
            if len(data) != 65536 or not any(data):
                sys.exit(f"{name}: bad or blank framebuffer ({len(data)} bytes)")
            to_ppm(data, OUT / f"{name}.ppm")
            rendered[name] = data
            print(f"ok {name}")

    check_layout_and_states(rendered)
    check_reader(rendered)
    print(f"wrote {len(CASES) + len(READER_CASES)} PPM previews to {OUT}")


if __name__ == "__main__":
    main()
