#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-only
"""Board manifest validation and runtime profile generation.

``msm89xx/boards/<alias>.json`` is the board manifest.  It is the single
place for board identity, runtime capabilities and the boot/GPT facts that
used to be repeated in several files.

Commands:
  check      validate every manifest against the build tree and verify that
             the generated shell database and msm8916.mk device blocks are
             up to date
  write      validate and regenerate both generated outputs
  generate   print the generated shell database to stdout
"""

import argparse
import difflib
import glob
import json
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
MANIFEST_DIR = "msm89xx/boards"
PROFILE_DB = "msm89xx/base-files/usr/share/board-profiles.sh"
MK = "msm89xx/image/msm8916.mk"
PATCH_DIR = "msm89xx/patches"
DIFFCONFIG_DIR = "diffconfigs"
SIM_SELECT = "msm89xx/base-files/etc/init.d/sim-select"
FIRMWARE_GEN = "msm89xx/image/generate_firmware.sh"

KNOWN_FEATURES = {
    "battery",
    "lcd",
    "voice",
    "ap_ims",
    "qmi_raw",
    "qmi_utils",
    "qcom_time",
    "sim_hotplug",
    "sim_select",
    "modem_autoconnect",
    "modem_factory_mode_fix",
    "modem_keepalive",
    "pwrkey_hold_actions",
}

PACKAGE_FEATURES = [
    ("luci-app-battery", "battery"),
    ("lcd-dashboard", "lcd"),
    ("ufi-voice", "voice"),
    ("qmi-raw", "qmi_raw"),
    ("qmi-utils", "qmi_utils"),
    ("qcom-time-daemon", "qcom_time"),
]

REQUIRED_KEYS = {
    "schema",
    "alias",
    "device",
    "vendor",
    "model",
    "dts",
    "compatibles",
    "packages",
    "features",
    "gpt",
    "boot",
}
ALLOWED_KEYS = REQUIRED_KEYS | {"runtime", "cmdline", "notes", "autodetect"}

MK_BEGIN = "# BEGIN generated device blocks (scripts/board-profiles.py)"
MK_END = "# END generated device blocks"

RUNTIME_FIELDS = (
    "lcd_colour_order",
    "lcd_icon_set",
    "lcd_timeout",
    "lcd_level",
    "lcd_layout",
    "lcd_tile1",
    "lcd_tile2",
    "lcd_tile3",
    "lcd_tile4",
)


def q(value):
    return "'" + value.replace("'", "'\\''") + "'"


def read(path):
    with open(path, "r", encoding="utf-8") as fh:
        return fh.read()


def parse_mk_blocks(root):
    """Return {device: {VAR: value}} from the device definitions in msm8916.mk."""
    text = read(os.path.join(root, MK))
    blocks = {}
    for match in re.finditer(r"^define Device/(\S+)\n(.*?)^endef", text, re.S | re.M):
        dev, body = match.group(1), match.group(2)
        fields = {}
        lines = body.splitlines()
        i = 0
        while i < len(lines):
            hit = re.match(r"\s*([A-Z0-9_]+)\s*:?=\s*(.*)", lines[i])
            if hit:
                key, val = hit.group(1), hit.group(2).strip()
                while val.endswith("\\"):
                    i += 1
                    val = val[:-1].strip() + " " + lines[i].strip()
                fields[key] = val
            i += 1
        fields["_raw"] = body
        blocks[dev] = fields
    return blocks


def load_manifests(root):
    manifests = {}
    errors = []
    files = sorted(glob.glob(os.path.join(root, MANIFEST_DIR, "*.json")))
    for path in files:
        alias = os.path.splitext(os.path.basename(path))[0]
        try:
            with open(path, "r", encoding="utf-8") as fh:
                doc = json.load(fh)
        except Exception as exc:
            errors.append("%s: invalid JSON: %s" % (path, exc))
            continue
        if not isinstance(doc, dict):
            errors.append("%s: manifest must be a JSON object" % path)
            continue
        if doc.get("alias") != alias:
            errors.append("%s: alias %r does not match filename %r" % (path, doc.get("alias"), alias))
        if alias in manifests:
            errors.append("%s: duplicate alias %s" % (path, alias))
            continue
        manifests[alias] = doc
    return manifests, errors, files


