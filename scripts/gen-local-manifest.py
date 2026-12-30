#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-only
#
# gen-local-manifest.py - emit the local-build checksum record that
# msm89xx/image/flash.sh accepts via --local-manifest.
#
# The record binds one board to the exact files a single local build just
# produced, so an operator flashing local (unpublished) images can use the
# same preflight as a published release without trusting loose files.
# It is only ever consulted when no published sha256sums record is present;
# it is never a fallback for a failed published check.
#
# Format:
#   board=<BOARD_TOKEN>
#   <sha256>  <size>  <basename>
#
# Usage:
#   gen-local-manifest.py --board mf800b-lcd --dir ./build-output \
#       --out ./local-manifest.txt
#   gen-local-manifest.py --board mf800b-lcd file1 file2 --out ./local-manifest.txt

import argparse
import hashlib
import os
import sys


def sha256_of(path):
    h = hashlib.sha256()
    with open(path, "rb") as fh:
        for chunk in iter(lambda: fh.read(65536), b""):
            h.update(chunk)
    return h.hexdigest()


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--board", required=True, help="board token, e.g. mf800b-lcd")
    ap.add_argument("--dir", default=None, metavar="DIR",
                    help="directory whose regular files are hashed "
                         "(mutually exclusive with positional files)")
    ap.add_argument("--out", required=True, help="manifest output path")
    ap.add_argument("files", nargs="*", help="files to hash (default: all in --dir)")
    args = ap.parse_args()

    if args.dir and args.files:
        sys.exit("error: pass --dir or file arguments, not both")
    if args.dir:
        paths = [os.path.join(args.dir, name) for name in sorted(os.listdir(args.dir))]
        paths = [p for p in paths if os.path.isfile(p)]
    else:
        paths = list(args.files)
    if not paths:
        sys.exit("error: no files to record")

    lines = ["board=%s" % args.board]
    for path in paths:
        if not os.path.isfile(path):
            sys.exit("error: not a regular file: %s" % path)
        if os.path.getsize(path) == 0:
            sys.exit("error: refusing to record empty file: %s" % path)
        lines.append("%s  %d  %s" % (sha256_of(path), os.path.getsize(path),
                                     os.path.basename(path)))

    out_dir = os.path.dirname(os.path.abspath(args.out))
    if out_dir and not os.path.isdir(out_dir):
        os.makedirs(out_dir, exist_ok=True)
    with open(args.out, "w") as fh:
        fh.write("\n".join(lines) + "\n")
    sys.stderr.write("wrote %s: %d files for board %s\n"
                     % (args.out, len(paths), args.board))


if __name__ == "__main__":
    main()
