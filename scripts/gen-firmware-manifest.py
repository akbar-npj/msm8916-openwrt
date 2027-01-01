#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-only
#
# gen-firmware-manifest.py - emit firmware.json for the release pipeline.
#
# Reads the device->supported_devices mapping straight from the image Makefile
# (the same source of truth the build uses), finds each board's built
# sysupgrade image, computes its sha256, and writes a manifest that the
# firmware-upgrade script on the device can consume.
#
# The manifest itself is published to GitHub Pages, but the sysupgrade
# images are NOT copied there by the CI (only packages + the manifest are).
# So the per-board `sysupgrade` URL must point at the GitHub *Release asset*
# download URL, not the Pages path.  Pass --release-base for that; if omitted
# it falls back to the Pages path (which would 404 on the image).
#
# --merge carries forward the entries of boards that were NOT rebuilt in this
# run.  Without it a single-board fix release would overwrite the shared
# manifest with a one-entry file and every other device would silently lose
# its update entry.

import argparse
import hashlib
import json
import os
import re
import sys


def parse_devices(mk_path):
    """Return [(device_name, [supported_devices]), ...] from the image Makefile."""
    devices = []
    cur = None
    cur_devs = None
    with open(mk_path) as fh:
        for line in fh:
            m = re.match(r"\s*define\s+Device/(\S+)", line)
            if m:
                if cur is not None:
                    devices.append((cur, cur_devs or []))
                cur = m.group(1)
                cur_devs = None
                continue
            if cur is not None:
                m2 = re.match(r"\s*SUPPORTED_DEVICES\s*:=\s*(.+)", line)
                if m2:
                    # SUPPORTED_DEVICES is a whitespace-separated list; each
                    # entry is a full board name that may itself contain a
                    # comma (e.g. "mifib-v12,generic"), so split on spaces only.
                    cur_devs = [
                        d for d in m2.group(1).split() if d
                    ]
    if cur is not None:
        devices.append((cur, cur_devs or []))
    return devices


def find_sysupgrade(bin_dir, device):
    """Locate the squashfs-sysupgrade.bin for a device; return path or None."""
    suffix = "-%s-squashfs-sysupgrade.bin" % device
    matches = []
    for root, _dirs, files in os.walk(bin_dir):
        for name in files:
            if name.endswith(suffix):
                matches.append(os.path.join(root, name))
    if not matches:
        return None
    matches.sort(key=lambda p: 0 if ("-%s-squashfs" % device) in os.path.basename(p) else 1)
    return matches[0]