def dts_file_path(root, dts):
    # Board DTS files live in the stock OpenWrt layout under files/, not
    # as kernel patches (see the config patch).  Fall back to the patch
    # form for boards that still ship that way.
    path = os.path.join(root, "msm89xx/files/arch/arm64/boot/dts/qcom",
                        "%s.dts" % dts)
    return path if os.path.isfile(path) else None


def dts_creator(root, dts):
    path = dts_file_path(root, dts)
    if path:
        return path, read(path)
    want = "arch/arm64/boot/dts/qcom/%s.dts" % dts
    for path in sorted(glob.glob(os.path.join(root, PATCH_DIR, "*.patch"))):
        text = read(path)
        if re.search(r"^--- /dev/null\s*\n\+\+\+ b/" + re.escape(want) + r"$", text, re.M):
            return path, text
    return None, None


def dts_touches(root, dts):
    path = dts_file_path(root, dts)
    if path:
        return [(path, read(path))]
    want = "%s.dts" % dts
    hits = []
    for path in sorted(glob.glob(os.path.join(root, PATCH_DIR, "*.patch"))):
        text = read(path)
        if re.search(r"^(?:---|\+\+\+) [ab]/arch/arm64/boot/dts/qcom/" + re.escape(want) + r"$", text, re.M):
            hits.append((path, text))
    return hits


