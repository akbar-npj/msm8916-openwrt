#!/usr/bin/env python3
"""Offline tests for lcd-reader, missed-call capture and power-button paging."""
import importlib.util
from importlib.machinery import SourceFileLoader
import os
import pathlib
import shutil
import subprocess
import sys
import tempfile
import threading
import types

sys.dont_write_bytecode = True

ROOT = pathlib.Path(sys.argv[1]).resolve()
READER_SRC = ROOT / "packages/ufi-voice/files/lcd-reader"
VOICED_SRC = ROOT / "packages/ufi-voice/files/ufi-voiced"
HANDLER_SRC = ROOT / "msm89xx/base-files/etc/rc.button/power"

checks = 0
failures = 0


def check(cond, label, detail=""):
    global checks, failures
    checks += 1
    if cond:
        print("  ok  ", label)
    else:
        failures += 1
        print("  FAIL", label, detail)


def parse_reader(path):
    values = {}
    for line in path.read_text().splitlines():
        if "=" in line:
            key, value = line.split("=", 1)
            values[key] = value
    return values


def main():
    with tempfile.TemporaryDirectory(prefix="lcd-reader-") as raw:
        tmp = pathlib.Path(raw)
        run = tmp / "run"
        run.mkdir()
        fb = tmp / "fb"
        fb.write_bytes(b"\0")
        missed = tmp / "missed-calls"
        control_log = tmp / "control.log"
        control_log.write_text("")

        mmcli = tmp / "mmcli"
        mmcli.write_text('''#!/usr/bin/env python3
import json, os, sys
with open(os.environ["FAKE_MMCLI_DATA"]) as fh:
    data = json.load(fh)
args = sys.argv[1:]
if "--messaging-list-sms" in args:
    print(data.get("list", ""))
    sys.exit(0)
if "-s" in args and "-K" in args:
    sid = args[args.index("-s") + 1]
    print(data.get("sms", {}).get(sid, ""))
    sys.exit(0)
sys.exit(1)
''')
        mmcli.chmod(0o755)
        control = tmp / "lcd-control"
        control.write_text('#!/bin/sh\necho "$*" >> "%s"\nexit 0\n' % control_log)
        control.chmod(0o755)
        dashboard = tmp / "lcd-dashboard"
        dashboard.write_text("#!/bin/sh\nexit 0\n")
        dashboard.chmod(0o755)
        data_path = tmp / "mmcli.json"
        data_path.write_text('{"list": "", "sms": {}}')

        env = os.environ.copy()
        env.update(
            LCD_DASHBOARD_RUN=str(run),
            UFIVOICE_MISSED_FILE=str(missed),
            LCD_DASHBOARD_FB=str(fb),
            LCD_CONTROL_BIN=str(control),
            LCD_DASHBOARD_BIN=str(dashboard),
            MMCLI_BIN=str(mmcli),
            FAKE_MMCLI_DATA=str(data_path),
        )

        # Import lcd-reader after env is set so its path constants match.
        saved_env = {key: os.environ.get(key) for key in env}
        os.environ.update({key: env[key] for key in (
            "LCD_DASHBOARD_RUN", "UFIVOICE_MISSED_FILE", "LCD_DASHBOARD_FB",
            "LCD_CONTROL_BIN", "LCD_DASHBOARD_BIN", "MMCLI_BIN",
            "FAKE_MMCLI_DATA")})
        loader = SourceFileLoader("lcd_reader_test", str(READER_SRC))
        spec = importlib.util.spec_from_loader("lcd_reader_test", loader)
        reader = importlib.util.module_from_spec(spec)
        loader.exec_module(reader)

        def run_reader(*args, extra_env=None):
            e = dict(env)
            if extra_env:
                e.update(extra_env)
            return subprocess.run([sys.executable, str(READER_SRC), *args],
                                  env=e, stdout=subprocess.PIPE,
                                  stderr=subprocess.STDOUT, text=True)

        check(run_reader("available").returncode == 0, "reader reports available")
        check(run_reader("active").returncode != 0, "reader starts inactive")

        missed.write_text("1700000200\t31/12 13:00\t+910000000002\n"
                          "1700000100\t31/12 12:00\t+910000000001\n")
        long_text = ("Airtel Update: You are on one of Airtel best packs! " * 5).strip()
        data_path.write_text(__import__("json").dumps({
            "list": ("    /org/freedesktop/ModemManager1/SMS/2 (receiving)\n"
                     "    /org/freedesktop/ModemManager1/SMS/1 (received)\n"
                     "    /org/freedesktop/ModemManager1/SMS/0 (received)\n"),
            "sms": {
                "2": "sms.content.number : AD-650025-P\n"
                     "sms.content.text : --\n"
                     "sms.properties.state : receiving\n"
                     "sms.properties.timestamp : 2026-12-18T17:06:44+05:30\n",
                "1": "sms.content.number : +919812345678\n"
                     "sms.content.text : " + long_text + "\n"
                     "sms.properties.state : received\n"
                     "sms.properties.timestamp : 2026-12-31T01:09:43+05:30\n",
                "0": "sms.content.number : AD-AIRBNK-S\n"
                     "sms.content.text : Rs 35 paid at Banglaore- for **9965\\nIn case of emergency, call NHAI helpline 1033\\nAirtel Payments Bank\n"
                     "sms.properties.state : received\n"
                     "sms.properties.timestamp : 2026-12-29T21:58:19+05:30\n",
            },
        }))
        control_log.write_text("")
        r = run_reader("toggle")
        check(r.returncode == 0, "toggle opens reader", r.stdout)
        check((run / "reader").exists(), "reader file published")
        control_log_text = control_log.read_text()
        check("on" in control_log_text, "opening reader wakes panel")

        titles = []
        footers = []
        all_lines = []
        max_reader_pages = 20
        for _ in range(max_reader_pages):
            if not (run / "reader").exists():
                break
            page = parse_reader(run / "reader")
            titles.append(page.get("title", ""))
            if page.get("footer", "").startswith("1/"):
                footers.append(page["footer"])
            for key, value in page.items():
                if key in ("header", "footer") or key.startswith("line"):
                    check(reader.text_width(value) <= 128,
                          f"reader {key} fits 128px", repr(value))
                if key.startswith("line") and value:
                    all_lines.append(value)
            run_reader("next")
        check(titles[:2] == ["MISSED 1/2", "MISSED 2/2"], "missed calls listed first", titles)
        check(any(title == "SMS 1/3" for title in titles), "newest SMS listed", titles)
        check(any(title == "SMS 3/3" for title in titles), "all SMScount listed", titles)
        check(len(titles) > 5, "long SMS paginates across pages", len(titles))
        check(not (run / "reader").exists(), "next after last page closes reader")
        check(any("In case of emergency" in line for line in all_lines),
              "multi-line SMS body is readable")
        check(any("message not received" in line for line in all_lines),
              "receiving SMS explains missing text")
        check(not (run / "reader.d").exists(), "page cache removed on close")

        # Empty inbox produces a visible placeholder instead of doing nothing.
        missed.unlink()
        data_path.write_text('{"list": "", "sms": {}}')
        run_reader("open")
        page = parse_reader(run / "reader")
        check(page.get("title") == "INBOX", "empty inbox page title")
        check("No SMS or missed calls" in page.get("line1", ""), "empty inbox hint")
        run_reader("close")

        # ufi-voiced missed-call capture: ringing-in without answer is recorded;
        # a call that becomes active is not.
        uv_env = os.environ.copy()
        uv_env["UFIVOICE_MISSED_FILE"] = str(missed)
        os.environ["UFIVOICE_MISSED_FILE"] = str(missed)
        loader2 = SourceFileLoader("ufi_voiced_test", str(VOICED_SRC))
        spec2 = importlib.util.spec_from_loader("ufi_voiced_test", loader2)
        voiced = importlib.util.module_from_spec(spec2)
        loader2.exec_module(voiced)
        voiced.uci = lambda *a, **k: "0"

        def make_mgr(sequence):
            class FakeMM:
                def __init__(self):
                    self.seq = list(sequence)

                def calls(self):
                    return self.seq.pop(0) if self.seq else {}
            mgr = object.__new__(voiced.Manager)
            mgr.mm = FakeMM()
            mgr.lock = threading.RLock()
            mgr.known = {}
            mgr.known_number = {}
            mgr.call = None
            mgr.route = None
            mgr.legs = {}
            mgr.pending_in = {}
            mgr.missed_pending = {}
            mgr.voice_on = False
            mgr.hs = types.SimpleNamespace(connected=False, send=lambda *a: None)
            mgr.bridge = types.SimpleNamespace(leg=None, stop=lambda: None)
            mgr.stop_ringing_for = lambda path: None
            mgr.end_call = lambda: None
            mgr.reroute = lambda: None
            mgr.mode = lambda: "none"
            return mgr

        missed.unlink(missing_ok=True)
        mgr = make_mgr([
            {"/Call/1": {"state": "ringing-in", "direction": "incoming",
                         "number": "+910000000009"}},
            {},
        ])
        mgr.poll()
        mgr.poll()
        lines = missed.read_text().splitlines() if missed.exists() else []
        check(len(lines) == 1 and "+910000000009" in lines[0],
              "unanswered incoming call recorded as missed", lines)

        missed.unlink(missing_ok=True)
        mgr = make_mgr([
            {"/Call/1": {"state": "ringing-in", "direction": "incoming",
                         "number": "+910000000010"}},
            {"/Call/1": {"state": "active", "direction": "incoming",
                         "number": "+910000000010"}},
            {},
        ])
        mgr.poll()
        mgr.poll()
        mgr.poll()
        check(not missed.exists() or not missed.read_text().strip(),
              "answered call is not recorded as missed")

        # record_missed_call prepends and bounds the history.
        missed.unlink(missing_ok=True)
        for i in range(25):
            voiced.record_missed_call("+91%06d" % i)
        lines = missed.read_text().splitlines()
        check(len(lines) == 20 and "+91000024" in lines[0] and "+91000005" in lines[-1],
              "missed-call history is newest-first and capped", (len(lines), lines[:1]))

        # Power-button handler: 3 s hold toggles reader, short press advances
        # while active, and normal short press still toggles the LCD otherwise.
        stub_dir = tmp / "bin"
        stub_dir.mkdir()
        (stub_dir / "logger").write_text("#!/bin/sh\nexit 0\n")
        (stub_dir / "logger").chmod(0o755)
        (stub_dir / "board-profile").write_text(
            '#!/bin/sh\n[ "$1" = has ] && [ "$2" = lcd ] && exit 0\nexit 1\n')
        (stub_dir / "board-profile").chmod(0o755)
        handler_log = tmp / "handler.log"
        (stub_dir / "lcd-reader").write_text(
            '#!/bin/sh\necho "reader $*" >> "%s"\n'
            'case "$1" in active) [ -e "%s" ] ;; *) exit 0 ;; esac\n'
            % (handler_log, tmp / "reader-active"))
        (stub_dir / "lcd-reader").chmod(0o755)
        (stub_dir / "lcd-control").write_text(
            '#!/bin/sh\necho "control $*" >> "%s"\nexit 0\n' % handler_log)
        (stub_dir / "lcd-control").chmod(0o755)
        (stub_dir / "lcd-dashboard").write_text("#!/bin/sh\nexit 0\n")
        (stub_dir / "lcd-dashboard").chmod(0o755)
        (tmp / "uptime").write_text("100.000 0.00\n")
        (tmp / "board_name").write_text("mf601stc-v02,generic\n")
        handler = tmp / "power-handler"
        src = HANDLER_SRC.read_text()
        src = src.replace("/usr/sbin/lcd-reader", str(stub_dir / "lcd-reader"))
        src = src.replace("/usr/sbin/lcd-control", str(stub_dir / "lcd-control"))
        src = src.replace("/usr/sbin/lcd-dashboard", str(stub_dir / "lcd-dashboard"))
        src = src.replace("/var/run/powerbtn", str(tmp / "powerbtn"))
        src = src.replace("/proc/uptime", str(tmp / "uptime"))
        src = src.replace("/tmp/sysinfo/board_name", str(tmp / "board_name"))
        handler.write_text(src)
        handler.chmod(0o755)
        handler_env = dict(os.environ, PATH=str(stub_dir) + ":" + os.environ["PATH"])

        def run_handler(seen, pid, active=False):
            handler_log.write_text("")
            flag = tmp / "reader-active"
            if active:
                flag.write_text("1")
            else:
                flag.unlink(missing_ok=True)
            e = dict(handler_env, ACTION="released", SEEN=str(seen),
                     BUTTON="power", PRESS_ID=str(pid))
            subprocess.run(["sh", str(handler)], env=e,
                           stdout=subprocess.DEVNULL,
                           stderr=subprocess.DEVNULL, timeout=10)
            return handler_log.read_text()

        out = run_handler(3, 1)
        check("reader available" in out and "reader toggle" in out
              and "control toggle" not in out,
              "3s hold opens/closes reader instead of power action", out)
        out = run_handler(0, 2, active=True)
        check("reader next" in out and "control toggle" not in out,
              "short press pages reader while active", out)
        out = run_handler(0, 3, active=False)
        check("control toggle" in out and "reader next" not in out,
              "short press still toggles LCD when reader closed", out)

    print(f"\n{checks - failures} passed, {failures} failed")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
