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


def view(iset, extra="", tiles=None, bottom=None):
    if tiles is None:
        tiles = "tile1=sim\ntile2=wifi\ntile3=traffic\ntile4=battery\n"
    if bottom is None:
        bottom = "bottom1=none\nbottom2=none\n"
    return (
        "rotation=0\ncolour_order=rgb\n"
        f"icon_set={iset}\nlang=en\n"
        "top_left=signal\ntop_right=operator\n" + tiles +
        bottom + extra
    )


def state(sim="present", clients="3", rx="1", tx="1", bat="85", chg="0",
          sms="0", missed="0", call="0", wifi_mode="AP", wifi_error="0",
          extra=""):
    return (
        "operator=TEST\nsignal=4\n"
        f"sim={sim}\nwifi_mode={wifi_mode}\nwifi_error={wifi_error}\nclients={clients}\n"
        f"rx_active={rx}\ntx_active={tx}\n"
        f"battery={bat}\ncharging={chg}\n"
        f"sms_unread={sms}\nmissed_calls={missed}\ncall_active={call}\n" + extra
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
    sms="2", missed="1", call="0",
    extra=("vpn=on\ncpu_temp=47\nssid=SSID-TEST\nkey=KEY-TEST\n"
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

CASES = [
    ("01-modern", view("modern"), state()),
    ("02-sim-absent", view("modern"),
     state(sim="absent", clients="0", rx="0", tx="0", bat="15", sms="2", missed="1")),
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
    ("12-missed-call", view("modern", tiles=AUX_TILES), state(missed="3")),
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
    ("25-hidden-missed", view("modern"), state(missed="2")),
    ("26-hidden-both", view("modern"), state(sms="2", missed="2", call="1")),
    ("27-sms-shown", view("modern", tiles=SMS_TILES), state(sms="2")),
    ("28-both-shown", view("modern", tiles=AUX_TILES),
     state(sms="2", missed="2", call="1")),
    ("29-sms-shown-call-hidden", view("modern", tiles=SMS_TILES),
     state(sms="2", missed="2")),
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


def check_layout_and_states(rendered):
    modern = rendered["01-modern"]
    classic = rendered["04-classic"]
    if pixel(modern, 10, 35) != 0x101010 or pixel(modern, 10, 38) != 0x3fb34f:
        sys.exit("modern SIM icon is not at the expected row")
    if pixel(classic, 10, 35) != 0x3fb34f:
        sys.exit("classic SIM icon did not keep its original row")

    classic_aux = rendered["08-classic-aux"]
    modern_aux = rendered["09-modern-aux"]
    if pixel(classic_aux, 10, 30) != 0xc62828:
        sys.exit("classic VPN icon did not keep its original row")
    if pixel(modern_aux, 10, 30) != 0x3fb34f or pixel(modern_aux, 10, 37) != 0xc62828:
        sys.exit("modern VPN icon is not at the expected row")
    if pixel(modern_aux, 13, 45) != 0xc62828 or pixel(modern_aux, 15, 45) != 0x101010:
        sys.exit("modern VPN lock is not inside the shield")
    if topmost_non_bg(classic_aux, 32, 63) != 40:
        sys.exit("classic CPU temperature text did not keep its original row")
    if topmost_non_bg(modern_aux, 32, 63) != 43:
        sys.exit("modern CPU temperature text is not at the expected row")

    charging = rendered["03-charging-rx"]
    if pixel(charging, 111, 42) != 0xffffff:
        sys.exit("charging bolt is not drawn inside the battery")

    active = rendered["01-modern"]
    idle = rendered["02-sim-absent"]
    error = rendered["10-wifi-error"]
    if pixel(active, 37, 38) != 0x3fb34f or pixel(idle, 37, 38) != 0x1e6fe0:
        sys.exit("connected or idle Wi-Fi icon has the wrong colour")
    if pixel(error, 37, 38) != 0xc62828:
        sys.exit("Wi-Fi error icon is not red")
    if pixel(active, 40, 43) != 0x3fb34f or pixel(idle, 40, 43) != 0x101010:
        sys.exit("Wi-Fi connected and idle faces do not match")
    if pixel(error, 41, 43) != 0xc62828 or pixel(error, 40, 44) != 0xc62828:
        sys.exit("Wi-Fi error face is not a frown")
    if pixel(error, 52, 42) != 0xc62828 or pixel(error, 53, 49) != 0xc62828:
        sys.exit("Wi-Fi error phone slash is missing or damaged the outline")
    if pixel(idle, 53, 42) != 0x101010 or pixel(idle, 53, 49) != 0x101010:
        sys.exit("idle phone has an error mark")

    plain = rendered["09-modern-aux"]
    sms_active = rendered["11-sms-arrived"]
    call_active = rendered["12-missed-call"]
    if pixel(plain, 72, 42) != 0x1e6fe0 or pixel(plain, 79, 36) != 0x101010:
        sys.exit("inactive SMS mail is not a plain blue envelope")
    if pixel(sms_active, 72, 42) != 0x3fb34f or pixel(sms_active, 79, 36) != 0x3fb34f:
        sys.exit("arrived SMS icon is not a green envelope with arrow")
    if pixel(sms_active, 105, 41) != 0x1e6fe0:
        sys.exit("SMS state changed the inactive missed-call colour")
    if pixel(plain, 105, 41) != 0x1e6fe0 or pixel(plain, 111, 35) != 0x101010:
        sys.exit("inactive missed-call icon is not a plain blue handset")
    if pixel(call_active, 105, 41) != 0x3fb34f or pixel(call_active, 111, 35) != 0x3fb34f:
        sys.exit("missed-call icon is not a green handset with arrow")
    if pixel(call_active, 72, 42) != 0x1e6fe0 or pixel(call_active, 79, 36) != 0x101010:
        sys.exit("missed-call state changed the inactive SMS colour")

    active = rendered["01-modern"]
    idle = rendered["07-traffic-idle"]
    for label, x0, x1 in (("up", 80, 89), ("down", 70, 79)):
        a = mask(active, x0, x1, 37, 50)
        i = mask(idle, x0, x1, 37, 50)
        if not i < a:
            sys.exit(f"modern {label} arrow does not gain weight when active")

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

    def no_badge(name):
        data = rendered[name]
        for y in range(2, 11):
            for x in range(112, 125):
                if pixel(data, x, y) != 0x3fb34f:
                    sys.exit(f"{name}: unexpected alert marker at {x},{y}")

    def check_sms_badge(name):
        data = rendered[name]
        if (pixel(data, 118, 2) != 0xffffff or pixel(data, 118, 3) != 0xffffff
                or pixel(data, 124, 2) != 0xffffff):
            sys.exit(f"{name}: hidden SMS envelope marker is missing")
        if pixel(data, 118, 5) != 0x3fb34f or pixel(data, 118, 8) != 0xffffff:
            sys.exit(f"{name}: hidden SMS marker does not match the envelope shape")

    def check_call_badge(name):
        data = rendered[name]
        if (pixel(data, 118, 5) != 0xffffff or pixel(data, 112, 2) != 0xffffff
                or pixel(data, 120, 2) != 0xffffff):
            sys.exit(f"{name}: hidden call marker is missing")
        if (pixel(data, 118, 2) != 0x3fb34f or pixel(data, 124, 2) != 0x3fb34f
                or pixel(data, 118, 8) != 0x3fb34f):
            sys.exit(f"{name}: hidden call marker does not match the handset shape")

    no_badge("01-modern")
    check_sms_badge("23-hidden-sms")
    check_call_badge("24-hidden-call")
    check_call_badge("25-hidden-missed")
    check_call_badge("26-hidden-both")
    no_badge("27-sms-shown")
    no_badge("28-both-shown")
    check_call_badge("29-sms-shown-call-hidden")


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

    check_layout_and_states(rendered)
    print(f"wrote {len(CASES)} PPM previews to {OUT}")


if __name__ == "__main__":
    main()