def validate_manifest(alias, doc, root, mk, errors, check_mk=True):
    def err(msg):
        errors.append("boards/%s.json: %s" % (alias, msg))

    keys = set(doc)
    missing = REQUIRED_KEYS - keys
    extra = keys - ALLOWED_KEYS
    if missing:
        err("missing keys: %s" % ", ".join(sorted(missing)))
    if extra:
        err("unknown keys: %s" % ", ".join(sorted(extra)))
    if doc.get("schema") != 1:
        err("schema must be 1")
    for key in ("alias", "device", "vendor", "model", "dts"):
        if not isinstance(doc.get(key), str) or not doc.get(key):
            err("%s must be a non-empty string" % key)
    if "notes" in doc:
        if not isinstance(doc["notes"], list) or any(
                not isinstance(n, str) for n in doc["notes"]):
            err("notes must be a list of strings")

    compats = doc.get("compatibles")
    if not isinstance(compats, list) or not compats or any(not isinstance(c, str) or not c or " " in c for c in compats):
        err("compatibles must be a non-empty list of strings without spaces")
        compats = []
    elif len(set(compats)) != len(compats):
        err("compatibles contains duplicates")

    packages = doc.get("packages")
    if not isinstance(packages, list) or any(not isinstance(p, str) or not p for p in packages):
        err("packages must be a non-empty list of strings")
        packages = []
    elif len(set(packages)) != len(packages):
        err("packages contains duplicates")

    features = doc.get("features")
    if not isinstance(features, list) or any(not isinstance(f, str) for f in features):
        err("features must be a list of strings")
        features = []
    else:
        unknown = set(features) - KNOWN_FEATURES
        if unknown:
            err("unknown features: %s" % ", ".join(sorted(unknown)))
        if len(set(features)) != len(features):
            err("features contains duplicates")
        if "ap_ims" in features and "battery" in features:
            err("feature ap_ims must not be combined with battery: battery boards use the modem's native IMS stack")

    gpt = doc.get("gpt")
    if not isinstance(gpt, dict) or not {"sectors", "recovery"} <= set(gpt) or \
            not set(gpt) <= {"sectors", "recovery", "extra_sizes"}:
        err("gpt must contain sectors and recovery (optional extra_sizes)")
    else:
        if not isinstance(gpt["sectors"], int) or gpt["sectors"] <= 0:
            err("gpt.sectors must be a positive integer")
        if not isinstance(gpt["recovery"], bool):
            err("gpt.recovery must be a boolean")
        extra = gpt.get("extra_sizes", [])
        if not isinstance(extra, list) or any(
                not isinstance(n, int) or n <= 0 for n in extra):
            err("gpt.extra_sizes must be a list of positive integers")

    boot = doc.get("boot")
    boot_keys = {"key_kind", "key_gpio", "key_active_low", "failover", "keep_stock_sbl1_rpm"}
    if not isinstance(boot, dict) or set(boot) != boot_keys:
        err("boot must contain %s" % ", ".join(sorted(boot_keys)))
    else:
        if boot["key_kind"] not in ("none", "recovery", "edl"):
            err("boot.key_kind must be none, recovery or edl")
        if boot["key_kind"] == "none":
            if boot["key_gpio"] is not None:
                err("boot.key_gpio must be null when key_kind is none")
        else:
            if not isinstance(boot["key_gpio"], int) or not 0 <= boot["key_gpio"] <= 121:
                err("boot.key_gpio must be a TLMM GPIO number")
        if not isinstance(boot["key_active_low"], bool):
            err("boot.key_active_low must be a boolean")
        if boot["failover"] not in ("fastboot", "recovery"):
            err("boot.failover must be fastboot or recovery")
        if not isinstance(boot["keep_stock_sbl1_rpm"], bool):
            err("boot.keep_stock_sbl1_rpm must be a boolean")
        elif boot["keep_stock_sbl1_rpm"] is not True:
            err("boot.keep_stock_sbl1_rpm must be true: all boards keep the unit's stock sbl1 and rpm")

    if isinstance(gpt, dict) and isinstance(gpt.get("recovery"), bool) and \
            isinstance(boot, dict) and boot.get("failover") in ("fastboot", "recovery"):
        want_failover = "recovery" if gpt["recovery"] else "fastboot"
        if boot["failover"] != want_failover:
            err("boot.failover must be %s when gpt.recovery is %s" % (
                want_failover, str(gpt["recovery"]).lower()))

    runtime_doc = doc.get("runtime", {})
    if not isinstance(runtime_doc, dict):
        err("runtime must be an object")
    else:
        for key, val in runtime_doc.items():
            if key not in RUNTIME_FIELDS:
                err("unknown runtime field %r" % key)
            elif isinstance(val, bool) or not isinstance(val, (str, int)):
                err("runtime.%s must be a string or integer" % key)
            elif key in ("lcd_timeout", "lcd_level") and not str(val).isdigit():
                err("runtime.%s must be a positive integer" % key)

    # Manifest <-> diffconfigs.
    diffconfig = os.path.join(root, DIFFCONFIG_DIR, alias)
    if not os.path.isfile(diffconfig):
        err("missing diffconfigs/%s" % alias)
    else:
        selected = re.findall(r"^CONFIG_TARGET_msm89xx_msm8916_DEVICE_(\S+)=y$", read(diffconfig), re.M)
        if selected != [doc.get("device")]:
            err("diffconfig selects %r, manifest device is %r" % (selected, doc.get("device")))

    if isinstance(packages, list) and isinstance(features, list):
        for pkg, feat in PACKAGE_FEATURES:
            if (pkg in packages) != (feat in features):
                err("feature %s must match DEVICE_PACKAGES entry %s" % (feat, pkg))

    if "cmdline" in doc and (not isinstance(doc["cmdline"], str) or not doc["cmdline"]):
        err("cmdline must be a non-empty string")

    if "autodetect" in doc:
        auto = doc["autodetect"]
        if not isinstance(auto, dict) or not auto or not set(auto) <= {"cmdline", "bootloader", "device"}:
            err("autodetect must be a non-empty object with cmdline/bootloader/device")
        elif any(not isinstance(v, str) or not v for v in auto.values()):
            err("autodetect values must be non-empty strings")

    device = doc.get("device")
    fields = mk.get(device) if check_mk else None
    if check_mk:
        if not fields:
            err("msm8916.mk has no Device/%s block" % device)
        else:
            if doc.get("vendor") != fields.get("DEVICE_VENDOR"):
                err("vendor %r != DEVICE_VENDOR %r" % (doc.get("vendor"), fields.get("DEVICE_VENDOR")))
            if doc.get("model") != fields.get("DEVICE_MODEL"):
                err("model %r != DEVICE_MODEL %r" % (doc.get("model"), fields.get("DEVICE_MODEL")))
            if "cmdline" in doc:
                if isinstance(doc["cmdline"], str) and doc["cmdline"] and \
                        fields.get("CMDLINE") != '"%s"' % doc["cmdline"]:
                    err("cmdline %r != msm8916.mk CMDLINE %r" % (doc["cmdline"], fields.get("CMDLINE")))
            elif fields.get("CMDLINE"):
                err("msm8916.mk sets CMDLINE but manifest has no cmdline field")
            expected_dts = fields.get("DEVICE_DTS") or ("msm8916-" + device)
            if doc.get("dts") != expected_dts:
                err("dts %r != effective DEVICE_DTS %r" % (doc.get("dts"), expected_dts))
            expected_compats = fields.get("SUPPORTED_DEVICES", "").split()
            if compats != expected_compats:
                err("compatibles %r != SUPPORTED_DEVICES %r" % (compats, expected_compats))

            base = mk.get("msm8916", {})
            if isinstance(gpt, dict):
                expected_sectors = int(fields.get("GPT_TOT_SECTORS", base.get("GPT_TOT_SECTORS", "7569408")))
                expected_recovery = fields.get("GPT_RECOVERY", base.get("GPT_RECOVERY", "0")) == "1"
                if gpt.get("sectors") != expected_sectors:
                    err("gpt.sectors %r != effective %r" % (gpt.get("sectors"), expected_sectors))
                if gpt.get("recovery") != expected_recovery:
                    err("gpt.recovery %r != effective %r" % (gpt.get("recovery"), expected_recovery))
                raw_extra = sorted({
                    int(m.group(1)) for m in re.finditer(
                        r"ARTIFACT/squashfs-gpt-(\d+)\.bin\s*:=\s*generate-squashfs-gpt-size\s+(\d+)",
                        fields.get("_raw", ""))
                    if m.group(1) == m.group(2) and int(m.group(1)) != expected_sectors
                })
                if gpt.get("extra_sizes", []) != raw_extra:
                    err("gpt.extra_sizes %r != msm8916.mk artifacts %r" % (gpt.get("extra_sizes", []), raw_extra))

            mk_packages = fields.get("DEVICE_PACKAGES", "").split()
            if packages != mk_packages:
                err("packages %r != DEVICE_PACKAGES %r" % (packages, mk_packages))

    dts = doc.get("dts")
    if not isinstance(dts, str) or not dts:
        return
    creator, creator_text = dts_creator(root, dts)
    if creator:
        compat = None
        for line in creator_text.splitlines():
            hit = re.match(r'^\+\s*compatible\s*=\s*"([^"]+)"', line)
            if hit:
                compat = hit.group(1)
                break
        if compat and compats and compat != compats[0]:
            err("first DTS compatible %r != manifest compatible %r" % (compat, compats[0]))
        want_dtb = dts + ".dtb"
        registered = False
        for path in glob.glob(os.path.join(root, PATCH_DIR, "*.patch")):
            for line in read(path).splitlines():
                if line.startswith("+dtb-") and re.search(r"(?:^|\s)" + re.escape(want_dtb) + r"\s*$", line):
                    registered = True
                    break
            if registered:
                break
        if not registered:
            # In the files/ layout the DTB is built from the Device block's
            # DEVICE_DTS / STICK_BOOT_DTS list in msm8916.mk, not from a
            # dtb- line in a kernel patch.
            mk_path = os.path.join(root, "msm89xx/image/msm8916.mk")
            if os.path.isfile(mk_path) and re.search(
                    r"(?:^|\s)" + re.escape(dts) + r"(?:\s|$)",
                    read(mk_path), re.M):
                registered = True
        if not registered:
            err("%s.dts is added by %s but %s is not registered in a dtb- line" % (dts, os.path.basename(creator), want_dtb))

    touches = dts_touches(root, dts)
    dts_text = "\n".join(text for _, text in touches)
    has_sim_hotplug = bool(re.search(r"sim_hotplug", dts_text))
    if isinstance(features, list) and ("sim_hotplug" in features) != has_sim_hotplug:
        err("feature sim_hotplug must match the %s DTS" % dts)

    has_sim_select = bool(re.search(r'label\s*=\s*"sim_hotdet_gpio"', dts_text))
    if isinstance(features, list) and ("sim_select" in features) != has_sim_select:
        err("feature sim_select must match the %s SIM switch GPIOs" % dts)


