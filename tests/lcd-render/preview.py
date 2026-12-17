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
import subprocess
import sys
import tempfile

ROOT = pathlib.Path(os.environ.get("ROOT", pathlib.Path(__file__).resolve().parents[2]))
BIN = os.environ.get("BIN")
if not BIN:
    sys.exit("BIN must point to the shim-wrapped renderer binary")
OUT = pathlib.Path(os.environ.get("PREVIEW_OUT", pathlib.Path(__file__).resolve().parent / "out"))
OUT.mkdir(parents=True, exist_ok=True)


def view(iset, extra=""):
    return (
        "rotation=0\ncolour_order=rgb\n"
        f"icon_set={iset}\nlang=en\n"
        "top_left=signal\ntop_right=operator\n"
        "tile1=sim\ntile2=wifi\ntile3=traffic\ntile4=battery\n"
        "bottom1=none\nbottom2=none\n" + extra
    )


def state(sim="present", clients="3", rx="1", tx="1", bat="85", chg="0",
          sms="0", missed="0", call="0", extra=""):
    return (
        "operator=TEST\nsignal=4\n"
        f"sim={sim}\nclients={clients}\n"
        f"rx_active={rx}\ntx_active={tx}\n"
        f"battery={bat}\ncharging={chg}\n"
        f"sms_unread={sms}\nmissed_calls={missed}\ncall_active={call}\n" + extra
    )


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
]


def bwrap_cmd(fb, run_dir):
    return [
        "bwrap", "--die-with-parent",
        "--ro-bind", "/", "/",
        "--dev", "/dev",
        "--bind", str(fb), "/dev/fb0",
        "--tmpfs", "/run",
        "--ro-bind", str(run_dir), "/run/lcd-dashboard",
        BIN,
    ]


def to_ppm(data, path):
    ppm = bytearray(b"P6\n128 128\n255\n")
    for i in range(0, len(data), 4):
        b, g, r, _a = data[i:i + 4]
        ppm.extend((r, g, b))
    path.write_bytes(ppm)


def main():
    with tempfile.TemporaryDirectory(prefix="lcd-render-") as tmp:
        tmp = pathlib.Path(tmp)
        run_dir = tmp / "run" / "lcd-dashboard"
        run_dir.mkdir(parents=True)
        fb = tmp / "fb"
        fb.write_bytes(bytes(65536))

        for name, v, s in CASES:
            (run_dir / "view").write_text(v)
            (run_dir / "state").write_text(s)
            (run_dir / "notify").unlink(missing_ok=True)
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
            print(f"ok {name}")

    print(f"wrote {len(CASES)} PPM previews to {OUT}")


if __name__ == "__main__":
    main()
