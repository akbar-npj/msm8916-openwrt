#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-only
"""Invalidate feed build-reuse entries after a package/kmod hotfix publish.

The release build reuses unchanged feed-only .apk files from the previous
published feed, keyed by source hash in package-sources.json.  A hotfix
replaces one of those packages in the feed without going through a release
build, so if that package belongs to one of the cached build units the next
release must recompile the unit instead of reusing the pre-hotfix .apk.
Removing the affected unit from every manifest (base/exact feeds and the
latest pointer) makes that unambiguous; a missing unit is simply compiled.
"""

import argparse
import glob
import json
import os
import sys


def package_in_files(pkg, files):
    if not isinstance(files, dict):
        return False
    prefix = pkg + "-"
    for rel in files:
        name = os.path.basename(str(rel))
        if name.startswith(prefix) and name.endswith(".apk"):
            return True
    return False


def invalidate_manifest(path, packages):
    try:
        with open(path, "r", encoding="utf-8") as fh:
            doc = json.load(fh)
    except FileNotFoundError:
        return 0
    except Exception as exc:
        print(f"feed-manifest-invalidate: ignoring unreadable {path}: {exc}",
              file=sys.stderr)
        return 0
    if not isinstance(doc, dict) or not isinstance(doc.get("units"), dict):
        print(f"feed-manifest-invalidate: ignoring malformed {path}",
              file=sys.stderr)
        return 0
    removed = []
    for unit, info in list(doc["units"].items()):
        files = info.get("files") if isinstance(info, dict) else None
        if any(package_in_files(pkg, files) for pkg in packages):
            removed.append(unit)
            del doc["units"][unit]
    if not removed:
        return 0
    tmp = path + ".tmp"
    with open(tmp, "w", encoding="utf-8") as fh:
        json.dump(doc, fh, indent=2, sort_keys=True)
        fh.write("\n")
    os.replace(tmp, path)
    print(f"feed-manifest-invalidate: {path}: removed {', '.join(sorted(removed))}")
    return len(removed)


def run(root, packages):
    paths = [os.path.join(root, "ci", "latest-package-sources.json")]
    paths.extend(sorted(glob.glob(os.path.join(root, "releases", "*",
                                               "package-sources.json"))))
    total = 0
    seen = set()
    for path in paths:
        if path in seen:
            continue
        seen.add(path)
        total += invalidate_manifest(path, packages)
    if total == 0:
        print("feed-manifest-invalidate: no matching manifest unit to remove")
    return 0


def self_check():
    import tempfile
    with tempfile.TemporaryDirectory(prefix="feed-manifest-invalidate.") as tmp:
        rel = "releases/25.12.7/packages/aarch64_generic/base"
        os.makedirs(os.path.join(tmp, rel), exist_ok=True)
        os.makedirs(os.path.join(tmp, "ci"), exist_ok=True)
        doc = {
            "schema": 1,
            "feed_root": "releases/25.12.7",
            "units": {
                "cups": {
                    "source_hash": "a" * 64,
                    "files": {
                        rel + "/cups-daemon-2.4.20-r13.apk": "b" * 64,
                        rel + "/cups-libs-2.4.20-r13.apk": "c" * 64,
                    },
                },
                "kmod-amneziawg": {
                    "source_hash": "d" * 64,
                    "files": {
                        "releases/25.12.7/targets/msm89xx/msm8916/packages/kmod-amneziawg-6.12.122.3.1-r1.apk": "e" * 64,
                    },
                },
                "sane-backends": {
                    "source_hash": "f" * 64,
                    "files": {
                        rel + "/sane-backends-1.4.0-r1.apk": "0" * 64,
                    },
                },
            },
        }
        for path in (os.path.join(tmp, "releases/25.12.7/package-sources.json"),
                     os.path.join(tmp, "ci/latest-package-sources.json")):
            os.makedirs(os.path.dirname(path), exist_ok=True)
            with open(path, "w", encoding="utf-8") as fh:
                json.dump(doc, fh)

        run(tmp, ["cups-daemon"])
        for path in (os.path.join(tmp, "releases/25.12.7/package-sources.json"),
                     os.path.join(tmp, "ci/latest-package-sources.json")):
            got = json.load(open(path, encoding="utf-8"))
            if "cups" in got["units"]:
                raise RuntimeError("matching unit was not invalidated")
            if "sane-backends" not in got["units"] or "kmod-amneziawg" not in got["units"]:
                raise RuntimeError("unrelated unit was invalidated")

        run(tmp, ["kmod-amneziawg"])
        got = json.load(open(os.path.join(tmp, "ci/latest-package-sources.json"),
                             encoding="utf-8"))
        if "kmod-amneziawg" in got["units"]:
            raise RuntimeError("kmod unit was not invalidated")

        run(tmp, ["no-such-package"])
        run(tmp, ["cups-daemon"])
    print("feed-manifest-invalidate: self-check passed")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", default="")
    parser.add_argument("--package", action="append", default=[])
    parser.add_argument("--self-check", action="store_true")
    args = parser.parse_args()
    if args.self_check:
        self_check()
        return 0
    if not args.root or not args.package:
        parser.error("--root and at least one --package are required")
    return run(args.root, args.package)


if __name__ == "__main__":
    sys.exit(main())