def validate_all(root, check_mk=True):
    manifests, errors, files = load_manifests(root)
    if not files:
        errors.append("no manifests found under %s" % MANIFEST_DIR)
    mk = parse_mk_blocks(root) if check_mk else {}

    diffconfigs = sorted(os.path.basename(p) for p in glob.glob(os.path.join(root, DIFFCONFIG_DIR, "*")))
    for alias in diffconfigs:
        if alias not in manifests:
            errors.append("diffconfigs/%s has no %s/%s.json manifest" % (alias, MANIFEST_DIR, alias))
    for alias in manifests:
        if alias not in diffconfigs:
            errors.append("%s/%s.json has no diffconfigs/%s" % (MANIFEST_DIR, alias, alias))
        validate_manifest(alias, manifests[alias], root, mk, errors, check_mk)

    return manifests, errors


def generate_shell(manifests):
    lines = [
        "#!/bin/sh",
        "# Generated from msm89xx/boards/*.json by scripts/board-profiles.py.",
        "# Do not edit by hand.",
        "",
        "# Resolve a board profile by its compatible string and board_name.",
        "board_profile_load() {",
        "    BP_NAME=''",
        "    BP_DEVICE=''",
        "    BP_VENDOR=''",
        "    BP_MODEL=''",
        "    BP_DTS=''",
        "    BP_COMPATIBLES=''",
        "    BP_PACKAGES=''",
        "    BP_FEATURES=''",
        "    BP_GPT_SECTORS=''",
        "    BP_GPT_RECOVERY=''",
        "    BP_HOSTNAME=''",
        "    BP_BOOT_KEY_KIND=''",
        "    BP_BOOT_KEY_GPIO=''",
        "    BP_BOOT_KEY_ACTIVE_LOW=''",
        "    BP_BOOT_FAILOVER=''",
        "    BP_KEEP_STOCK_SBL1_RPM=''",
    ]
    lines += ["    BP_RUNTIME_%s=''" % field.upper() for field in RUNTIME_FIELDS]
    lines += [
        "    case \"$1\" in",
    ]
    for alias in sorted(manifests):
        doc = manifests[alias]
        patterns = "|".join(q(c) for c in doc.get("compatibles", []))
        if not patterns:
            continue
        lines.append("        %s)" % patterns)
        lines.append("            BP_NAME=%s" % q(doc.get("alias", alias)))
        lines.append("            BP_DEVICE=%s" % q(doc.get("device", "")))
        lines.append("            BP_VENDOR=%s" % q(doc.get("vendor", "")))
        lines.append("            BP_MODEL=%s" % q(doc.get("model", "")))
        lines.append("            BP_DTS=%s" % q(doc.get("dts", "")))
        lines.append("            BP_COMPATIBLES=%s" % q(" ".join(doc.get("compatibles", []))))
        lines.append("            BP_PACKAGES=%s" % q(" ".join(doc.get("packages", []))))
        lines.append("            BP_FEATURES=%s" % q(" ".join(sorted(doc.get("features", [])))))
        gpt = doc.get("gpt", {})
        boot = doc.get("boot", {})
        lines.append("            BP_GPT_SECTORS=%s" % q(str(gpt.get("sectors", ""))))
        lines.append("            BP_GPT_RECOVERY=%s" % q("1" if gpt.get("recovery") else "0"))
        compat0 = (doc.get("compatibles") or [""])[0]
        lines.append("            BP_HOSTNAME=%s" % q(compat0.split(",", 1)[0]))
        lines.append("            BP_BOOT_KEY_KIND=%s" % q(boot.get("key_kind", "none")))
        gpio = boot.get("key_gpio")
        lines.append("            BP_BOOT_KEY_GPIO=%s" % q("" if gpio is None else str(gpio)))
        lines.append("            BP_BOOT_KEY_ACTIVE_LOW=%s" % q("1" if boot.get("key_active_low") else "0"))
        default_failover = "recovery" if gpt.get("recovery") else "fastboot"
        lines.append("            BP_BOOT_FAILOVER=%s" % q(boot.get("failover", default_failover)))
        lines.append("            BP_KEEP_STOCK_SBL1_RPM=%s" % q("1" if boot.get("keep_stock_sbl1_rpm") else "0"))
        runtime_doc = doc.get("runtime", {}) if isinstance(doc.get("runtime"), dict) else {}
        for field in RUNTIME_FIELDS:
            lines.append("            BP_RUNTIME_%s=%s" % (
                field.upper(), q(str(runtime_doc.get(field, "")))))
        lines.append("            return 0")
        lines.append("            ;;")
    lines += [
        "    esac",
        "    return 1",
        "}",
        "",
    ]
    return "\n".join(lines)