def sha256_of(path):
    h = hashlib.sha256()
    with open(path, "rb") as fh:
        for chunk in iter(lambda: fh.read(65536), b""):
            h.update(chunk)
    return h.hexdigest()


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--mk", required=True, help="path to msm8916.mk")
    ap.add_argument("--bin-dir", required=True, help="OpenWrt target bin dir")
    ap.add_argument("--version", required=True, help="full version, e.g. 25.12.6-r2")
    ap.add_argument("--build-seq", type=int, default=0,
                    help="monotonic build sequence for this release version "
                         "(0 for a normal numbered build, 1.. for candidate builds)")
    ap.add_argument("--build-label", default="",
                    help="candidate build label, e.g. r6d (empty for a normal release)")
    ap.add_argument("--pages-base", required=True,
                    help="GitHub Pages base URL, no trailing slash")
    ap.add_argument("--release-base", default=None,
                    help="Base URL for the actual sysupgrade image download, e.g. "
                         "https://github.com/owner/repo/releases/download/v1.2.3. "
                         "Defaults to <pages-base>/releases/<base>/targets/msm89xx/msm8916 "
                         "if omitted; prefer the release-asset URL because the CI does "
                         "not publish the .bin images to GitHub Pages.")
    ap.add_argument("--out", required=True, help="output firmware.json path")
    ap.add_argument("--merge", default=None, metavar="PATH",
                    help="existing firmware.json to merge into: boards that are "
                         "not rebuilt in this run keep their previous entry, so a "
                         "targeted single-board release does not erase the others")
    ap.add_argument("--min-version", default=None,
                    help="minimum supported version (refuses auto-upgrade below)")
    ap.add_argument("--notes", default="", help="optional global notes string")
    ap.add_argument("--device-notes", action="append", default=[], metavar="DEVICE=TEXT",
                    help="per-device notes override (repeatable), e.g. "
                         "--device-notes 'generic-mf601stc-v02=experimental warning'")
    args = ap.parse_args()

    if not re.match(r"^[0-9]+\.[0-9]+\.[0-9]+-r[0-9]+$", args.version):
        sys.exit("error: --version must be a final release version like 25.12.7-r6, got %r"
                 % args.version)
    if args.build_seq < 0:
        sys.exit("error: --build-seq must be zero or a positive integer")
    if args.build_label and not re.match(r"^[A-Za-z0-9][A-Za-z0-9._-]*$", args.build_label):
        sys.exit("error: invalid --build-label %r" % args.build_label)

    device_notes = {}
    for spec in args.device_notes:
        if "=" not in spec:
            sys.exit("error: --device-notes must be DEVICE=TEXT, got %r" % spec)
        dev, text = spec.split("=", 1)
        device_notes[dev] = text

    base = re.split(r"-r\d+$", args.version)[0]

    devices = parse_devices(args.mk)
    if not devices:
        sys.exit("error: no devices parsed from %s" % args.mk)

    base_url = "%s/releases/%s/targets/msm89xx/msm8916" % (args.pages_base, base)

    boards = {}
    if args.merge and os.path.isfile(args.merge):
        try:
            with open(args.merge) as fh:
                prev = json.load(fh)
            boards = dict(prev.get("boards") or {})
            sys.stderr.write("merging into %s: %d existing board keys carried forward\n"
                             % (args.merge, len(boards)))
        except (ValueError, OSError) as exc:
            sys.stderr.write("warning: cannot read %s (%s); generating a fresh manifest\n"
                             % (args.merge, exc))
            boards = {}

    missing = []
    built = set()
    for device, supported in devices:
        img = find_sysupgrade(args.bin_dir, device)
        if img is None:
            missing.append(device)
            sys.stderr.write("warning: no sysupgrade image for device %s\n" % device)
            continue
        fname = os.path.basename(img)
        url = "%s/%s" % (args.release_base or base_url, fname)
        sha = sha256_of(img)
        size = os.path.getsize(img)
        entry = {
            "version": args.version,
            "build_seq": args.build_seq,
            "sysupgrade": url,
            "sha256": sha,
            "size": size,
            "min_version": args.min_version or "",
            "notes": device_notes.get(device, args.notes),
        }
        if args.build_label:
            entry["build_label"] = args.build_label
        if not supported:
            sys.stderr.write("warning: device %s has no SUPPORTED_DEVICES, skipping\n" % device)
            missing.append(device)
            continue
        for sd in supported:
            boards[sd] = dict(entry)
            built.add(sd)

    manifest = {
        "manifest_version": 1,
        "release": args.version,
        "build_seq": args.build_seq,
        "base_url": base_url,
        "boards": boards,
    }
    if args.build_label:
        manifest["build_label"] = args.build_label

    out_dir = os.path.dirname(os.path.abspath(args.out))
    if out_dir and not os.path.isdir(out_dir):
        os.makedirs(out_dir, exist_ok=True)
    with open(args.out, "w") as fh:
        json.dump(manifest, fh, indent=2, sort_keys=True)
        fh.write("\n")

    n_boards = len(boards)
    sys.stderr.write(
        "wrote %s: %d board keys (%d rebuilt now, %d carried forward) from %d devices (%d without images)\n"
        % (args.out, n_boards, len(built), n_boards - len(built), len(devices), len(missing))
    )
    if not boards:
        sys.exit("error: manifest has zero boards; aborting")


if __name__ == "__main__":
    main()
