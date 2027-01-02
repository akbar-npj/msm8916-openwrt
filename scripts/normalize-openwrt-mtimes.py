#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-only
"""Give OpenWrt source files deterministic content-derived mtimes for CI.

OpenWrt's HOST_STAMP_PREPARED filename hashes source mtimes via find_md5()
(include/depends.mk), and timestamp.pl compares source mtimes with stamp
mtimes.  A fresh git checkout gives every file a new mtime, which makes a
restored build_dir cache rebuild all host tools and the toolchain.

In CI only, set every non-generated source file's mtime to a value derived
from its content hash (and symlink target).  Unchanged files keep the same
stamp names across checkouts, while edited files get a new mtime and thus a
new find_md5 stamp name.  Local builds are never touched by build.sh (it
gates this helper on CI=true) so normal mtime change detection is preserved
for development.
"""

import hashlib
import os
import stat
import sys

# Generated trees live only at the OpenWrt root; nested directories with these
# names (e.g. package files/usr/bin) are source and must be normalised.  Nested
# .git directories are pruned at any depth.
TOP_LEVEL_PRUNE = {".git", "dl", "staging_dir", "build_dir", "bin", "tmp"}
NESTED_PRUNE = {".git"}
SKIP_ROOT_FILES = {".config", ".builder-state", "private-key.pem"}

# 2001-01-01 UTC .. ~2005-01-01 UTC: deterministic and comfortably older
# than any stamp created during a current CI build.
BASE_NS = 978307200 * 1_000_000_000
SPAN_NS = 4 * 365 * 24 * 3600 * 1_000_000_000


def stamp_ns(digest: bytes) -> int:
    return BASE_NS + (int.from_bytes(digest[:8], "big") % SPAN_NS)


def hash_file(path: str) -> bytes:
    h = hashlib.sha256()
    with open(path, "rb") as fh:
        for chunk in iter(lambda: fh.read(1024 * 1024), b""):
            h.update(chunk)
    return h.digest()


def main() -> int:
    if len(sys.argv) != 2:
        print(f"usage: {sys.argv[0]} <openwrt-tree>", file=sys.stderr)
        return 2

    root = os.path.abspath(sys.argv[1])
    if not os.path.isdir(root):
        print(f"normalize-openwrt-mtimes: missing directory: {root}", file=sys.stderr)
        return 1

    dirs = []
    for dirpath, dirnames, filenames in os.walk(root, topdown=True):
        prune = TOP_LEVEL_PRUNE if dirpath == root else NESTED_PRUNE
        dirnames[:] = [d for d in dirnames if d not in prune]
        dirs.append(dirpath)
        for name in filenames:
            path = os.path.join(dirpath, name)
            if dirpath == root and (name in SKIP_ROOT_FILES or name.startswith(".")):
                continue
            try:
                st = os.lstat(path)
                if stat.S_ISLNK(st.st_mode):
                    ns = stamp_ns(hashlib.sha256(os.readlink(path).encode()).digest())
                elif stat.S_ISREG(st.st_mode):
                    ns = stamp_ns(hash_file(path))
                else:
                    continue
                os.utime(path, ns=(ns, ns), follow_symlinks=False)
            except OSError as exc:
                print(
                    f"normalize-openwrt-mtimes: {os.path.relpath(path, root)}: {exc}",
                    file=sys.stderr,
                )
                return 1

    for dirpath in reversed(dirs):
        try:
            os.utime(dirpath, ns=(BASE_NS, BASE_NS))
        except OSError as exc:
            print(
                f"normalize-openwrt-mtimes: {os.path.relpath(dirpath, root)}: {exc}",
                file=sys.stderr,
            )
            return 1

    return 0


if __name__ == "__main__":
    sys.exit(main())