def check_generated(root, manifests):
    errors = []
    path = os.path.join(root, PROFILE_DB)
    expected = generate_shell(manifests)
    if not os.path.isfile(path):
        errors.append("%s is missing; run scripts/board-profiles.py write" % PROFILE_DB)
    else:
        actual = read(path)
        if actual != expected:
            diff = "".join(difflib.unified_diff(
                actual.splitlines(keepends=True),
                expected.splitlines(keepends=True),
                fromfile=PROFILE_DB,
                tofile="generated",
            ))
            errors.append("%s is out of date; run scripts/board-profiles.py write\n%s" % (PROFILE_DB, diff))
    mk_path = os.path.join(root, MK)
    if not os.path.isfile(mk_path):
        errors.append("%s is missing" % MK)
        return errors
    text = read(mk_path)
    start = text.find(MK_BEGIN)
    end = text.find(MK_END)
    if start < 0 or end < 0 or end < start:
        errors.append("%s is missing generated device-block markers" % MK)
        return errors
    actual = text[start + len(MK_BEGIN):end].strip("\n")
    expected = render_device_blocks(manifests).rstrip("\n")
    if actual != expected:
        diff = "".join(difflib.unified_diff(
            actual.splitlines(keepends=True),
            expected.splitlines(keepends=True),
            fromfile=MK + " (generated section)",
            tofile="generated",
        ))
        errors.append("%s generated device blocks are out of date; run scripts/board-profiles.py write\n%s" % (MK, diff))
    return errors


