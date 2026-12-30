#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-only
"""Scaffold board support from a stock/vendor device tree.

The OpenWrt tree already carries every dtsi a board needs.  What a new board
is missing is its *board DTS* (LEDs, buttons, battery, SIM switch lines) and
the five places that register it.  This tool reads the vendor DTB, reports
what it can map, and writes the board DTS plus the plumbing.

    scripts/new-board.py --dtb stock.dtb --inspect
    scripts/new-board.py --dtb stock.dtb --name jz02 --reference uf02

Nothing is written without --write, and every mapping it cannot make with
confidence is left as a TODO in the generated DTS instead of being guessed.

Run from the repository root.  Needs dtc, and only for a .dts input (a .dtb is
parsed in-process).
"""

import argparse
import json
import os
import re
import shutil
import struct
import subprocess
import sys
import time
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

LED_FUNCTIONS = [
    (r"wlan|wifi", "LED_FUNCTION_WLAN"),
    (r"4g|lte|wwan|\bwan\b|signal|net", "LED_FUNCTION_WAN"),
    (r"\bbat|charg|chg", "LED_FUNCTION_CHARGING"),
    (r"power|pwr", "LED_FUNCTION_POWER"),
]

# Vendor gpio-leds nodes double as GPIO outputs on these boards: a SIM switch
# or an enable line is exposed as an LED so Android userspace can write
# /sys/class/leds/<label>/brightness.  Keep the stock label, make it a plain
# output, and do not pretend it is an indicator.
GPIO_LINE = re.compile(r"sim|_en$|_en\d", re.I)

LED_COLORS = [
    (r"red", "LED_COLOR_ID_RED"),
    (r"green", "LED_COLOR_ID_GREEN"),
    (r"blue", "LED_COLOR_ID_BLUE"),
    (r"white", "LED_COLOR_ID_WHITE"),
    (r"amber|yellow|orange", "LED_COLOR_ID_AMBER"),
]

KEYS = {
    116: "KEY_POWER",
    114: "KEY_VOLUMEDOWN",
    115: "KEY_VOLUMEUP",
    0x198: "KEY_RESTART",
    0x211: "KEY_WPS_BUTTON",
}


def die(msg):
    sys.stderr.write("new-board: %s\n" % msg)
    sys.exit(1)


def sh(cmd, check=True):
    p = subprocess.run(cmd, capture_output=True, text=True)
    if check and p.returncode != 0:
        die("%s failed: %s" % (" ".join(cmd), p.stderr.strip()))
    return p


def adb_cmd(args, serial=None, check=True, capture=True, timeout=None):
    cmd = ["adb"]
    if serial:
        cmd += ["-s", serial]
    cmd += args
    try:
        p = subprocess.run(cmd, capture_output=bool(capture),
                           text=bool(capture), timeout=timeout)
    except subprocess.TimeoutExpired:
        if check:
            die("%s timed out after %ss" % (" ".join(cmd), timeout))
        return subprocess.CompletedProcess(cmd, 1, stdout="",
                                           stderr="timed out")
    if check and p.returncode != 0:
        die("%s failed: %s" % (" ".join(cmd), (p.stderr or "").strip()))
    return p


def adb_wait(serial, timeout=30):
    """wait-for-device, but bounded: the bare adb call blocks forever if
    the device is in EDL mode, rebooting, or unplugged."""
    return adb_cmd(["wait-for-device"], serial=serial, check=False,
                   timeout=timeout).returncode == 0


def adb_shell(serial, *args, check=True):
    """adb shell <args...>, returning stdout."""
    p = adb_cmd(["shell"] + list(args), serial=serial, check=check)
    return p.stdout


def read_gpt_tot_sectors_live(serial):
    """GPT_TOT_SECTORS from a booted device: /sys/block/mmcblk0/size."""
    adb_wait(serial)
    out = adb_shell(serial, "cat", "/sys/block/mmcblk0/size", check=False)
    try:
        return int(out.strip())
    except ValueError:
        return None


def edl_run(serial, argv):
    """Run an edl command against a device rebooted into EDL (9008) mode.

    The device is rebooted with `adb reboot edl`, polled for until it
    enumerates as 05c6:9008, then reset back to normal afterwards
    (even on failure).  If it never enumerates, the command is not run
    and a failed result is returned instead of hanging.
    """
    if not adb_wait(serial, timeout=10):
        return subprocess.CompletedProcess(
            ["edl"] + argv, 1, stdout="",
            stderr="device not available over ADB")
    adb_cmd(["reboot", "edl"], serial=serial, check=False)
    deadline = time.time() + 30
    while time.time() < deadline:
        if shutil.which("lsusb") and "05c6:9008" in subprocess.run(
                ["lsusb"], capture_output=True, text=True).stdout:
            break
        time.sleep(1)
    try:
        if time.time() >= deadline:
            return subprocess.CompletedProcess(
                ["edl"] + argv, 1, stdout="", stderr="device did not enter EDL mode")
        return subprocess.run(["edl"] + argv, capture_output=True, text=True,
                              timeout=120)
    except subprocess.TimeoutExpired:
        return subprocess.CompletedProcess(
            ["edl"] + argv, 1, stdout="", stderr="edl command timed out")
    finally:
        try:
            subprocess.run(["edl", "reset"], capture_output=True, text=True,
                           timeout=30)
        except subprocess.TimeoutExpired:
            pass


def read_gpt_tot_sectors_edl(serial):
    """GPT_TOT_SECTORS from EDL (9008) mode, via `edl printgpt`.

    The last `sectors:0x...` in the printout is the total sector count
    (generate_squashfs_gpt.sh reads it the same way).
    """
    if shutil.which("edl") is None:
        return None
    p = edl_run(serial, ["printgpt"])
    hits = re.findall(r"sectors:(0x[0-9A-Fa-f]+)", p.stdout + p.stderr)
    if not hits:
        return None
    return int(hits[-1], 16)


def ensure_root(serial):
    """Best-effort root for adbd.  Returns True if it runs as root.

    Try `adb root` first (it restarts adbd as root on a rooted device).
    Only if that fails is the setprop trick used: persist.sys.adb.auth 0,
    service.adb.root 1, then `adb root` again -- on this build ctl.restart
    alone brings adbd back as shell, and it is the `adb root` issued after
    the props are set that promotes it.  Root is only needed for the
    `dd` boot dump; the EDL path reads the boot partition without it.
    """
    if shutil.which("adb") is None:
        die("adb is not on PATH; install platform-tools and retry")

    def is_root():
        return "uid=0" in adb_shell(serial, "id", check=False)

    # adbd takes a few seconds to come back as root after a restart, and
    # wait-for-device can return before the restart has taken effect, so
    # poll instead of checking once.
    if is_root():
        return True
    adb_cmd(["root"], serial=serial, check=False)
    for _ in range(10):
        adb_wait(serial, timeout=10)
        if is_root():
            return True
        time.sleep(1)
    print("adb root did not work; enabling root via setprop trick")
    adb_shell(serial, "setprop", "persist.sys.adb.auth", "0", check=False)
    adb_shell(serial, "setprop", "service.adb.root", "1", check=False)
    # Promote with `adb root` after the props are set, retrying with a
    # ctl.restart in between: which of the two actually restarts adbd as
    # root varies, and a restart can race the property taking effect.
    for _ in range(5):
        adb_cmd(["root"], serial=serial, check=False)
        adb_wait(serial, timeout=10)
        if is_root():
            return True
        adb_shell(serial, "setprop", "ctl.restart", "adbd", check=False)
        adb_wait(serial, timeout=10)
        if is_root():
            return True
        time.sleep(1)
    print("warning: adbd is not root; the boot partition will be "
          "read via EDL instead")
    return False


