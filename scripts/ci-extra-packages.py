#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-only
"""Build the feed-only packages for a release, reusing unchanged .apk files.

The release build compiles the shared rootfs first.  Packages selected by at
least one board are already built by that step (lcd-dashboard,
luci-app-lcd-dashboard, luci-app-battery and the board's kmod selection), so
this script only compiles the genuinely feed-only packages.

For each build unit it computes a content hash from:
  * the OpenWrt/toolchain input hash,
  * the kernel/target input hash,
  * the unit's own source tree, and
  * the hashes of the build units it depends on.

If the previous feed's manifest has the same hash, its .apk files are copied
from that published feed (and their SHA-256 is verified) instead of compiling
again.  Changed units are rebuilt, then `make package/index` regenerates and
re-signs every feed index from the resulting tree.
"""

import argparse
import hashlib
import json
import os
import shutil
import stat
import subprocess
import sys
import tempfile
import urllib.error
import urllib.parse
import urllib.request

SCHEMA = 1
SOURCE_HASH_VERSION = "extra-package-source-v1"

# Package selections that must be =m in .config for the feed build.  Some are
# already selected by the shared rootfs (and are compile targets there), so
# they are present here only to keep the feed complete if a board profile
# changes; the units below are the only packages this step compiles.
PACKAGE_SELECTIONS = [
    "cups-daemon", "cups-client", "cups-print-server", "ghostscript",
    "km1590mf", "km1590mf-sane", "km1590mf-escl",
    "cups-printer-km1590mf", "sane-frontends",
    "lcd-dashboard", "luci-app-lcd-dashboard", "luci-app-battery",
    "kmod-amneziawg", "amneziawg-tools", "luci-proto-amneziawg",
    "kmod-nft-queue", "kmod-nft-socket", "kmod-nft-tproxy", "kmod-nft-fib",
    "kmod-nfnetlink-queue", "kmod-nf-conntrack-netlink", "kmod-sched-cake",
]

# Ordered so dependencies compile before their dependants.
UNITS = [
    {
        "name": "cups",
        "target": "package/msm8916/cups",
        "source": "packages/cups",
        "depends": [],
    },
    {
        "name": "ghostscript",
        "target": "package/msm8916/ghostscript",
        "source": "packages/ghostscript",
        "depends": ["cups"],
    },
    {
        "name": "cups-print-server",
        "target": "package/msm8916/cups-print-server",
        "source": "packages/cups-print-server",
        "depends": ["cups", "ghostscript"],
    },
    {
        "name": "sane-backends",
        "target": "package/feeds/packages/sane-backends",
        "source": "openwrt/package/feeds/packages/sane-backends",
        "depends": [],
    },
    {
        "name": "km1590mf",
        "target": "package/msm8916/km1590mf",
        "source": "packages/km1590mf",
        "depends": ["cups", "ghostscript", "cups-print-server", "sane-backends"],
    },
    {
        "name": "kmod-amneziawg",
        "target": "package/msm8916/kmod-amneziawg",
        "source": "packages/kmod-amneziawg",
        "depends": [],
    },
    {
        "name": "amneziawg-tools",
        "target": "package/msm8916/amneziawg-tools",
        "source": "packages/amneziawg-tools",
        "depends": ["kmod-amneziawg"],
    },
    {
        "name": "luci-proto-amneziawg",
        "target": "package/msm8916/luci-proto-amneziawg",
        "source": "packages/luci-proto-amneziawg",
        "depends": ["amneziawg-tools"],
    },
]

FEED_PATHS = (
    "packages/aarch64_generic/",
    "targets/msm89xx/msm8916/packages/",
)


def log(msg):
    print(f"extra-packages: {msg}", flush=True)