def print_errors(errors):
    for line in errors:
        print("board-profiles: %s" % line, file=sys.stderr)


def cmd_check(root):
    manifests, errors = validate_all(root)
    if not errors:
        errors.extend(check_generated(root, manifests))
    if errors:
        print_errors(errors)
        return 1
    print("board-profiles: %d boards valid" % len(manifests))
    return 0


def write_mk_blocks(root, manifests):
    path = os.path.join(root, MK)
    text = read(path)
    start = text.find(MK_BEGIN)
    end = text.find(MK_END)
    if start < 0 or end < 0 or end < start:
        raise ValueError("%s is missing generated device-block markers" % MK)
    body = "\n" + render_device_blocks(manifests).rstrip("\n") + "\n"
    new = text[:start + len(MK_BEGIN)] + body + text[end:]
    with open(path, "w", encoding="utf-8") as fh:
        fh.write(new)


def cmd_write(root):
    manifests, errors = validate_all(root, check_mk=False)
    if errors:
        print_errors(errors)
        return 1
    path = os.path.join(root, PROFILE_DB)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8") as fh:
        fh.write(generate_shell(manifests))
    os.chmod(path, 0o644)
    try:
        write_mk_blocks(root, manifests)
    except ValueError as exc:
        print("board-profiles: %s" % exc, file=sys.stderr)
        return 1
    manifests, errors = validate_all(root, check_mk=True)
    if not errors:
        errors.extend(check_generated(root, manifests))
    if errors:
        print_errors(errors)
        return 1
    print("board-profiles: wrote %s and %s device blocks (%d boards)" % (
        PROFILE_DB, MK, len(manifests)))
    return 0


def cmd_generate(root):
    manifests, errors = validate_all(root)
    if errors:
        cmd_check(root)
        return 1
    sys.stdout.write(generate_shell(manifests))
    return 0


def render_device_blocks(manifests):
    out = []
    all_dts = " ".join(manifests[alias]["dts"] for alias in sorted(manifests))
    all_compatibles = " ".join(
        c for alias in sorted(manifests)
        for c in manifests[alias].get("compatibles", [])
    )
    out.append("STICK_BOOT_DTS := %s\n" % all_dts)
    out.append("STICK_SUPPORTED_DEVICES := %s\n" % all_compatibles)
    out.append("$(foreach dts,$(STICK_BOOT_DTS),"
               "$(eval $(call Device/Build/dtb,$(dts),$(DTS_DIR)/qcom,$(dts))))\n")
    for alias in sorted(manifests):
        doc = manifests[alias]
        gpt = doc["gpt"]
        lines = [
            "define Device/%s" % doc["device"],
            "\t$(Device/msm8916)",
        ]
        for note in doc.get("notes", []):
            lines.append("\t# %s" % note)
        lines += [
            "\tDEVICE_VENDOR := %s" % doc["vendor"],
            "\tDEVICE_MODEL := %s" % doc["model"],
            "\tDEVICE_DTS := %s" % doc["dts"],
            "\tSUPPORTED_DEVICES := %s" % " ".join(doc["compatibles"]),
            "\tFILESYSTEMS := squashfs",
            "\tGPT_TOT_SECTORS := %d" % gpt["sectors"],
        ]
        if gpt.get("recovery"):
            lines.append("\tGPT_RECOVERY := 1")
        if "cmdline" in doc:
            lines.append("\tCMDLINE := \"%s\"" % doc["cmdline"])
        pkgs = doc["packages"]
        first = "\tDEVICE_PACKAGES := "
        cont = "\t\t"
        cur = first
        pkg_lines = []
        for pkg in pkgs:
            if len(cur) + len(pkg) + 1 > 78 and cur.strip() != "DEVICE_PACKAGES :=":
                pkg_lines.append(cur + "\\")
                cur = cont + pkg + " "
            else:
                cur += pkg + " "
        pkg_lines.append(cur.rstrip())
        lines.extend(pkg_lines)
        for size in gpt.get("extra_sizes", []):
            lines.extend([
                "\tARTIFACTS += squashfs-gpt-%d.bin" % size,
                "\tARTIFACT/squashfs-gpt-%d.bin := generate-squashfs-gpt-size %d" % (size, size),
            ])
        lines += ["endef", "TARGET_DEVICES += %s" % doc["device"], ""]
        out.append("\n".join(lines))
    return "\n".join(out)