class Fdt:
    """The parts of a flattened device tree the scaffolder asks about.

    Parsed once, in-process.  Asking fdtget for one node or one property at a
    time meant about 28 000 processes on a full vendor DTB -- 11 seconds, most
    of it the kernel looking for fdtget on PATH -- for a tree that is 200 kB.
    The format is a header and four kinds of record, so reading it directly is
    shorter than the retry logic it replaces and has no external dependency.
    """

    MAGIC = b"\xd0\x0d\xfe\xed"

    def __init__(self, path):
        with open(path, "rb") as fh:
            blob = fh.read()

        if len(blob) < 28 or blob[:4] != self.MAGIC:
            die("%s is not a device tree blob" % path)

        _magic, _total, off_struct, off_strings = struct.unpack_from(">4I", blob, 0)

        # path -> {"props": {name: bytes}, "children": [name, ...]}, children in
        # the order the blob lists them, which is the order fdtget printed them.
        self.nodes = {"/": {"props": {}, "children": []}}

        strings = blob[off_strings:]
        cur = "/"
        stack = [cur]
        pos = off_struct
        ended = False

        while pos + 4 <= len(blob):
            token = struct.unpack_from(">I", blob, pos)[0]
            pos += 4

            if token == 1:  # FDT_BEGIN_NODE
                end = blob.find(b"\0", pos)
                if end < 0:
                    die("%s is truncated (unterminated node name)" % path)
                name = blob[pos:end].decode("utf-8", "replace")
                pos = (end + 4) & ~3
                if name:
                    parent = cur
                    cur = parent.rstrip("/") + "/" + name
                    self.nodes.setdefault(cur, {"props": {}, "children": []})
                    self.nodes[parent]["children"].append(name)
                stack.append(cur)

            elif token == 2:  # FDT_END_NODE
                if len(stack) > 1:
                    stack.pop()
                cur = stack[-1]

            elif token == 3:  # FDT_PROP
                if pos + 8 > len(blob):
                    die("%s is truncated (property header)" % path)
                length, nameoff = struct.unpack_from(">2I", blob, pos)
                pos += 8
                if pos + length > len(blob):
                    die("%s is truncated (property value)" % path)
                value = blob[pos:pos + length]
                pos = (pos + length + 3) & ~3
                nul = strings.find(b"\0", nameoff)
                if nul < 0:
                    die("%s has a property name offset past the string block" % path)
                prop = strings[nameoff:nul].decode("ascii", "replace")
                self.nodes[cur]["props"][prop] = value

            elif token == 4:  # FDT_NOP
                continue

            elif token == 9:  # FDT_END
                ended = True
                break

            else:
                die("%s has an unknown device tree token %d" % (path, token))

        if not ended:
            die("%s is truncated (no end-of-tree token)" % path)

    @classmethod
    def from_nodes(cls, nodes):
        """An Fdt built from a node dict, for merged live sources."""
        obj = cls.__new__(cls)
        obj.nodes = nodes
        return obj

    def child_names(self, path):
        node = self.nodes.get(path)
        return node["children"] if node else None

    def string(self, path, prop):
        """What `fdtget -t s` printed: a string list joined with spaces."""
        node = self.nodes.get(path)
        if not node:
            return None
        raw = node["props"].get(prop)
        if raw is None:
            return None
        parts = [p for p in raw.split(b"\0") if p]
        return " ".join(p.decode("utf-8", "replace") for p in parts)

    def cells(self, path, prop):
        """What `fdtget -t x` printed, as integers."""
        node = self.nodes.get(path)
        if not node:
            return None
        raw = node["props"].get(prop)
        if not raw or len(raw) % 4:
            return None
        return list(struct.unpack(">%dI" % (len(raw) // 4), raw))


def pull_proc_device_tree(serial, dest):
    """Mirror /proc/device-tree into dest, recursively.

    `adb pull -a -p` first; if that yields nothing (procfs files are not
    regular files on some daemons), fall back to walking the tree with
    `adb shell find` and `adb exec-out cat` per file.
    """
    os.makedirs(dest, exist_ok=True)
    p = adb_cmd(["pull", "-a", "-p", "/proc/device-tree", dest],
                serial=serial, check=False)
    if p.returncode == 0 and any(dest for _, _, fs in os.walk(dest) for _ in fs):
        return
    listing = adb_shell(serial, "find", "/proc/device-tree", "-type", "f",
                        check=False)
    if not listing.strip():
        die("could not read /proc/device-tree on the device")
    for remote in listing.splitlines():
        rel = remote[len("/proc/device-tree/"):]
        local = os.path.join(dest, rel)
        os.makedirs(os.path.dirname(local), exist_ok=True)
        with open(local, "wb") as fh:
            fh.write(subprocess.run(
                ["adb"] + (["-s", serial] if serial else [])
                + ["exec-out", "cat", remote],
                capture_output=True).stdout)


def dtb_from_fs_tree(tree_dir):
    """Compile a /proc/device-tree mirror into a .dtb with dtc -I fs."""
    if shutil.which("dtc") is None:
        die("dtc is not on PATH; needed to rebuild a DTB from "
            "/proc/device-tree")
    tmp = tempfile.NamedTemporaryFile(suffix=".dtb", delete=False)
    tmp.close()
    # -f: a single property with a name dtc rejects (e.g. ':' in it) must
    # not throw away the whole /proc/device-tree source.
    p = sh(["dtc", "-f", "-I", "fs", "-O", "dtb", "-o", tmp.name, tree_dir],
           check=False)
    if p.returncode != 0:
        os.unlink(tmp.name)
        die("dtc -I fs failed on the /proc/device-tree mirror:\n%s"
            % p.stderr.strip())
    return tmp.name


def dtb_blobs(data):
    """All (offset, blob) pairs of flattened DTBs in a boot image.

    An MSM8916 boot image carries a table of DTBs, one per board
    variant; aboot picks the one for the hardware at boot.  The first
    blob is usually the generic CDP, not the board the unit is.
    """
    out = []
    pos = 0
    while True:
        off = data.find(b"\xd0\x0d\xfe\xed", pos)
        if off < 0 or off + 8 > len(data):
            return out
        total = struct.unpack_from(">I", data, off + 4)[0]
        if total <= 0 or off + total > len(data):
            return out
        out.append((off, data[off:off + total]))
        pos = off + 1


def parse_dtb_blob(blob):
    tmp = tempfile.NamedTemporaryFile(suffix=".dtb", delete=False)
    try:
        tmp.write(blob)
        tmp.close()
        return Fdt(tmp.name)
    except SystemExit:
        return None
    finally:
        try:
            os.unlink(tmp.name)
        except OSError:
            pass


def dtb_has_compatible(fdt, compat):
    # The mdss SPI panel is named by its node name
    # (qcom,mdss_spi_gc9107_128128_cmd), not by a compatible property.
    for path, node in fdt.nodes.items():
        if path.rsplit("/", 1)[-1] == compat:
            return True
        raw = node["props"].get("compatible")
        if raw and compat in raw.decode("utf-8", "replace").split("\0"):
            return True
    return False


def device_evidence(serial):
    """What the running system says about itself, to pick among the
    DTBs in the boot image: kernel cmdline (mdss_mdp.panel, baseband)
    and, when /proc/device-tree is present, its root model/compatible.
    """
    ev = {}
    cmdline = adb_shell(serial, "cat", "/proc/cmdline", check=False).strip()
    if cmdline:
        for tok in cmdline.split():
            if tok.startswith("mdss_mdp.panel="):
                ev["panel"] = tok.split("=", 1)[1].rsplit(":", 1)[-1]
            elif tok.startswith("androidboot.baseband="):
                ev["baseband"] = tok.split("=", 1)[1]
    model = adb_shell(serial, "cat", "/proc/device-tree/model",
                      check=False).strip()
    if model:
        ev["model"] = model
    compat = adb_shell(serial, "cat", "/proc/device-tree/compatible",
                       check=False).strip()
    if compat:
        ev["compat"] = compat.split()
    meminfo = adb_shell(serial, "cat", "/proc/meminfo", check=False)
    m = re.search(r"MemTotal:\s+(\d+)", meminfo)
    if m:
        ev["memtotal_kb"] = int(m.group(1))
    return ev


def select_boot_dtb(candidates, evidence):
    """Pick the DTB aboot actually booted, scored against evidence.

    Panel from mdss_mdp.panel and root model/compatible from
    /proc/device-tree are strong evidence; baseband and RAM size only
    break ties between the MTP variants (MSM8916 vs APQ8016, 512MB).
    Without any evidence, fall back to the first parseable DTB.
    """
    scored = []
    for off, fdt in candidates:
        score, why = 0, []
        if evidence.get("panel") and dtb_has_compatible(fdt, evidence["panel"]):
            score += 10
            why.append("panel %s" % evidence["panel"])
        if evidence.get("model") and fdt.string("/", "model") == evidence["model"]:
            score += 10
            why.append("model %s" % evidence["model"])
        if evidence.get("compat"):
            # fdt.string returns a space-joined string list; compare tokens.
            common = set(evidence["compat"]) & set((fdt.string("/", "compatible") or "").split())
            if common:
                score += len(common)
                why.append("compatible %s" % ", ".join(sorted(common)))
        model = fdt.string("/", "model") or ""
        compat = fdt.string("/", "compatible") or ""
        if evidence.get("baseband") == "msm" and "apq8016" not in compat:
            score += 1
            why.append("baseband msm")
        mem = evidence.get("memtotal_kb")
        if mem is not None:
            if mem <= 600 * 1024 and "512MB" in model:
                score += 2
                why.append("512MB RAM")
            elif mem > 600 * 1024 and "512MB" not in model:
                score += 1
                why.append("RAM not 512MB")
        scored.append((score, off, fdt, why))
    scored.sort(key=lambda t: -t[0])
    if not scored:
        return None
    score, off, fdt, why = scored[0]
    if len(scored) > 1 and score == scored[1][0]:
        print("warning: %d boot-image DTBs tie on evidence (%s); "
              "using offset %s" % (len(scored), "; ".join(why), hex(off)))
    elif why:
        print("boot image DTB: offset %s, model %r (%s)"
              % (hex(off), fdt.string("/", "model"), "; ".join(why)))
    return fdt


def fdt_from_boot_data(data, evidence):
    candidates = [(off, f) for off, blob in dtb_blobs(data)
                  if (f := parse_dtb_blob(blob)) is not None]
    if not candidates:
        return None
    if not evidence:
        return candidates[0][1]
    return select_boot_dtb(candidates, evidence)


def dtb_from_boot_image(serial, workdir, evidence=None):
    """Dump the boot partition, pull it, and pick this unit's DTB out
    of the table of DTBs the boot image carries."""
    adb_shell(serial, "dd", "if=/dev/block/platform/soc.0/by-name/boot",
              "of=/sdcard/boot.img", check=False)
    local = os.path.join(workdir, "boot.img")
    p = adb_cmd(["pull", "/sdcard/boot.img", local], serial=serial,
                check=False)
    if p.returncode != 0 or not os.path.exists(local):
        return None
    with open(local, "rb") as fh:
        return fdt_from_boot_data(fh.read(), evidence)


def dtb_from_boot_edl(serial, workdir, evidence=None):
    """Read the boot partition via EDL and pick this unit's DTB out of
    the table.  Used when adbd is not root, so the `dd` dump is not
    possible; evidence is gathered while the device is still booted.
    """
    local = os.path.join(workdir, "boot-edl.img")
    p = edl_run(serial, ["r", "boot", local])
    if p.returncode != 0 or not os.path.exists(local):
        return None
    with open(local, "rb") as fh:
        return fdt_from_boot_data(fh.read(), evidence)


def merge_fdt(base, overlay):
    """Overlay's nodes on top of base's: overlay properties win, nodes
    only in base are kept."""
    merged = {path: {"props": dict(n["props"]),
                     "children": list(n["children"])}
              for path, n in base.nodes.items()}
    for path, node in overlay.nodes.items():
        if path not in merged:
            merged[path] = {"props": dict(node["props"]),
                            "children": list(node["children"])}
        else:
            merged[path]["props"].update(node["props"])
            for c in node["children"]:
                if c not in merged[path]["children"]:
                    merged[path]["children"].append(c)
    return Fdt.from_nodes(merged)


def live_fdt(serial):
    """The device tree of a connected device, from /proc/device-tree and
    from the boot partition, merged (boot is the base, /proc wins)."""
    workdir = tempfile.mkdtemp(prefix="new-board-live-")
    sources = {}
    root = ensure_root(serial)
    evidence = device_evidence(serial)
    try:
        tree_dir = os.path.join(workdir, "device-tree")
        pull_proc_device_tree(serial, tree_dir)
        sources["/proc/device-tree"] = Fdt(dtb_from_fs_tree(tree_dir))
    except SystemExit as e:
        print("warning: /proc/device-tree source unavailable: %s" % e)
    boot = dtb_from_boot_image(serial, workdir, evidence) if root else None
    if boot is None:
        boot = dtb_from_boot_edl(serial, workdir, evidence)
    if boot is not None:
        sources["boot"] = boot
    if not sources:
        die("no device tree source available from the device")
    print("device tree sources: %s" % ", ".join(sorted(sources)))
    if len(sources) == 1:
        return next(iter(sources.values()))
    return merge_fdt(sources["boot"], sources["/proc/device-tree"])


def to_dtb(path):
    """Return (fdt, cleanup) for a .dtb or a decompiled .dts."""
    if path.endswith(".dtb"):
        return Fdt(path), None
    tmp = tempfile.NamedTemporaryFile(suffix=".dtb", delete=False)
    tmp.close()
    p = sh(["dtc", "-I", "dts", "-O", "dtb", "-o", tmp.name, path], check=False)
    if p.returncode != 0:
        os.unlink(tmp.name)
        die("%s is not compilable as a standalone DTS (includes?):\n%s\n"
            "Pass the .dtb from the stock firmware instead." % (path, p.stderr.strip()))
    return Fdt(tmp.name), tmp.name


def walk(dtb):
    """All nodes as (path, name), breadth first."""
    out = []
    todo = ["/"]
    while todo:
        path = todo.pop()
        names = dtb.child_names(path)
        if not names:
            continue
        for name in names:
            child = path.rstrip("/") + "/" + name
            out.append((child, name))
            todo.append(child)
    return out


def sget(dtb, path, prop):
    return dtb.string(path, prop)


def xget(dtb, path, prop):
    return dtb.cells(path, prop)


def compat_list(dtb, path="/"):
    # fdtget prints a string list space-separated; compatible strings never
    # contain whitespace, so splitting on it is safe (unlike model).
    raw = sget(dtb, path, "compatible")
    return raw.split() if raw else []


def slugify(text):
    s = re.sub(r"[^a-z0-9]+", "-", text.lower()).strip("-")
    return s


def pick_slug(compat, model, forced):
    if forced:
        return slugify(forced)
    for c in compat:
        if not c.startswith("qcom,"):
            return slugify(c.split(",")[-1])
    return None


def gpio_of(cells):
    """(pin, active_low) from a <&gpio pin flags> property."""
    if not cells or len(cells) < 2:
        return None
    pin = cells[1]
    flags = cells[2] if len(cells) > 2 else 0
    return pin, bool(flags & 1)


def collect(dtb):
    info = {
        "model": sget(dtb, "/", "model") or "",
        "compat": compat_list(dtb),
        "leds": [],
        "keys": [],
        "battery": {},
        "lut": None,
        "display": [],
    }
    nodes = walk(dtb)
    for path, name in nodes:
        parent = path.rsplit("/", 1)[0] or "/"
        pname = parent.rsplit("/", 1)[-1].lower()
        if pname in ("gpio-leds", "gpio_leds", "leds"):
            g = gpio_of(xget(dtb, path, "gpios"))
            if not g:
                continue
            label = sget(dtb, path, "label") or name
            info["leds"].append({
                "label": label,
                "pin": g[0],
                "low": g[1],
                "state": sget(dtb, path, "default-state") or "off",
            })
        elif pname in ("gpio-keys", "gpio_keys"):
            g = gpio_of(xget(dtb, path, "gpios"))
            code = xget(dtb, path, "linux,code")
            if not g:
                continue
            info["keys"].append({
                "label": sget(dtb, path, "label") or name,
                "pin": g[0],
                "low": g[1],
                "code": code[0] if code else None,
            })
        elif re.search(r"mdss|dsi|simple-panel", sget(dtb, path, "compatible") or ""):
            info["display"].append(path)

        for prop in ("qcom,max-voltage-uv", "qcom,v-cutoff-uv",
                     "qcom,fcc-mah", "qcom,nom-batt-capacity-mah",
                     "qcom,chg-term-ua", "qcom,fastchg-current-ma"):
            v = xget(dtb, path, prop)
            if v:
                info["battery"][prop] = v[0]
        btype = sget(dtb, path, "qcom,battery-type")
        if btype:
            info["battery"]["qcom,battery-type"] = btype
        lut = xget(dtb, path, "qcom,lut-data")
        cols = xget(dtb, path, "qcom,lut-col-legend")
        rows = xget(dtb, path, "qcom,lut-row-legend")
        if (name == "qcom,pc-temp-ocv-lut" and lut and cols and rows
                and len(lut) == len(cols) * len(rows)):
            info["lut"] = {"cols": cols, "rows": rows, "data": lut}
    return info


def led_lines(info, warn):
    out = []
    pins = []
    for led in info["leds"]:
        label = led["label"]
        node = "led-" + slugify(label)
        pins.append(led["pin"])
        low = "GPIO_ACTIVE_LOW" if led["low"] else "GPIO_ACTIVE_HIGH"
        if GPIO_LINE.search(label):
            out.append("\t%s {\n\t\tlabel = \"%s\";\n\t\tgpios = <&tlmm %d %s>;\n"
                       "\t\tdefault-state = \"off\";\n\t};\n"
                       % (node, label, led["pin"], low))
            continue
        func = next((m for p, m in LED_FUNCTIONS if re.search(p, label, re.I)), None)
        color = next((m for p, m in LED_COLORS if re.search(p, label, re.I)), None)
        if not func and not color:
            warn.append("LED '%s' (gpio %d): no function or colour in the label, "
                        "emitted as a plain GPIO" % (label, led["pin"]))
        body = "\t%s {\n\t\tlabel = \"%s\";\n\t\tgpios = <&tlmm %d %s>;\n" % (
            node, label, led["pin"], low)
        if func:
            body += "\t\tfunction = %s;\n" % func
        if color:
            body += "\t\tcolor = <%s>;\n" % color
        else:
            body += "\t\t/* TODO colour: red / green / blue, from the board */\n"
        body += "\t\tdefault-state = \"%s\";\n\t};\n" % led["state"]
        out.append(body)
    return out, sorted(set(pins))


def key_lines(info, warn):
    out = []
    reset = None
    for key in info["keys"]:
        label = key["label"]
        low = "GPIO_ACTIVE_LOW" if key["low"] else "GPIO_ACTIVE_HIGH"
        if re.search(r"freset|reset|restart", label, re.I):
            reset = key
            continue
        if re.search(r"wps", label, re.I):
            code = "KEY_WPS_BUTTON"
        elif key["code"] in KEYS:
            code = KEYS[key["code"]]
        else:
            warn.append("key '%s' (gpio %d): linux,code %s has no known KEY_* "
                        "name, emitted as KEY_UNKNOWN" % (label, key["pin"], key["code"]))
            code = "KEY_UNKNOWN"
        out.append("\tkey-%s {\n\t\tlabel = \"%s\";\n\t\tgpios = <&tlmm %d %s>;\n"
                   "\t\tlinux,code = <%s>;\n\t};\n"
                   % (slugify(label), label, key["pin"], low, code))
    return out, reset


def signed(v):
    return v - (1 << 32) if v >= (1 << 31) else v


def battery_block(info, warn):
    b = info["battery"]
    if not b:
        return None
    vmax = b.get("qcom,max-voltage-uv")
    vmin = b.get("qcom,v-cutoff-uv")
    mah = b.get("qcom,fcc-mah") or b.get("qcom,nom-batt-capacity-mah")
    term = b.get("qcom,chg-term-ua")
    fast = b.get("qcom,fastchg-current-ma")
    btype = b.get("qcom,battery-type")
    if not (vmax and vmin and mah):
        warn.append("battery profile is incomplete (voltage or capacity missing); "
                    "emitted a commented template only")
        return ("\t/* TODO battery: the stock profile lacks voltage/capacity.\n"
                "\t * Fill in the cell's real values before enabling the gauge. */\n")
    lines = ["\t/*\n\t * Values taken from the stock profile%s.  Check them\n"
             "\t * against the pack label: vendors ship a reference profile that\n"
             "\t * often does not match the fitted cell.\n\t */\n"
             % (" '%s'" % btype if btype else ""),
             "\tbattery: battery {\n", "\t\tcompatible = \"simple-battery\";\n",
             "\t\tvoltage-min-design-microvolt = <%d>;\n" % vmin,
             "\t\tvoltage-max-design-microvolt = <%d>;\n" % vmax,
             "\t\tcharge-full-design-microamp-hours = <%d>;\n" % (mah * 1000)]
    if term:
        lines.append("\t\tcharge-term-current-microamp = <%d>;\n" % term)
    if fast:
        lines.append("\t\tconstant-charge-current-max-microamp = <%d>;\n" % (fast * 1000))
    lines.append("\t\tconstant-charge-voltage-max-microvolt = <%d>;\n" % vmax)

    lut = info["lut"]
    if lut:
        cols = [signed(c) for c in lut["cols"]]
        rows = lut["rows"]
        data = lut["data"]
        n = len(cols)
        lines.append("\t\tocv-capacity-celsius = <%s>;\n"
                     % " ".join("(%d)" % c if c < 0 else str(c) for c in cols))
        for c in range(n):
            pairs = ["<%d %d>" % (data[r * n + c] * 1000, rows[r])
                     for r in range(len(rows))]
            lines.append("\t\tocv-capacity-table-%d =\n" % c)
            for i in range(0, len(pairs), 4):
                lines.append("\t\t\t%s%s\n" % (", ".join(pairs[i:i + 4]),
                                               ";" if i + 4 >= len(pairs) else ","))
    else:
        warn.append("no qcom,pc-temp-ocv-lut in the stock profile; the OCV "
                    "table still has to be written by hand")
        lines.append("\t\t/* TODO ocv-capacity-table-0..N: not in the stock DTB */\n")
    lines.append("\t};\n")
    return "".join(lines)


def build_dts(slug, info, name, vendor, warn, source):
    compat = [c for c in info["compat"] if not c.startswith("qcom,")]
    if not compat:
        compat = ["%s,generic" % slug]
    led, pins = led_lines(info, warn)
    keys, reset = key_lines(info, warn)
    batt = battery_block(info, warn)

    # Every shipped board reserves the same 1 MiB ramoops window.  Without it
    # a failed boot has nowhere to write its crash log, so this is not optional
    # even though the stock vendor DTB never describes it.
    ramoops = ("&reserved_memory {\n"
               "\tramoops@8db00000 {\n"
               "\t\tcompatible = \"ramoops\";\n"
               "\t\treg = <0x0 0x8db00000 0x0 0x00100000>;\n"
               "\t\trecord-size = <0x00040000>;\n"
               "\t\tconsole-size = <0x00040000>;\n"
               "\t\tpmsg-size = <0x00040000>;\n"
               "\t\tecc-size = <16>;\n"
               "\t};\n"
               "};\n\n")

    out = []
    out.append("// SPDX-License-Identifier: GPL-2.0-only\n")
    out.append("/*\n * %s - %s MSM8916 board.\n *\n" % (info["model"] or name, vendor))
    out.append(" * Generated by scripts/new-board.py from %s.\n" % os.path.basename(source))
    out.append(" * Review every TODO and verify the GPIOs on hardware before\n"
               " * calling the board supported.\n */\n\n")
    out.append("/dts-v1/;\n\n#include \"msm8916-ufi.dtsi\"\n\n")
    out.append("#include <dt-bindings/gpio/gpio.h>\n")
    out.append("#include <dt-bindings/leds/common.h>\n")
    out.append("#include <dt-bindings/input/linux-event-codes.h>\n\n")
    out.append("/ {\n")
    out.append("\tmodel = \"%s\";\n" % (info["model"] or name))
    out.append("\tcompatible = \"%s\", \"qcom,msm8916\";\n" % compat[0])
    if batt:
        out.append("\n" + batt)
    out.append("};\n\n")
    out.append(ramoops)

    if led:
        out.append("&{/leds} {\n")
        out.append("\t/delete-node/ led-r;\n\t/delete-node/ led-g;\n\t/delete-node/ led-b;\n\n")
        out.extend(led)
        out.append("};\n\n")
        if pins:
            out.append("&gpio_leds_default {\n\tpins = \"%s\";\n};\n\n"
                       % "\", \"".join("gpio%d" % p for p in pins))

    if keys:
        out.append("&{/gpio-keys} {\n")
        out.extend(keys)
        out.append("};\n\n")

    if reset:
        low = "GPIO_ACTIVE_LOW" if reset["low"] else "GPIO_ACTIVE_HIGH"
        bias = "bias-pull-up" if reset["low"] else "bias-pull-down"
        out.append("&button_restart {\n\tgpios = <&tlmm %d %s>;\n};\n\n"
                   % (reset["pin"], low))
        out.append("/* TODO verify the reset pin's bias on the board. */\n"
                   "&button_default {\n\tpins = \"gpio%d\";\n\t%s;\n};\n\n"
                   % (reset["pin"], bias))

    if batt:
        b = info["battery"]
        safe_v = b.get("qcom,max-voltage-uv") or 4200000
        fast = b.get("qcom,fastchg-current-ma")
        safe_i = fast * 1000 if fast else 1000000
        out.append("/* pm8916_usbin and pm8916_charger both claim SPMI 0x1300 and\n"
                   " * the VBUS interrupt. Bind the charger: it also supplies the\n"
                   " * extcon the MSM HS PHY needs to enumerate the gadget. */\n"
                   "&pm8916_usbin {\n\tstatus = \"disabled\";\n};\n\n"
                   "&pm8916_charger {\n\tmonitored-battery = <&battery>;\n\n"
                   "\t/* TODO verify these limits against the fitted cell. */\n"
                   "\tqcom,fast-charge-safe-voltage = <%d>;\n"
                   "\tqcom,fast-charge-safe-current = <%d>;\n\n"
                   "\tstatus = \"okay\";\n};\n\n"
                   "&usb {\n\tdr_mode = \"peripheral\";\n"
                   "\textcon = <&pm8916_charger>;\n};\n\n"
                   "&usb_hs_phy {\n\textcon = <&pm8916_charger>;\n};\n\n"
                   % (safe_v, safe_i))
        out.append("&pm8916_bms {\n\tmonitored-battery = <&battery>;\n"
                   "\tpower-supplies = <&pm8916_charger>;\n\tstatus = \"okay\";\n};\n\n")

    if info["display"]:
        out.append("/* TODO display: the stock DTB carries %d display node(s):\n"
                   % len(info["display"]))
        for p in info["display"]:
            out.append(" *   %s\n" % p)
        out.append(" * Mainline panel bindings differ; wire the panel by hand.\n */\n")

    return "".join(out)


def next_patch_number(patches):
    # A hole in the 8xx sequence is often a pending branch, not a free number:
    # allocating the lowest unused one collides as soon as that branch lands.
    used = []
    for f in os.listdir(patches):
        m = re.match(r"^(8\d\d)-", f)
        if m:
            used.append(int(m.group(1)))
    return max(used, default=801) + 1


def make_patch(dts_name, body):
    lines = body.rstrip("\n").split("\n")
    out = ["--- /dev/null\n",
           "+++ b/arch/arm64/boot/dts/qcom/%s.dts\n" % dts_name,
           "@@ -0,0 +1,%d @@\n" % len(lines)]
    out.extend("+" + ln + "\n" for ln in lines)
    return "".join(out)


def add_to_801(text, dts_name):
    lines = text.split("\n")
    last = None
    for i, ln in enumerate(lines):
        if ln.startswith("+dtb-$(CONFIG_ARCH_QCOM)") and "msm8916-generic-" in ln:
            last = i
    if last is None:
        die("801 patch has no msm8916-generic- line to extend")
    lines.insert(last + 1, "+dtb-$(CONFIG_ARCH_QCOM)\t+= %s.dtb" % dts_name)
    for i, ln in enumerate(lines):
        m = re.match(r"^(@@ -\d+,\d+ \+\d+,)(\d+)( @@)(.*)$", ln)
        if m and last + 1 > i:
            lines[i] = "%s%d%s%s" % (m.group(1), int(m.group(2)) + 1, m.group(3), m.group(4))
            break
    return "\n".join(lines)


def add_to_build_yml(text, slug):
    """The Tests harness requires build.yml's choice list to equal diffconfigs."""
    lines = text.split("\n")
    try:
        start = next(i for i, ln in enumerate(lines) if ln.strip() == "options:")
    except StopIteration:
        die("build.yml has no options: block")
    end = start + 1
    while end < len(lines) and re.match(r"^\s+- \S+$", lines[end]):
        end += 1
    entries = [ln.split("- ", 1)[1].strip() for ln in lines[start + 1:end]]
    if slug in entries:
        return text
    indent = re.match(r"^(\s+)", lines[start + 1]).group(1)
    lines.insert(end, indent + "- " + slug)
    return "\n".join(lines)


def gpt_lines(body):
    """Carry the GPT fields and their comments over from the reference block."""
    lines = body.split("\n")
    out = []
    for i, line in enumerate(lines):
        if not re.match(r"^\tGPT_(TOT_SECTORS|RECOVERY)\s*:=", line):
            continue
        j = i - 1
        while j >= 0 and lines[j].lstrip().startswith("#"):
            out.insert(0, lines[j])
            j -= 1
        out.append(line)
    return out


def board_compatibles(slug, info):
    compat = [c for c in info["compat"] if not c.startswith("qcom,")]
    return compat or ["%s,generic" % slug]


def device_block(slug, info, vendor, reference_mk, gpt_tot=None):
    """Clone the reference profile's package list, write a clean block."""
    m = re.search(r"^define Device/%s\n(.*?)^endef" % re.escape(reference_mk),
                  MK_TEXT, re.S | re.M)
    if not m:
        die("reference device %s not found in msm8916.mk" % reference_mk)
    body = m.group(1)
    pk = re.search(r"^\tDEVICE_PACKAGES :=(.*?)(?=^\t[A-Z_]+ :=|^\Z)", body, re.S | re.M)
    packages = pk.group(1).strip() if pk else "msm89xx-scripts wpad-basic-wolfssl rmtfs uci-usb-gadget"
    compat = board_compatibles(slug, info)
    supported = " ".join(compat)
    gpt = "".join(line + "\n" for line in gpt_lines(body))
    if gpt_tot is not None:
        if re.search(r"^\tGPT_TOT_SECTORS := .*$", gpt, re.M):
            gpt = re.sub(r"^\tGPT_TOT_SECTORS := .*$",
                         "\tGPT_TOT_SECTORS := %d" % gpt_tot, gpt, flags=re.M)
        else:
            gpt = "\tGPT_TOT_SECTORS := %d\n" % gpt_tot + gpt
    return (
        "define Device/generic-%s\n"
        "\t$(Device/msm8916)\n"
        "\tDEVICE_VENDOR := %s\n"
        "\tDEVICE_MODEL := %s\n"
        "\tDEVICE_DTS := msm8916-generic-%s\n"
        "\tSUPPORTED_DEVICES := %s\n"
        "\tFILESYSTEMS := squashfs\n"
        "%s\tDEVICE_PACKAGES := %s\n"
        "endef\n"
        "TARGET_DEVICES += generic-%s\n\n" % (
            slug, vendor, info["model"] or slug, slug, supported, gpt,
            packages, slug), packages)


def manifest_doc(slug, info, vendor, root, ref, packages):
    """Safe defaults for a new board; hardware-specific fields stay off."""
    compat = board_compatibles(slug, info)
    pkg_list = [p for p in packages.replace("\\", " ").split() if p]
    features = []
    for pkg, feat in (
        ("luci-app-battery", "battery"),
        ("lcd-dashboard", "lcd"),
        ("ufi-voice", "voice"),
        ("qmi-raw", "qmi_raw"),
        ("qmi-utils", "qmi_utils"),
        ("qcom-time-daemon", "qcom_time"),
    ):
        if pkg in pkg_list:
            features.append(feat)
    # Do NOT infer ap_ims from battery presence.  Most batteryless boards
    # (UF896, UFI001B, UFI003, ...) have a modem-native IMS stack; ap_ims is
    # an explicit hardware exception for boards without one (hmuf02v5).

    ref_manifest = os.path.join(root, "msm89xx/boards", ref + ".json")
    gpt = {"sectors": 7569408, "recovery": False}
    if os.path.isfile(ref_manifest):
        import json
        ref_doc = json.load(open(ref_manifest))
        if isinstance(ref_doc.get("gpt"), dict):
            gpt = {
                "sectors": int(ref_doc["gpt"].get("sectors", 7569408)),
                "recovery": bool(ref_doc["gpt"].get("recovery", False)),
            }
    return {
        "schema": 1,
        "alias": slug,
        "device": "generic-" + slug,
        "vendor": vendor,
        "model": info["model"] or slug,
        "dts": "msm8916-generic-" + slug,
        "compatibles": compat,
        "packages": pkg_list,
        "features": sorted(set(features)),
        "gpt": gpt,
        "boot": {
            "key_kind": "none",
            "key_gpio": None,
            "key_active_low": False,
            "failover": "recovery" if gpt.get("recovery") else "fastboot",
            "keep_stock_sbl1_rpm": True,
        },
    }


def registration_rows(root, slug, info, maintainer, patch_no, patch_name):
    """Add the human-facing board records that MAINTAINERS.md requires."""
    compat = [c for c in info["compat"] if not c.startswith("qcom,")]
    compat = compat[0] if compat else "%s,generic" % slug
    model = info["model"] or slug
    ram = re.search(r"(\d+)\s*MB", model, re.I)
    touched = []

    maint = os.path.join(root, "MAINTAINERS.md")
    if os.path.exists(maint):
        lines = open(maint).read().split("\n")
        idx = max(i for i, ln in enumerate(lines) if ln.startswith("| `"))
        lines.insert(idx + 1,
                     "| `%s` | %s | `%s` | %s | **none — needs a tester** | "
                     "patch %d; `diffconfigs/%s` |" %
                     (slug, model, compat, maintainer, patch_no, slug))
        open(maint, "w").write("\n".join(lines))
        touched.append("MAINTAINERS.md")

    owners = os.path.join(root, "CODEOWNERS")
    if os.path.exists(owners):
        who = maintainer if maintainer == "@akbar-npj" else maintainer + " @akbar-npj"
        with open(owners, "a") as fh:
            fh.write("\n# --- %s (maintained by %s) ---\n" % (slug, maintainer))
            fh.write("%s  %s\n" % (patch_name, who))
            fh.write("diffconfigs/%-58s %s\n" % (slug, who))
        touched.append("CODEOWNERS")

    readme = os.path.join(root, "README.md")
    if os.path.exists(readme):
        text = open(readme).read()
        marker = ("| :------------ | :---------------- | :------------------------- |"
                  " :------ | :----- | :-------- | :---------------------- |\n")
        row = ("| **`%s`** | `generic-%s` | %s | MSM8916 | %s | — | "
               "TODO — verify on hardware |\n" %
               (slug, slug, model, ("%s MB" % ram.group(1)) if ram else "—"))
        if marker in text:
            open(readme, "w").write(text.replace(marker, marker + row, 1))
            touched.append("README.md")
    return touched


def strip_dts_header(text):
    """Drop the leading SPDX line and /* ... */ comment from a generated
    DTS, so two generations of the same board compare equal regardless of
    the source name in the header."""
    if text.startswith("// SPDX-License-Identifier:"):
        text = text.split("\n", 1)[1]
    if text.startswith("/*"):
        end = text.find("*/")
        if end >= 0:
            text = text[end + 2:]
    return text.lstrip("\n")


def adb_identity_slugs(serial):
    """Slugs from the device's own Android identity (ro.product.*).

    The DTB of a live device often only carries the generic qcom
    compatible (this unit says "MSM 8916 CDP"), so the vendor identity
    that names the board only shows up in getprop.
    """
    slugs = []
    for prop in ("ro.product.model", "ro.product.name", "ro.product.device"):
        out = adb_shell(serial, "getprop", prop, check=False).strip()
        if out:
            s = slugify(out)
            if s and s not in slugs:
                slugs.append(s)
    return slugs


def dts_features(text):
    """The hardware-identifying parts of a board DTS, LEDs aside.

    Generic LEDs are cosmetic and get reworked when a board is
    hand-tuned, so they do not identify a board.  The SIM select lines,
    the reset button and its default, the battery limits and the
    display do: a hand-edited existing DTS keeps them, in either of
    the two shapes they are written in -- generated LED nodes, or
    &tlmm gpio-hogs for the SIM rails.
    """
    sim = set()
    for label, pin in re.findall(
            r'label\s*=\s*"([^"]+)"\s*;\s*gpios\s*=\s*<(?:&tlmm\s*)?(\d+)',
            text):
        if GPIO_LINE.search(label):
            sim.add(int(pin))
    for name, pin in re.findall(
            r'([A-Za-z][\w-]*)\s*\{\s*(?:gpio-hog;\s*)?gpios\s*=\s*<(?:&tlmm\s*)?(\d+)',
            text):
        if GPIO_LINE.search(name):
            sim.add(int(pin))
    m = re.search(r'&button_restart\s*\{[^}]*gpios\s*=\s*<(?:&tlmm\s*)?(\d+)\s+'
                  r'(GPIO_ACTIVE_LOW|GPIO_ACTIVE_HIGH)', text)
    restart = (int(m.group(1)), m.group(2) == "GPIO_ACTIVE_LOW") if m else None
    default = None
    m = re.search(r'&button_default\s*\{([^}]*)\}', text)
    if m:
        p = re.search(r'pins\s*=\s*"gpio(\d+)"', m.group(1))
        b = re.search(r'bias-pull-(up|down)', m.group(1))
        if p:
            default = (int(p.group(1)), b.group(1) if b else None)
    battery = {}
    for key, val in re.findall(
            r'(charge-full-design-microamp-hours|voltage-min-design-microvolt|'
            r'voltage-max-design-microvolt|constant-charge-voltage-max-microvolt|'
            r'qcom,fast-charge-safe-voltage|qcom,fast-charge-safe-current)\s*=\s*<(\d+)>',
            text):
        battery[key] = int(val)
    return {"sim": sim, "restart": restart, "button_default": default,
            "battery": battery,
            "display": bool(re.search(r'mdss_spi|blsp_spi|panel@|simple-panel|'
                                      r'TODO display', text))}


def dts_features_match(a, b):
    """Same board, by the features that survive hand-editing."""
    if not a["sim"] or a["sim"] != b["sim"]:
        return False
    if not a["restart"] or a["restart"] != b["restart"]:
        return False
    if a["button_default"] and b["button_default"] \
            and a["button_default"] != b["button_default"]:
        return False
    for key in set(a["battery"]) & set(b["battery"]):
        if a["battery"][key] != b["battery"][key]:
            return False
    return a["display"] and b["display"]


def find_existing_board(root, slug, body, aliases=()):
    """Slug of a board this generated DTS already describes, or None.

    A board counts as existing when its name is taken (diffconfig, Device
    block, or a files/ .dts), when some files/ board DTS is identical
    to the generated one header comment aside, or when an existing
    board DTS carries the same SIM / reset-button / battery / display
    features.  Aliases (the device's ro.product.* identity in --live
    mode) are checked the same way as the name: the name the user
    passes need not be the name the board was registered under.
    """
    files_dir = os.path.join(root, "msm89xx/files/arch/arm64/boot/dts/qcom")
    for cand in [slug] + [a for a in aliases if a != slug]:
        if (os.path.exists(os.path.join(root, "diffconfigs", cand))
                or re.search(r"^define Device/generic-%s$" % re.escape(cand),
                             MK_TEXT, re.M)
                or os.path.exists(os.path.join(files_dir,
                                               "msm8916-generic-%s.dts" % cand))):
            return cand
    if os.path.isdir(files_dir):
        target = strip_dts_header(body)
        gen = dts_features(body)
        for f in sorted(os.listdir(files_dir)):
            m = re.match(r"^msm8916-generic-(.+)\.dts$", f)
            if not m:
                continue
            text = open(os.path.join(files_dir, f)).read()
            if strip_dts_header(text) == target \
                    or dts_features_match(gen, dts_features(text)):
                return m.group(1)
    return None


def main():
    ap = argparse.ArgumentParser(description=__doc__,
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--dtb", help="stock .dtb (or a decompiled .dts)")
    ap.add_argument("--live", action="store_true",
                    help="take the device tree from a connected device over "
                    "ADB instead of a --dtb file (root is required; the "
                    "setprop trick is tried when `adb root` fails)")
    ap.add_argument("--serial", help="ADB device serial (default: the only device)")
    ap.add_argument("--gpt-source", choices=["live", "edl", "auto"],
                    default="auto",
                    help="where GPT_TOT_SECTORS comes from in --live mode: "
                    "the booted device (/sys/block/mmcblk0/size), EDL "
                    "(edl printgpt), or either (default: try live, then EDL)")
    ap.add_argument("--name", help="board slug when the DTS does not identify itself")
    ap.add_argument("--vendor", default="Generic")
    ap.add_argument("--model", help="override the model string")
    ap.add_argument("--reference", default="uf02",
                    help="board (diffconfig name) to copy the profile from")
    ap.add_argument("--maintainer", help="add a MAINTAINERS.md row for this handle")
    ap.add_argument("--inspect", action="store_true", help="report and exit")
    ap.add_argument("--write", action="store_true", help="write the files")
    ap.add_argument("--no-branch", action="store_true", help="do not create/commit a branch")
    ap.add_argument("--no-validate", action="store_true", help="skip harness and guard")
    ap.add_argument("--root", default=ROOT, help=argparse.SUPPRESS)
    args = ap.parse_args()

    global MK_TEXT
    root = os.path.abspath(args.root)
    mk_path = os.path.join(root, "msm89xx/image/msm8916.mk")
    MK_TEXT = open(mk_path).read()

    if args.live and args.dtb:
        die("--live and --dtb are mutually exclusive")
    if not args.live and not args.dtb:
        die("pass --dtb <file> or --live")

    gpt_tot = None
    identity_slugs = []
    if args.live:
        dtb = live_fdt(args.serial)
        info = collect(dtb)
        identity_slugs = adb_identity_slugs(args.serial)
        cleanup = None
        if args.gpt_source in ("live", "auto"):
            gpt_tot = read_gpt_tot_sectors_live(args.serial)
        if gpt_tot is None and args.gpt_source in ("edl", "auto"):
            gpt_tot = read_gpt_tot_sectors_edl(args.serial)
        if gpt_tot is None:
            print("warning: could not read GPT_TOT_SECTORS from the device; "
                  "keeping the reference profile's value")
        else:
            print("GPT_TOT_SECTORS: %d" % gpt_tot)
    else:
        dtb, cleanup = to_dtb(args.dtb)
        try:
            info = collect(dtb)
        finally:
            if cleanup:
                os.unlink(cleanup)

    compat = info["compat"]
    if args.live and not args.name:
        if args.inspect:
            slug = identity_slugs[0] if identity_slugs \
                else pick_slug(compat, info["model"], None) or "unnamed"
        elif not sys.stdin.isatty():
            die("--live needs --name when stdin is not interactive")
        else:
            slug = input("Board name: ").strip()
            if not slug:
                die("no board name given")
    else:
        slug = pick_slug(compat, info["model"], args.name)
        generic = not any(not c.startswith("qcom,") for c in compat)
        if generic and not args.name:
            if sys.stdin.isatty():
                slug = input("DTS identifies itself as %r; board name: " %
                             (compat[0] if compat else "nothing")).strip()
            if not slug:
                die("this DTS has no vendor compatible (%s); pass --name <board>"
                    % (", ".join(compat) or "none"))
    if not slug and args.inspect:
        slug = "unnamed"
    if not slug:
        die("could not derive a board name; pass --name")
    slug = slugify(slug)
    if not re.match(r"^[a-z0-9][a-z0-9-]*$", slug):
        die("'%s' is not a valid board name" % slug)
    if args.model:
        info["model"] = args.model

    warn = []
    body = build_dts(slug, info, slug, args.vendor, warn,
                     args.dtb if args.dtb else "live device")
    dts_name = "msm8916-generic-" + slug
    patch_no = next_patch_number(os.path.join(root, "msm89xx/patches"))
    patch_name = "%d-arm64-dts-qcom-add-%s.patch" % (patch_no, dts_name)

    existing = find_existing_board(root, slug, body, identity_slugs)
    if existing:
        if args.write:
            die("board %s already exists" % existing)
        if existing != slug:
            print("board %s already exists (asked for %s)" % (existing, slug))
        else:
            print("board %s already exists" % existing)
        return
    patch_no = next_patch_number(os.path.join(root, "msm89xx/patches"))
    patch_name = "%d-arm64-dts-qcom-add-%s.patch" % (patch_no, dts_name)

    existing = find_existing_board(root, slug, body, identity_slugs)
    if existing:
        if existing != slug:
            print("board %s already exists (asked for %s)" % (existing, slug))
        else:
            print("board %s already exists" % existing)
        return

    print("board     %s" % slug)
    print("model     %s" % (info["model"] or "-"))
    print("compatible %s" % ", ".join(compat))
    print("LEDs      %d" % len(info["leds"]))
    for led in info["leds"]:
        print("  gpio %-3d %-20s %s" % (led["pin"], led["label"],
                                         "active-low" if led["low"] else "active-high"))
    print("keys      %d" % len(info["keys"]))
    for key in info["keys"]:
        print("  gpio %-3d %-20s code %s" % (key["pin"], key["label"], key["code"]))
    print("battery   %s" % ("yes" if info["battery"] else "no"))
    print("display   %s" % (", ".join(info["display"]) if info["display"] else "no"))
    print("writes    diffconfigs/%s" % slug)
    print("          msm89xx/boards/%s.json" % slug)
    print("          msm89xx/image/msm8916.mk (Device/generic-%s)" % slug)
    print("          msm89xx/patches/%s" % patch_name)
    print("          msm89xx/patches/801-arm64-dts-qcom-add-devices-makefile.patch")
    print("          .github/workflows/build.yml")
    print("          msm89xx/base-files/usr/share/board-profiles.sh")
    for w in warn:
        print("warning   %s" % w)

    if args.inspect:
        print("\n--- %s.dts ---\n%s" % (dts_name, body))
        return
    if not args.write:
        print("\nnothing written (pass --write)")
        return

    dirty = subprocess.run(["git", "status", "--porcelain", "-uno"], cwd=root,
                           capture_output=True, text=True).stdout.strip()
    if dirty:
        die("tracked files are modified; commit or stash them first:\n%s" % dirty)

    diffconfig = os.path.join(root, "diffconfigs", slug)
    if os.path.exists(diffconfig):
        die("diffconfigs/%s already exists" % slug)
    if re.search(r"^define Device/generic-%s$" % re.escape(slug), MK_TEXT, re.M):
        die("Device/generic-%s already exists" % slug)

    # Switch before reading anything else.  The reference profile, the version
    # stamp and the patch number must all come from the branch the board will
    # actually live on; generating on one branch and switching afterwards
    # produced an r10 diffconfig on an r9 branch on the first real run.
    if not args.no_branch:
        subprocess.run(["git", "switch", "-c", "test/" + slug, "origin/staging-main"],
                       cwd=root, check=True)
        MK_TEXT = open(mk_path).read()
        patch_no = next_patch_number(os.path.join(root, "msm89xx/patches"))
        patch_name = "%d-arm64-dts-qcom-add-%s.patch" % (patch_no, dts_name)

    ref = args.reference
    ref_dev = "generic-" + ref if ("define Device/generic-%s\n" % ref) in MK_TEXT else ref
    ref_path = os.path.join(root, "diffconfigs", ref)
    if not os.path.exists(ref_path):
        die("no diffconfigs/%s.  --reference takes a diffconfig name, not a device name;"
            " available: %s" % (ref, ", ".join(sorted(os.listdir(os.path.join(root, "diffconfigs"))))))
    ref_conf = open(ref_path).read()
    dev_sym = "CONFIG_TARGET_msm89xx_msm8916_DEVICE_%s" % ref_dev
    if dev_sym + "=y" not in ref_conf:
        die("diffconfigs/%s does not enable %s" % (ref, dev_sym))
    # A board's diffconfig is now only a delta over msm89xx/diffconfig-common:
    # everything shared (packages, =m block, option symbols) is inherited by
    # composition, so the new board needs just its device selector.  Copying
    # the reference file would drag its board-specific extras along.
    conf = ("# %s -- per-board delta over msm89xx/diffconfig-common.\n"
            "# Only the symbols that differ from the shared config live here;\n"
            "# compose with scripts/compose-diffconfig.sh (build.sh does this).\n"
            "CONFIG_TARGET_msm89xx_msm8916_DEVICE_generic-%s=y\n" % (slug, slug))

    patch = make_patch(dts_name, body)
    p801 = os.path.join(root, "msm89xx/patches/801-arm64-dts-qcom-add-devices-makefile.patch")
    p801_new = add_to_801(open(p801).read(), dts_name)
    byml = os.path.join(root, ".github/workflows/build.yml")
    byml_new = add_to_build_yml(open(byml).read(), slug)

    _, packages = device_block(slug, info, args.vendor, ref_dev, gpt_tot)

    manifest = manifest_doc(slug, info, args.vendor, root, ref, packages)
    os.makedirs(os.path.join(root, "msm89xx/patches"), exist_ok=True)
    os.makedirs(os.path.join(root, "msm89xx/boards"), exist_ok=True)
    open(diffconfig, "w").write(conf)
    open(os.path.join(root, "msm89xx/boards", slug + ".json"), "w").write(
        json.dumps(manifest, indent=2) + "\n")
    open(os.path.join(root, "msm89xx/patches", patch_name), "w").write(patch)
    open(p801, "w").write(p801_new)
    open(byml, "w").write(byml_new)

    profile_gen = os.path.join(root, "scripts/board-profiles.py")
    if not os.path.exists(profile_gen):
        die("missing scripts/board-profiles.py; cannot generate the device block")
    if subprocess.run([sys.executable, profile_gen, "--root", root, "write"]).returncode != 0:
        die("could not regenerate the board profile database and device blocks")

    extra = registration_rows(root, slug, info, args.maintainer,
                              patch_no, patch_name) if args.maintainer else []
    print("\nwrote %d files" % (7 + len(extra)))

    # ./build.sh guard compares tracked sources with the *live* OpenWrt tree.
    # This tool only touches tracked sources, so that guard always reports
    # drift here; the board harness is the validation that applies to a port.
    if not args.no_validate:
        harness = os.path.join(root, "tests/board-profile/run.sh")
        if os.path.exists(harness) and subprocess.run([harness], cwd=root).returncode != 0:
            die("board harness failed; fix the failures above, then commit by hand")
        if os.path.exists(profile_gen) and subprocess.run(
                [sys.executable, profile_gen, "--root", root, "check"]).returncode != 0:
            die("board profile check failed; fix the failures above, then commit by hand")

    if args.no_branch:
        return
    staged = ["diffconfigs/" + slug, "msm89xx/boards/" + slug + ".json",
              "msm89xx/base-files/usr/share/board-profiles.sh",
              "msm89xx/image/msm8916.mk",
              "msm89xx/patches", ".github/workflows/build.yml"] + extra
    subprocess.run(["git", "add"] + staged, cwd=root, check=True)
    subprocess.run(["git", "commit", "-m", "board: add %s support" % slug],
                   cwd=root, check=True)
    print("\ncommitted on test/%s" % slug)
    print("next: tests/board-profile/signoff.sh, then push and open a PR")


if __name__ == "__main__":
    main()