def sha256_file(path):
    h = hashlib.sha256()
    with open(path, "rb") as fh:
        for chunk in iter(lambda: fh.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def input_tree_hash(root, relative):
    """Hash a source tree by relative path, executable bit and file content."""
    base = os.path.realpath(os.path.join(root, relative))
    if not os.path.exists(base):
        raise RuntimeError(f"extra-packages: source tree missing: {relative}")
    h = hashlib.sha256()
    if os.path.isfile(base):
        entries = [(os.path.basename(base), base)]
    else:
        entries = []
        for dirpath, dirnames, filenames in os.walk(base):
            dirnames[:] = sorted(d for d in dirnames if d != ".git")
            for name in sorted(filenames):
                full = os.path.join(dirpath, name)
                entries.append((os.path.relpath(full, base), full))
    for rel, full in entries:
        st = os.lstat(full)
        h.update(rel.encode("utf-8", "surrogateescape") + b"\0")
        if stat.S_ISLNK(st.st_mode):
            h.update(b"L" + os.readlink(full).encode("utf-8", "surrogateescape"))
        elif stat.S_ISREG(st.st_mode):
            h.update(b"X" if st.st_mode & 0o111 else b"-")
            h.update(sha256_file(full).encode("ascii"))
        else:
            h.update(b"?")
    return h.hexdigest()


def compute_source_hashes(root, toolchain_hash, kernel_hash):
    trees = {}
    for unit in UNITS:
        trees[unit["name"]] = input_tree_hash(root, unit["source"])

    by_name = {u["name"]: u for u in UNITS}
    resolved = {}

    def resolve(name, stack=()):
        if name in resolved:
            return resolved[name]
        if name in stack:
            raise RuntimeError(
                "extra-packages: dependency cycle: " + " -> ".join(stack + (name,))
            )
        unit = by_name[name]
        h = hashlib.sha256()
        h.update(SOURCE_HASH_VERSION.encode("ascii") + b"\0")
        h.update(toolchain_hash.encode("ascii") + b"\0")
        h.update(kernel_hash.encode("ascii") + b"\0")
        h.update(name.encode("ascii") + b"\0")
        h.update(trees[name].encode("ascii") + b"\0")
        for dep in sorted(unit["depends"]):
            h.update(dep.encode("ascii") + b"\0")
            h.update(resolve(dep, stack + (name,)).encode("ascii") + b"\0")
        resolved[name] = h.hexdigest()
        return resolved[name]

    return {u["name"]: resolve(u["name"]) for u in UNITS}


def safe_relpath(path):
    if not isinstance(path, str) or not path:
        return False
    if path.startswith("/") or "\\" in path:
        return False
    parts = path.split("/")
    if any(p in ("", ".", "..") for p in parts):
        return False
    return path.endswith(".apk") and any(path.startswith(p) for p in FEED_PATHS)


def safe_feed_root(feed_root):
    if not isinstance(feed_root, str) or not feed_root:
        return False
    if feed_root.startswith("/") or "\\" in feed_root:
        return False
    parts = feed_root.split("/")
    return all(p not in ("", ".", "..") for p in parts)


def load_previous_manifest(path):
    if not path:
        return None
    try:
        with open(path, "r", encoding="utf-8") as fh:
            doc = json.load(fh)
    except FileNotFoundError:
        return None
    except Exception as exc:
        log(f"ignoring unreadable previous manifest {path}: {exc}")
        return None
    if not isinstance(doc, dict) or doc.get("schema") != SCHEMA:
        log("ignoring previous manifest with unknown schema")
        return None
    if not safe_feed_root(doc.get("feed_root")):
        log("ignoring previous manifest with invalid feed_root")
        return None
    if not isinstance(doc.get("units"), dict):
        log("ignoring previous manifest without units")
        return None
    return doc


def source_reader(prev, prev_feed_dir, pages_base):
    feed_root = prev["feed_root"]

    if prev_feed_dir:
        base = os.path.realpath(prev_feed_dir)
        def read(rel):
            path = os.path.realpath(
                os.path.join(base, feed_root, *rel.split("/"))
            )
            if not path.startswith(base + os.sep):
                raise RuntimeError("previous feed path escapes root")
            return open(path, "rb")
        return read

    if not pages_base:
        raise RuntimeError("no previous feed location (pages_base or prev_feed_dir)")
    root_url = pages_base.rstrip("/") + "/"
    feed_url = urllib.parse.urljoin(
        root_url, urllib.parse.quote(feed_root, safe="/") + "/"
    )
    def read(rel):
        url = urllib.parse.urljoin(
            feed_url, urllib.parse.quote(rel, safe="/")
        )
        last = None
        for _ in range(3):
            try:
                return urllib.request.urlopen(url, timeout=60)
            except urllib.error.HTTPError as exc:
                if exc.code == 404:
                    break
                last = exc
            except Exception as exc:
                last = exc
        raise RuntimeError(f"cannot fetch {url}: {last}")
    return read


def restore_unit(root, unit, files, prev, prev_feed_dir, pages_base):
    """Copy one unchanged unit's .apk files into openwrt/bin, verifying them."""
    if not files or not all(
        safe_relpath(rel) and isinstance(digest, str) and len(digest) == 64
        for rel, digest in files.items()
    ):
        raise RuntimeError("previous manifest entry has invalid files")

    reader = source_reader(prev, prev_feed_dir, pages_base)
    staged = []
    try:
        for rel in sorted(files):
            expected = files[rel]
            dest = os.path.join(root, "openwrt", "bin", *rel.split("/"))
            os.makedirs(os.path.dirname(dest), exist_ok=True)
            fd, tmp = tempfile.mkstemp(
                prefix=".reuse-", suffix=".part", dir=os.path.dirname(dest)
            )
            try:
                h = hashlib.sha256()
                with os.fdopen(fd, "wb") as out:
                    with reader(rel) as src:
                        while True:
                            chunk = src.read(1024 * 1024)
                            if not chunk:
                                break
                            h.update(chunk)
                            out.write(chunk)
                if h.hexdigest() != expected:
                    raise RuntimeError(f"sha256 mismatch for {rel}")
                with open(tmp, "rb") as fh:
                    magic = fh.read(4)
                if magic not in (b"ADBd", b"ADBc"):
                    raise RuntimeError(f"not an apk file: {rel}")
            except Exception:
                try:
                    os.unlink(tmp)
                except OSError:
                    pass
                raise
            staged.append((tmp, dest))
        for tmp, dest in staged:
            os.replace(tmp, dest)
        staged = []
    finally:
        for tmp, _ in staged:
            try:
                os.unlink(tmp)
            except OSError:
                pass
    return sorted(files)


def snapshot_apks(root):
    base = os.path.join(root, "openwrt", "bin")
    snap = {}
    for sub in ("packages", "targets/msm89xx/msm8916/packages"):
        top = os.path.join(base, *sub.split("/"))
        if not os.path.isdir(top):
            continue
        for dirpath, dirnames, filenames in os.walk(top):
            dirnames.sort()
            for name in sorted(filenames):
                if not name.endswith(".apk"):
                    continue
                full = os.path.join(dirpath, name)
                st = os.stat(full)
                rel = os.path.relpath(full, base).replace(os.sep, "/")
                snap[rel] = (st.st_mtime_ns, st.st_size)
    return snap


def prepare_config(root):
    cfg = os.path.join(root, "openwrt", ".config")
    if not os.path.isfile(cfg):
        raise RuntimeError(f"missing {cfg}; shared rootfs build must run first")
    with open(cfg, "r", encoding="utf-8", errors="replace") as fh:
        lines = set(fh.read().splitlines())
    missing = [
        pkg for pkg in PACKAGE_SELECTIONS
        if not any(line.startswith(f"CONFIG_PACKAGE_{pkg}=") for line in lines)
    ]
    if missing:
        with open(cfg, "a", encoding="utf-8") as fh:
            for pkg in missing:
                fh.write(f"CONFIG_PACKAGE_{pkg}=m\n")
    run_make(root, ["defconfig", "V=sc"], jobs=None)


def run_make(root, args, jobs=None):
    cmd = ["make"]
    if jobs is not None:
        cmd.append(f"-j{jobs}")
    cmd.extend(args)
    cwd = os.path.join(root, "openwrt")
    log("+ " + " ".join(cmd))
    env = os.environ.copy()
    env.setdefault("LC_ALL", "C")
    subprocess.run(cmd, cwd=cwd, env=env, check=True)


def write_manifest(path, feed_root, units):
    doc = {
        "schema": SCHEMA,
        "source_hash_version": SOURCE_HASH_VERSION,
        "feed_root": feed_root,
        "units": {
            name: {
                "source_hash": info["source_hash"],
                "files": dict(sorted(info["files"].items())),
            }
            for name, info in sorted(units.items())
        },
    }
    os.makedirs(os.path.dirname(os.path.abspath(path)), exist_ok=True)
    tmp = path + ".tmp"
    with open(tmp, "w", encoding="utf-8") as fh:
        json.dump(doc, fh, indent=2, sort_keys=True)
        fh.write("\n")
    os.replace(tmp, path)


def build(root, args):
    os.umask(0o022)
    prev = load_previous_manifest(args.prev_manifest)
    if prev is None and args.prev_manifest and os.path.exists(args.prev_manifest):
        log("no usable previous manifest; all extra packages will be compiled")
    elif prev is not None:
        log(f"previous manifest: {prev['feed_root']}")

    hashes = compute_source_hashes(root, args.toolchain_hash, args.kernel_hash)
    prepare_config(root)

    jobs = args.jobs
    if not jobs:
        raw_jobs = os.environ.get("BUILD_JOBS", "").strip()
        if raw_jobs:
            if not raw_jobs.isdigit() or int(raw_jobs) <= 0:
                raise RuntimeError(f"BUILD_JOBS must be a positive integer, got {raw_jobs!r}")
            jobs = int(raw_jobs)
        else:
            try:
                ncpu = os.cpu_count() or 1
            except Exception:
                ncpu = 1
            jobs = ncpu + (1 if os.environ.get("CI") == "true" else 0)

    result = {}
    reused = 0
    compiled = 0
    for unit in UNITS:
        name = unit["name"]
        digest = hashes[name]
        prev_unit = None
        if prev is not None:
            raw = prev["units"].get(name)
            if isinstance(raw, dict):
                prev_unit = raw
        if (
            prev_unit is not None
            and prev_unit.get("source_hash") == digest
            and isinstance(prev_unit.get("files"), dict)
            and prev_unit["files"]
        ):
            try:
                files = restore_unit(
                    root,
                    unit,
                    prev_unit["files"],
                    prev,
                    args.prev_feed_dir,
                    args.pages_base,
                )
                result[name] = {"source_hash": digest, "files": {r: prev_unit["files"][r] for r in files}}
                reused += 1
                log(f"reuse {name}: {len(files)} apk(s) from {prev['feed_root']}")
                continue
            except Exception as exc:
                log(f"cannot reuse {name} ({exc}); compiling it")

        log(f"compile {name} ({unit['target']})")
        before = snapshot_apks(root)
        run_make(
            root,
            [f"{unit['target']}/compile", "V=s"],
            jobs=jobs,
        )
        after = snapshot_apks(root)
        changed = [
            rel for rel, meta in sorted(after.items())
            if rel not in before or before[rel] != meta
        ]
        if not changed:
            raise RuntimeError(f"{name}: compile produced no new or updated .apk")
        files = {}
        for rel in changed:
            if not safe_relpath(rel):
                raise RuntimeError(f"{name}: unexpected output path {rel}")
            files[rel] = sha256_file(
                os.path.join(root, "openwrt", "bin", *rel.split("/"))
            )
        result[name] = {"source_hash": digest, "files": files}
        compiled += 1
        log(f"produced {name}: {', '.join(changed)}")

    run_make(root, ["package/index", "V=s"], jobs=None)

    # A later unit's make dependency may rebuild an earlier reused unit (its
    # build stamps were absent after a target-cache miss).  Record the bytes
    # actually staged so the next run's SHA-256 verification matches.
    for name, info in result.items():
        for rel in list(info["files"]):
            path = os.path.join(root, "openwrt", "bin", *rel.split("/"))
            if not os.path.isfile(path):
                raise RuntimeError(f"{name}: expected output disappeared: {rel}")
            info["files"][rel] = sha256_file(path)

    write_manifest(args.manifest_out, args.feed_root, result)
    log(
        f"done: {reused} reused, {compiled} compiled, "
        f"manifest={args.manifest_out}"
    )


def self_check():
    with tempfile.TemporaryDirectory(prefix="extra-packages-self-check.") as tmp:
        root = os.path.join(tmp, "repo")
        for path, content in {
            "packages/cups/Makefile": "cups-v1\n",
            "packages/ghostscript/Makefile": "gs-v1\n",
            "packages/cups-print-server/Makefile": "print-server-v1\n",
            "packages/km1590mf/Makefile": "km-v1\n",
            "packages/kmod-amneziawg/Makefile": "kmod-v1\n",
            "packages/amneziawg-tools/Makefile": "tools-v1\n",
            "packages/luci-proto-amneziawg/Makefile": "luci-v1\n",
            "openwrt/package/feeds/packages/sane-backends/Makefile": "sane-v1\n",
        }.items():
            full = os.path.join(root, *path.split("/"))
            os.makedirs(os.path.dirname(full), exist_ok=True)
            with open(full, "w", encoding="utf-8") as fh:
                fh.write(content)

        h1 = compute_source_hashes(root, "toolchain-a", "kernel-a")
        h2 = compute_source_hashes(root, "toolchain-a", "kernel-a")
        if h1 != h2:
            raise RuntimeError("source hash is not deterministic")
        h3 = compute_source_hashes(root, "toolchain-a", "kernel-b")
        if any(h1[k] == h3[k] for k in h1):
            raise RuntimeError("kernel hash does not invalidate units")

        with open(os.path.join(root, "packages/cups/extra"), "w", encoding="utf-8") as fh:
            fh.write("changed\n")
        h4 = compute_source_hashes(root, "toolchain-a", "kernel-a")
        if h4["cups"] == h1["cups"]:
            raise RuntimeError("source change did not change cups hash")
        for dep in ("ghostscript", "cups-print-server", "km1590mf"):
            if h4[dep] == h1[dep]:
                raise RuntimeError(f"dependency change did not propagate to {dep}")
        if h4["sane-backends"] != h1["sane-backends"]:
            raise RuntimeError("unrelated unit hash changed")

        # Reuse path: a matching hash copies and verifies a file, and a
        # tampered file is rejected.
        rel = "packages/aarch64_generic/base/cups-daemon-1.0-r1.apk"
        feed = os.path.join(tmp, "feed")
        feed_root = "releases/25.12.7-r5"
        src = os.path.join(feed, *feed_root.split("/"), *rel.split("/"))
        os.makedirs(os.path.dirname(src), exist_ok=True)
        payload = b"ADBd" + b"fake-apk"
        with open(src, "wb") as fh:
            fh.write(payload)
        digest = hashlib.sha256(payload).hexdigest()
        manifest = {
            "schema": SCHEMA,
            "feed_root": feed_root,
            "units": {},
        }
        unit = UNITS[0]
        restored = restore_unit(root, unit, {rel: digest}, manifest, feed, None)
        if restored != [rel]:
            raise RuntimeError("restore_unit returned wrong files")
        dest = os.path.join(root, "openwrt", "bin", *rel.split("/"))
        if open(dest, "rb").read() != payload:
            raise RuntimeError("restore_unit copied wrong bytes")

        bad = os.path.join(root, "openwrt", "bin", *rel.split("/"))
        os.unlink(bad)
        try:
            restore_unit(root, unit, {rel: "0" * 64}, manifest, feed, None)
        except RuntimeError:
            pass
        else:
            raise RuntimeError("restore_unit accepted wrong sha256")

        if safe_relpath("../etc/passwd") or safe_relpath("packages/x/../../y.apk"):
            raise RuntimeError("safe_relpath accepted path traversal")

        # End-to-end reuse/compile flow with a stub make.
        shutil.rmtree(root)
        os.makedirs(os.path.join(root, "openwrt"), exist_ok=True)
        with open(os.path.join(root, "openwrt", ".config"), "w", encoding="utf-8") as fh:
            fh.write("# test config\n")
        for unit in UNITS:
            source = os.path.join(root, *unit["source"].split("/"))
            if unit["source"].startswith("openwrt/"):
                # Alias the prepared-tree feed source to its repo fixture.
                real = os.path.join(tmp, "feedsrc", unit["name"])
                os.makedirs(real, exist_ok=True)
                with open(os.path.join(real, "Makefile"), "w", encoding="utf-8") as fh:
                    fh.write("sane-v1\n")
                os.makedirs(os.path.dirname(source), exist_ok=True)
                os.symlink(real, source)
            else:
                os.makedirs(source, exist_ok=True)
                with open(os.path.join(source, "Makefile"), "w", encoding="utf-8") as fh:
                    fh.write(unit["name"] + "-v1\n")

        stubbin = os.path.join(tmp, "bin")
        os.makedirs(stubbin, exist_ok=True)
        stub = os.path.join(stubbin, "make")
        with open(stub, "w", encoding="utf-8") as fh:
            fh.write(
                "#!/usr/bin/env python3\n"
                "import os, pathlib, sys\n"
                "args = sys.argv[1:]\n"
                "if 'defconfig' in args or 'package/index' in args:\n"
                "    raise SystemExit(0)\n"
                "for arg in args:\n"
                "    if not arg.endswith('/compile'):\n"
                "        continue\n"
                "    target = arg[:-len('/compile')]\n"
                "    pathlib.Path('make-calls').open('a').write(target + '\\n')\n"
                "    name = target.rsplit('/', 1)[-1]\n"
                "    if name == 'kmod-amneziawg':\n"
                "        path = pathlib.Path('bin/targets/msm89xx/msm8916/packages') / (name + '-6.12.1-r1.apk')\n"
                "    else:\n"
                "        path = pathlib.Path('bin/packages/aarch64_generic/base') / (name + '-1.0-r1.apk')\n"
                "    path.parent.mkdir(parents=True, exist_ok=True)\n"
                "    path.write_bytes(b'ADBd' + target.encode() + os.urandom(8))\n"
                "    break\n"
                "else:\n"
                "    raise SystemExit('unexpected make args: ' + ' '.join(args))\n"
            )
        os.chmod(stub, 0o755)
        old_path = os.environ.get("PATH", "")
        old_ci = os.environ.get("CI")
        os.environ["PATH"] = stubbin + os.pathsep + old_path
        os.environ.pop("CI", None)
        try:
            def run_stub(prev, prev_feed_dir, manifest):
                args = argparse.Namespace(
                    root=root,
                    prev_manifest=prev,
                    prev_feed_dir=prev_feed_dir,
                    pages_base="",
                    feed_root="releases/selfcheck",
                    manifest_out=manifest,
                    toolchain_hash="toolchain-selfcheck",
                    kernel_hash="kernel-selfcheck",
                    jobs=2,
                )
                build(root, args)

            calls = os.path.join(root, "openwrt", "make-calls")
            first = os.path.join(tmp, "manifest-1.json")
            run_stub(os.path.join(tmp, "missing.json"), "", first)
            if not os.path.exists(first):
                raise RuntimeError("build did not write manifest")
            made = open(calls, encoding="utf-8").read().splitlines()
            if len(made) != len(UNITS):
                raise RuntimeError(f"first build compiled {len(made)} units")

            feeddir = os.path.join(tmp, "gh-pages")
            shutil.copytree(
                os.path.join(root, "openwrt", "bin"),
                os.path.join(feeddir, "releases", "selfcheck"),
            )
            shutil.rmtree(os.path.join(root, "openwrt", "bin"))
            os.unlink(calls)

            second = os.path.join(tmp, "manifest-2.json")
            run_stub(first, feeddir, second)
            if os.path.exists(calls):
                raise RuntimeError("second build compiled despite matching hashes")
            doc1 = json.load(open(first, encoding="utf-8"))
            doc2 = json.load(open(second, encoding="utf-8"))
            if doc1["units"] != doc2["units"]:
                raise RuntimeError("reuse manifest differs from compiled manifest")

            with open(os.path.join(root, "packages", "cups", "Makefile"), "a", encoding="utf-8") as fh:
                fh.write("changed\n")
            third = os.path.join(tmp, "manifest-3.json")
            run_stub(second, feeddir, third)
            made = set(open(calls, encoding="utf-8").read().splitlines())
            want = {
                "package/msm8916/cups",
                "package/msm8916/ghostscript",
                "package/msm8916/cups-print-server",
                "package/msm8916/km1590mf",
            }
            if made != want:
                raise RuntimeError(f"changed dependency rebuild set was {sorted(made)}")
        finally:
            os.environ["PATH"] = old_path
            if old_ci is None:
                os.environ.pop("CI", None)
            else:
                os.environ["CI"] = old_ci

    print("ci-extra-packages: self-check passed")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", default="/repo")
    parser.add_argument("--prev-manifest", default="")
    parser.add_argument("--prev-feed-dir", default="")
    parser.add_argument("--pages-base", default="")
    parser.add_argument("--feed-root", default="")
    parser.add_argument("--manifest-out", default="")
    parser.add_argument("--toolchain-hash", default=os.environ.get("TOOLCHAIN_HASH", ""))
    parser.add_argument("--kernel-hash", default=os.environ.get("KERNEL_HASH", ""))
    parser.add_argument("--jobs", type=int, default=0)
    parser.add_argument("--self-check", action="store_true")
    args = parser.parse_args()

    if args.self_check:
        self_check()
        return 0

    for name in ("feed_root", "manifest_out", "toolchain_hash", "kernel_hash"):
        if not getattr(args, name):
            parser.error(f"--{name.replace('_', '-')} is required")
    if not safe_feed_root(args.feed_root):
        parser.error("--feed-root must be a safe relative path like releases/25.12.7")
    build(args.root, args)
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except subprocess.CalledProcessError as exc:
        print(f"extra-packages: command failed with status {exc.returncode}",
              file=sys.stderr)
        sys.exit(exc.returncode)
    except Exception as exc:
        print(f"extra-packages: error: {exc}", file=sys.stderr)
        sys.exit(1)