def dts_quote(value):
    return '"' + value.replace("\\", "\\\\").replace('"', '\\"') + '"'


def render_lk2nd_dts(root, manifests):
    mk = parse_mk_blocks(root)
    base_cmdline = mk.get("msm8916", {}).get("CMDLINE", "").strip()
    if base_cmdline.startswith('"') and base_cmdline.endswith('"'):
        base_cmdline = base_cmdline[1:-1]
    lines = [
        "// SPDX-License-Identifier: BSD-3-Clause",
        "// Generated from msm89xx/boards/*.json by scripts/board-profiles.py.",
        "// Do not edit by hand.",
        "#include <skeleton64.dtsi>",
        "#include <lk2nd.dtsi>",
        "",
        "/ {",
        "\tqcom,msm-id = <QCOM_ID_MSM8916 0>;",
        "\tqcom,board-id = <QCOM_BOARD_ID_MTP 0x100>;",
        "};",
        "",
        "&lk2nd {",
    ]
    for alias in sorted(manifests):
        doc = manifests[alias]
        cmdline = doc.get("cmdline", base_cmdline)
        lines += [
            "\t%s {" % alias,
            "\t\tmodel = %s;" % dts_quote(doc["model"]),
            "\t\tcompatible = %s;" % ", ".join(dts_quote(c) for c in doc["compatibles"]),
            "\t\tlk2nd,dtb-files = %s;" % dts_quote(doc["dts"]),
            "\t\tlk2nd,cmdline = %s;" % dts_quote(cmdline),
        ]
        auto = doc.get("autodetect", {})
        for key in ("bootloader", "cmdline", "device"):
            if key in auto:
                lines.append("\t\tlk2nd,match-%s = %s;" % (key, dts_quote(auto[key])))
        boot = doc.get("boot", {})
        if boot.get("key_kind") in ("recovery", "edl"):
            flags = "GPIO_ACTIVE_LOW | GPIO_PULL_UP" if boot.get("key_active_low") \
                else "GPIO_ACTIVE_HIGH | GPIO_PULL_DOWN"
            lines += [
                "\t\tlk2nd,boot-key = %s;" % dts_quote(boot["key_kind"]),
                "\t\tlk2nd,boot-key-gpios = <&tlmm %d (%s)>;" % (boot["key_gpio"], flags),
            ]
        failover = boot.get("failover",
                            "recovery" if doc.get("gpt", {}).get("recovery") else "fastboot")
        lines.append("\t\tlk2nd,failover = \"%s\";" % failover)
        lines += ["\t};"]
    lines += ["};", ""]
    return "\n".join(lines)


def cmd_lk2nd_dts(root):
    manifests, errors = validate_all(root)
    if errors:
        cmd_check(root)
        return 1
    sys.stdout.write(render_lk2nd_dts(root, manifests))
    return 0


def cmd_device_mk(root):
    manifests, errors = validate_all(root)
    if errors:
        cmd_check(root)
        return 1
    sys.stdout.write(render_device_blocks(manifests))
    return 0


