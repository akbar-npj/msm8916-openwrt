#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-only
#
# Rewrite a candidate/staging firmware.json for promotion to the final release.
#
# A candidate is built with the final logical version in DISTRIB_RELEASE (e.g.
# 25.12.7-r6), but its TEST release tag is v25.12.7-r6a and its sysupgrade URLs
# point at that tag.  Promotion retags the release as v25.12.7-r6 and must
# rewrite those asset URLs, while preserving build_seq/build_label so devices
# on earlier candidates upgrade to the exact promoted bits.
#
# Usage:
#   rewrite-firmware-manifest.py --in SRC --out DST \
#       --from-tag v25.12.7-r6a --to-tag v25.12.7-r6 \
#       --version 25.12.7-r6 [--require-build-seq --build-label r6a]

import argparse
import json
import re
import sys


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--in", dest="src", required=True)
    ap.add_argument("--out", required=True)
    ap.add_argument("--from-tag", required=True)
    ap.add_argument("--to-tag", required=True)
    ap.add_argument("--version", required=True,
                    help="logical final version, e.g. 25.12.7-r6")
    ap.add_argument("--require-build-seq", action="store_true",
                    help="refuse a candidate manifest without build_seq > 0")
    ap.add_argument("--build-label", default="",
                    help="expected candidate build_label when --require-build-seq is set")
    args = ap.parse_args()

    if not re.match(r"^[0-9]+\.[0-9]+\.[0-9]+-r[0-9]+$", args.version):
        sys.exit("error: --version must be a final numbered release, got %r" % args.version)
    if not args.from_tag.startswith("v") or not args.to_tag.startswith("v"):
        sys.exit("error: release tags must start with v")

    try:
        with open(args.src, encoding="utf-8") as fh:
            doc = json.load(fh)
    except (OSError, ValueError) as exc:
        sys.exit("error: cannot read manifest %s: %s" % (args.src, exc))

    if doc.get("release") != args.version:
        sys.exit("error: manifest release %r does not match expected version %r"
                 % (doc.get("release"), args.version))

    build_seq = doc.get("build_seq", 0)
    if not isinstance(build_seq, int) or isinstance(build_seq, bool) or build_seq < 0:
        sys.exit("error: manifest build_seq must be a non-negative integer")
    if args.require_build_seq:
        if build_seq <= 0:
            sys.exit("error: candidate manifest has no positive build_seq")
        got = doc.get("build_label", "")
        if args.build_label and got != args.build_label:
            sys.exit("error: manifest build_label %r does not match expected %r"
                     % (got, args.build_label))

    boards = doc.get("boards")
    if not isinstance(boards, dict) or not boards:
        sys.exit("error: manifest has no boards")

    old_prefix = "/releases/download/%s/" % args.from_tag
    new_prefix = "/releases/download/%s/" % args.to_tag
    rewritten = 0
    for key, entry in boards.items():
        if not isinstance(entry, dict):
            sys.exit("error: board %r entry is not an object" % key)
        if args.require_build_seq:
            bseq = entry.get("build_seq", 0)
            if bseq != build_seq:
                sys.exit("error: board %r build_seq %r disagrees with manifest build_seq %r"
                         % (key, bseq, build_seq))
            blabel = entry.get("build_label", "")
            if blabel != doc.get("build_label", ""):
                sys.exit("error: board %r build_label %r disagrees with manifest build_label %r"
                         % (key, blabel, doc.get("build_label", "")))
        url = entry.get("sysupgrade")
        if not isinstance(url, str) or not url:
            sys.exit("error: board %r has no sysupgrade URL" % key)
        if old_prefix in url:
            url = url.replace(old_prefix, new_prefix, 1)
            rewritten += 1
            entry["sysupgrade"] = url
        if args.from_tag != args.to_tag:
            if old_prefix in url:
                sys.exit("error: board %r still references %s" % (key, args.from_tag))
            # A full candidate build must point at its own release tag.  A
            # carried-forward board from a targeted candidate would point at
            # the old release; refusing avoids publishing a manifest whose
            # board URL we did not migrate.
            if new_prefix not in url:
                sys.exit("error: board %r sysupgrade URL does not reference %s: %s"
                         % (key, args.to_tag, url))

    if args.from_tag != args.to_tag and rewritten == 0:
        sys.exit("error: no board sysupgrade URL referenced %s; nothing was rewritten"
                 % args.from_tag)

    with open(args.out, "w", encoding="utf-8") as fh:
        json.dump(doc, fh, indent=2, sort_keys=True)
        fh.write("\n")

    print("rewrote %d board URL(s): %s -> %s; version %s build_seq %s%s"
          % (rewritten, args.from_tag, args.to_tag, args.version, build_seq,
             (" build_label %s" % doc.get("build_label")) if doc.get("build_label") else ""))


if __name__ == "__main__":
    main()
