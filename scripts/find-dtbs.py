#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-only
"""Find every device tree blob in a Qualcomm boot image.

An MSM8916 boot image does not carry one DTB: it carries a table of
them, one per board variant, and the bootloader (aboot) picks the one
matching the hardware at boot.  Taking the first DTB found -- as a
naive scan does -- yields whatever board happens to be first in the
table (usually the generic CDP), not the board the unit actually is.

    scripts/find-dtbs.py boot.img [--outdir DIR]

Prints one line per DTB with the root model/compatible and the
gpio-leds / gpio-keys / battery / display nodes collect() finds in it,
and writes each blob to DIR/dtb-N.dtb when --outdir is given.
"""

import argparse
import importlib.util
import os
import struct
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
_spec = importlib.util.spec_from_file_location(
    "new_board", os.path.join(HERE, "new-board.py"))
_new_board = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(_new_board)
Fdt = _new_board.Fdt
collect = _new_board.collect

DTB_MAGIC = b"\xd0\x0d\xfe\xed"
DTBO_MAGIC = b"\xd0\xc0\xed\x0d"


def find_magic(data, magic):
    offs = []
    pos = 0
    while True:
        i = data.find(magic, pos)
        if i < 0:
            return offs
        offs.append(i)
        pos = i + 1


def main():
    ap = argparse.ArgumentParser(description=__doc__,
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("boot", help="boot partition image")
    ap.add_argument("--outdir", help="directory to write the extracted .dtb files into")
    args = ap.parse_args()

    with open(args.boot, "rb") as fh:
        data = fh.read()
    print("%s: %d bytes" % (args.boot, len(data)))

    dtbos = find_magic(data, DTBO_MAGIC)
    if dtbos:
        print("DTBO headers at %s" % ", ".join(hex(o) for o in dtbos))

    offs = find_magic(data, DTB_MAGIC)
    print("%d DTB(s)" % len(offs))
    if args.outdir:
        os.makedirs(args.outdir, exist_ok=True)

    for idx, off in enumerate(offs):
        if off + 8 > len(data):
            print("%d: truncated header at %s" % (idx, hex(off)))
            continue
        total = struct.unpack_from(">I", data, off + 4)[0]
        blob = data[off:off + total]
        path = None
        if args.outdir:
            path = os.path.join(args.outdir, "dtb-%d.dtb" % idx)
            with open(path, "wb") as fh:
                fh.write(blob)
        try:
            import tempfile
            with tempfile.NamedTemporaryFile(suffix=".dtb", delete=False) as tmp:
                tmp.write(blob)
                tmp_path = tmp.name
            try:
                fdt = Fdt(tmp_path)
            finally:
                os.unlink(tmp_path)
            info = collect(fdt)
        except SystemExit as e:
            print("%d: %s  unparseable: %s" % (idx, hex(off), e))
            continue
        print("%d: %s  model=%r" % (idx, hex(off), info["model"]))
        print("    compatible: %s" % ", ".join(info["compat"]))
        print("    leds: %d  %s" % (len(info["leds"]),
                                   ", ".join("%s(gpio%d)" % (l["label"], l["pin"])
                                             for l in info["leds"])))
        print("    keys: %d  %s" % (len(info["keys"]),
                                   ", ".join("%s(gpio%d,code %s)" % (k["label"], k["pin"], k["code"])
                                             for k in info["keys"])))
        print("    battery: %s  display nodes: %d%s"
              % ("yes" if info["battery"] else "no", len(info["display"]),
                 "  wrote %s" % path if path else ""))


if __name__ == "__main__":
    main()