def merge_diffconfig_values(root, manifests):
    """Merge per-board diffconfigs into one multi-device config."""
    order = []
    values = {}
    raw_keys = ("CONFIG_TARGET_msm89xx_msm8916_DEVICE_", "CONFIG_TARGET_DEVICE_msm89xx_msm8916_DEVICE_")
    for alias in sorted(manifests):
        path = os.path.join(root, DIFFCONFIG_DIR, alias)
        if not os.path.isfile(path):
            continue
        for line in read(path).splitlines():
            line = line.strip()
            if not line or line.startswith("#") and not line.endswith(" is not set"):
                continue
            m = re.match(r"^# (CONFIG_[A-Za-z0-9_-]+) is not set$", line)
            if m:
                key, val = m.group(1), "n"
            else:
                m = re.match(r"^(CONFIG_[A-Za-z0-9_-]+)=(.*)$", line)
                if not m:
                    continue
                key, val = m.group(1), m.group(2)
            if key.startswith(raw_keys):
                continue
            if key == "CONFIG_TARGET_MULTI_PROFILE":
                continue
            if key not in values:
                order.append(key)
                values[key] = val
                continue
            old = values[key]
            if old == val:
                continue
            rank = {"n": 0, "m": 1, "y": 2}
            if rank.get(val, 1) > rank.get(old, 1):
                values[key] = val
    # A -pkg removal token in any board applies to the shared rootfs too.
    removals = set()
    positives = set()
    for alias in manifests:
        for pkg in manifests[alias].get("packages", []):
            if pkg.startswith("-"):
                removals.add(pkg[1:])
            else:
                positives.add(pkg)
    for pkg in sorted(removals):
        if pkg in positives:
            continue
        key = "CONFIG_PACKAGE_%s" % pkg
        if key not in values:
            order.append(key)
        values[key] = "n"
    lines = ["# Generated by scripts/board-profiles.py diffconfig-all."]
    lines.append("CONFIG_TARGET_MULTI_PROFILE=y")
    lines.append("# CONFIG_TARGET_PER_DEVICE_ROOTFS is not set")
    for alias in sorted(manifests):
        lines.append("CONFIG_TARGET_DEVICE_msm89xx_msm8916_DEVICE_%s=y" % manifests[alias]["device"])
    for key in order:
        val = values[key]
        if val == "n":
            lines.append("# %s is not set" % key)
        else:
            lines.append("%s=%s" % (key, val))
    return "\n".join(lines) + "\n"


def cmd_diffconfig_all(root, out_path):
    manifests, errors = validate_all(root)
    if errors:
        cmd_check(root)
        return 1
    text = merge_diffconfig_values(root, manifests)
    if out_path:
        with open(out_path, "w", encoding="utf-8") as fh:
            fh.write(text)
    else:
        sys.stdout.write(text)
    return 0


def cmd_packages(root, board):
    manifests, errors = validate_all(root)
    if errors:
        cmd_check(root)
        return 1
    if board:
        if board not in manifests:
            print("board-profiles: unknown board %r" % board, file=sys.stderr)
            return 1
        for pkg in manifests[board].get("packages", []):
            print(pkg)
        return 0
    selected = set()
    for alias in manifests:
        for pkg in manifests[alias].get("packages", []):
            if pkg.startswith("-"):
                selected.discard(pkg[1:])
            else:
                selected.add(pkg)
    for pkg in sorted(selected):
        print(pkg)
    return 0


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", default=ROOT, help="repository root")
    sub = parser.add_subparsers(dest="cmd", required=True)
    sub.add_parser("check", help="validate manifests and generated profile database")
    sub.add_parser("write", help="regenerate the runtime profile database")
    sub.add_parser("generate", help="print the generated profile database")
    pkg = sub.add_parser("packages", help="print a board package list or the shared union")
    pkg.add_argument("--board", help="print this board's packages instead of the union")
    sub.add_parser("device-mk", help="render OpenWrt Device blocks from the manifests")
    sub.add_parser("lk2nd-dts", help="render the lk2nd control DTS from the manifests")
    allcfg = sub.add_parser("diffconfig-all", help="emit a merged multi-device diffconfig")
    allcfg.add_argument("--out", help="write to this file instead of stdout")
    args = parser.parse_args()
    root = os.path.abspath(args.root)
    if args.cmd == "check":
        return cmd_check(root)
    if args.cmd == "write":
        return cmd_write(root)
    if args.cmd == "device-mk":
        return cmd_device_mk(root)
    if args.cmd == "lk2nd-dts":
        return cmd_lk2nd_dts(root)
    if args.cmd == "diffconfig-all":
        return cmd_diffconfig_all(root, args.out)
    if args.cmd == "packages":
        return cmd_packages(root, args.board)
    return cmd_generate(root)


if __name__ == "__main__":
    sys.exit(main())
