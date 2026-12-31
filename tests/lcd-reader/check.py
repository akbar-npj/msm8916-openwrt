#!/usr/bin/env python3
"""Offline tests for lcd-reader Option 1 navigation and power-button dispatch."""
import json
import os
import pathlib
import subprocess
import sys
import tempfile
import time

ROOT = pathlib.Path(sys.argv[1]).resolve()
READER_SRC = ROOT / "packages/ufi-voice/files/lcd-reader"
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


def body_lines(page):
    return [page.get("line%d" % i, "") for i in range(1, 9) if page.get("line%d" % i, "")]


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
        dashboard_log = tmp / "dashboard.log"
        dashboard_log.write_text("")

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
        dashboard.write_text('#!/bin/sh\necho "$*" >> "%s"\nexit 0\n' % dashboard_log)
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
            PYTHONDONTWRITEBYTECODE="1",
        )

        def reader(*args, extra=None):
            e = dict(env)
            if extra:
                e.update(extra)
            return subprocess.run([sys.executable, "-B", str(READER_SRC), *args],
                                  env=e, stdout=subprocess.PIPE,
                                  stderr=subprocess.STDOUT, text=True)

        def page():
            return parse_reader(run / "reader")

        long_text = ("Airtel Update: You are on one of Airtel best packs! "
                     "3GB+ data used today. Keep doing more with your Airtel "
                     "Fully-Unlimited pack. " * 5).strip()
        short_text = ("Rs 35 paid at Banglaore- for **9965. Txn ID: "
                      "PH612292122904940. Airtel Payments Bank")
        missed.write_text("1700000200\t31/12 13:00\t+910000000002\n"
                          "1700000100\t31/12 12:00\t+910000000001\n")
        (run / "state").write_text("sms_unread=3\nmissed_calls=2\n")
        data_path.write_text(json.dumps({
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
                     "sms.content.text : " + short_text + "\n"
                     "sms.properties.state : received\n"
                     "sms.properties.timestamp : 2026-12-29T21:58:19+05:30\n",
            },
        }))

        check(reader("available").returncode == 0, "reader reports available")
        check(reader("active").returncode != 0, "reader starts inactive")

        # Open lands on INBOX menu, single cycles highlight, double opens Back.
        control_log.write_text("")
        check(reader("open").returncode == 0, "open exits 0")
        p = page()
        check(p.get("title") == "INBOX", "menu title is INBOX", p.get("title"))
        check(p.get("line1") == "SMS (3)", "menu shows SMS count", p.get("line1"))
        check(p.get("line2") == "Missed calls (2)", "menu shows missed count", p.get("line2"))
        check(p.get("line3") == "Back to dashboard", "menu has Back item", p.get("line3"))
        check(p.get("select") == "1", "menu starts on SMS", p.get("select"))
        check(p.get("hint1") == "1 TAP: NEXT ITEM", "menu single hint", p.get("hint1"))
        check(p.get("hint2") == "2 TAP: OPEN", "menu double hint", p.get("hint2"))
        check("on" in control_log.read_text(), "opening reader wakes panel")

        reader("single")
        p = page()
        check(p.get("select") == "2", "single moves menu selection to calls", p.get("select"))
        reader("single")
        p = page()
        check(p.get("select") == "3" and p.get("hint2") == "2 TAP: EXIT",
              "single moves menu selection to Back with EXIT hint", p)
        reader("single")
        check(page().get("select") == "1", "menu selection wraps to SMS")

        # Enter SMS list; verify newest-first list and Back item.
        reader("double")
        p = page()
        check(p.get("title") == "SMS LIST", "double on SMS opens SMS list", p.get("title"))
        check(p.get("select") == "1", "list starts at first item", p.get("select"))
        check(p.get("hint1") == "1 TAP: NEXT ITEM", "list single hint", p.get("hint1"))
        check(p.get("hint2") == "2 TAP: READ", "list double hint", p.get("hint2"))
        lines = body_lines(p)
        check(any("+919812345678" in line for line in lines), "list contains second SMS", lines)
        check(any("AD-AIRBNK-S" in line for line in lines), "list contains bank SMS", lines)
        check(any("AD-650025-P" in line for line in lines), "list contains receiving SMS", lines)
        check("Back" in lines, "list has Back row", lines)

        # Open long SMS first item: verify pagination and hints.
        reader("double")
        p = page()
        check(p.get("title") == "SMS 1/3", "first read title SMS 1/3", p.get("title"))
        check("1 TAP: NEXT PAGE 1/" in p.get("hint1", ""), "read page hint", p.get("hint1"))
        check(p.get("hint2") == "2 TAP: BACK", "read double hint", p.get("hint2"))
        check(p.get("select") == "0", "read view has no menu selection", p.get("select"))
        pages_seen = [p.get("hint1")]
        seen_body = " ".join(body_lines(p))
        for _ in range(20):
            reader("single")
            p = page()
            if p.get("hint1") == pages_seen[0]:
                break
            pages_seen.append(p.get("hint1"))
            seen_body += " " + " ".join(body_lines(p))
        check(len(pages_seen) > 1, "long SMS spans multiple pages", len(pages_seen))
        check("Fully-Unlimited" in seen_body, "long SMS body text is readable")
        check(p.get("title") == "SMS 1/3", "read title stays on selected SMS")

        # Double back preserves list selection.
        reader("double")
        p = page()
        check(p.get("title") == "SMS LIST" and p.get("select") == "1",
              "double back returns to same list item", (p.get("title"), p.get("select")))

        # Move to bank SMS and read it; single wraps on a one-page message.
        reader("single")
        p = page()
        check(p.get("select") == "2", "single moves list highlight to item 2", p.get("select"))
        reader("double")
        p = page()
        check(p.get("title") == "SMS 2/3", "read title is SMS 2/3", p.get("title"))
        check("AD-AIRBNK-S" in p.get("header", ""), "read header has sender", p.get("header"))
        check("Rs 35" in " ".join(body_lines(p)), "bank SMS text shown", body_lines(p))
        reader("single")
        check(page().get("hint1") == "1 TAP: NEXT PAGE 1/1",
              "single wraps on one-page message")
        reader("double")
        check(page().get("title") == "SMS LIST" and page().get("select") == "2",
              "list position kept after reading second SMS")

        # Receiving SMS placeholder and Back flow.
        reader("single")
        reader("double")
        p = page()
        check(p.get("title") == "SMS 3/3", "third SMS opens", p.get("title"))
        check("message not received" in " ".join(body_lines(p)),
              "receiving SMS shows placeholder", body_lines(p))
        reader("double")
        reader("single")
        p = page()
        check(p.get("select") == "4" and p.get("hint2") == "2 TAP: BACK",
              "Back row selected in SMS list", p)
        reader("double")
        check(page().get("title") == "INBOX", "double on Back returns to menu")

        # Missed-call list and read view.
        reader("single")
        reader("double")
        p = page()
        check(p.get("title") == "MISSED CALLS", "menu opens missed-call list", p.get("title"))
        check(any("+910000000002" in line for line in body_lines(p)),
              "missed-call list has newest number", body_lines(p))
        reader("double")
        p = page()
        check(p.get("title") == "MISSED 1/2", "missed-call read title", p.get("title"))
        check("+910000000002" in p.get("header", ""), "missed-call read header", p.get("header"))
        check("Missed call" in body_lines(p), "missed-call body", body_lines(p))
        reader("double")
        reader("single")
        reader("single")
        p = page()
        check(p.get("select") == "3" and p.get("hint2") == "2 TAP: BACK",
              "missed-call list Back selected", p)
        reader("double")
        check(page().get("title") == "INBOX", "Back from missed list returns to menu")

        # Exit via Back to dashboard (menu currently remains on Calls after
        # returning from the missed-call list).
        reader("single")
        check(page().get("hint2") == "2 TAP: EXIT", "menu Back hint is EXIT")
        reader("double")
        check(not (run / "reader").exists(), "double on Back closes reader")
        check(not (run / "reader.state").exists(), "reader state removed on close")
        check(not (run / "reader.data").exists(), "reader cache removed on close")

        # Empty inbox still shows useful menu/list.
        missed.unlink(missing_ok=True)
        data_path.write_text('{"list": "", "sms": {}}')
        (run / "state").write_text("sms_unread=0\nmissed_calls=0\n")
        reader("open")
        p = page()
        check(p.get("line1") == "SMS (0)" and p.get("line2") == "Missed calls (0)",
              "empty inbox counts are zero", (p.get("line1"), p.get("line2")))
        reader("double")
        p = page()
        check(p.get("title") == "SMS LIST" and body_lines(p) == ["Back"] and
              p.get("hint2") == "2 TAP: BACK",
              "empty SMS list has only Back", p)
        reader("double")
        check(page().get("title") == "INBOX", "empty list Back returns to menu")
        reader("close")

        # close-timeout removes state without repainting/waking.
        reader("open")
        control_log.write_text("")
        reader("close-timeout")
        check(not (run / "reader").exists(), "close-timeout removes reader")
        check(control_log.read_text() == "", "close-timeout does not repaint/wake")

        # Resident daemon: tap arbiter in FIFO loop (single waits window,
        # double fires immediately), matching the power handler semantics.
        drun = tmp / "drun"
        drun.mkdir()
        fifo = tmp / "daemon.fifo"
        pidfile = tmp / "daemon.pid"
        dlog = tmp / "daemon-control.log"
        dlog.write_text("")
        dcontrol = tmp / "daemon-control"
        dcontrol.write_text('#!/bin/sh\necho "$*" >> "%s"\nexit 0\n' % dlog)
        dcontrol.chmod(0o755)
        denv = dict(env, LCD_DASHBOARD_RUN=str(drun),
                    LCD_CONTROL_BIN=str(dcontrol),
                    LCD_DASHBOARD_BIN=str(dcontrol),
                    LCD_READER_FIFO=str(fifo), LCD_READER_PID=str(pidfile),
                    LCD_READER_TAP_WINDOW="0.15")
        daemon = subprocess.Popen(
            [sys.executable, "-S", "-B", str(READER_SRC), "daemon"],
            env=denv, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)

        def send_cmd(cmd):
            with open(fifo, "w") as fh:
                fh.write(cmd + "\n")

        deadline = time.time() + 3
        while time.time() < deadline and not (fifo.exists() and pidfile.exists()):
            time.sleep(0.01)
        check(fifo.exists() and pidfile.exists(), "daemon creates fifo and pid")
        # Single tap on dashboard toggles after the window.
        send_cmd("tap")
        time.sleep(0.05)
        check("toggle" not in dlog.read_text(), "daemon single waits for double window")
        time.sleep(0.2)
        check("toggle" in dlog.read_text(), "daemon single toggles after window")
        # Double tap opens the reader immediately.
        dlog.write_text("")
        send_cmd("tap")
        time.sleep(0.04)
        send_cmd("tap")
        time.sleep(0.05)
        check((drun / "reader").exists() and
              "title=INBOX" in (drun / "reader").read_text(),
              "daemon double tap opens INBOX immediately")
        # Single inside reader advances selection after the window.
        send_cmd("tap")
        time.sleep(0.25)
        check("select=2" in (drun / "reader").read_text(),
              "daemon single tap advances reader selection")
        # A second press-down inside the window confirms double tap even when
        # its release lands after the window (release-to-press timing).
        send_cmd("close")
        time.sleep(0.05)
        dlog.write_text("")
        send_cmd("tap")
        time.sleep(0.08)
        send_cmd("press")
        time.sleep(0.12)
        send_cmd("tap")
        time.sleep(0.08)
        check((drun / "reader").exists() and
              "title=INBOX" in (drun / "reader").read_text(),
              "daemon accepts double tap when press lands in window")
        check("toggle" not in dlog.read_text(),
              "daemon press-confirmed double tap cancels single")
        send_cmd("quit")
        daemon.wait(timeout=3)
        check(daemon.returncode == 0 and not fifo.exists() and not pidfile.exists(),
              "daemon exits cleanly and removes fifo/pid")

        # Power handler integration: reader path defers single taps and detects
        # double taps (no 3 s reader long press).
        h = tmp / "handler"
        hbin = h / "bin"
        hbin.mkdir(parents=True)
        hlog = h / "handler.log"
        hlog.write_text("")
        active_flag = h / "reader-active"
        uptime = h / "uptime"
        uptime.write_text("1000.000 0.00\n")
        (hbin / "logger").write_text("#!/bin/sh\nexit 0\n")
        (hbin / "logger").chmod(0o755)
        (hbin / "usleep").write_text("#!/bin/sh\nsleep 0.05\nexit 0\n")
        (hbin / "usleep").chmod(0o755)
        (hbin / "reboot").write_text('#!/bin/sh\necho reboot >> "%s"\n' % hlog)
        (hbin / "reboot").chmod(0o755)
        (hbin / "sync").write_text("#!/bin/sh\nexit 0\n")
        (hbin / "sync").chmod(0o755)
        (hbin / "uci").write_text("#!/bin/sh\nexit 1\n")
        (hbin / "uci").chmod(0o755)
        (hbin / "board-profile").write_text(
            '#!/bin/sh\n[ "$1" = has ] && [ "$2" = lcd ] && exit 0\nexit 1\n')
        (hbin / "board-profile").chmod(0o755)
        (hbin / "lcd-control").write_text(
            '#!/bin/sh\necho "control $*" >> "%s"\nexit 0\n' % hlog)
        (hbin / "lcd-control").chmod(0o755)
        (hbin / "lcd-dashboard").write_text("#!/bin/sh\nexit 0\n")
        (hbin / "lcd-dashboard").chmod(0o755)
        (hbin / "lcd-reader").write_text(
            '#!/bin/sh\necho "reader $*" >> "%s"\n'
            'case "$1" in available) exit 0;; active) [ -e "%s" ] && exit 0 || exit 1;; esac\n'
            'exit 0\n' % (hlog, active_flag))
        (hbin / "lcd-reader").chmod(0o755)
        src = HANDLER_SRC.read_text()
        src = src.replace("/usr/sbin/lcd-reader", str(hbin / "lcd-reader"))
        src = src.replace("/usr/sbin/lcd-control", str(hbin / "lcd-control"))
        src = src.replace("/usr/sbin/lcd-dashboard", str(hbin / "lcd-dashboard"))
        src = src.replace("/var/run/powerbtn", str(h / "powerbtn"))
        src = src.replace("/var/run/lcd-dashboard/reader", str(active_flag))
        src = src.replace("/var/run/lcd-reader.fifo", str(h / "reader.fifo"))
        src = src.replace("/var/run/lcd-reader.pid", str(h / "reader.pid"))
        src = src.replace("/proc/uptime", str(uptime))
        h.joinpath("power").write_text(src)
        h.joinpath("power").chmod(0o755)
        henv = dict(os.environ, PATH=str(hbin) + ":" + os.environ["PATH"])

        def press(pid, seen=0):
            e = dict(henv, ACTION="released", SEEN=str(seen),
                     BUTTON="power", PRESS_ID=str(pid))
            subprocess.run(["sh", str(h / "power")], env=e,
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                           timeout=10)

        # Single tap on dashboard: delayed LCD toggle, no immediate toggle.
        active_flag.unlink(missing_ok=True)
        hlog.write_text("")
        uptime.write_text("1000.000 0.00\n")
        press(1)
        check("control toggle" not in hlog.read_text(), "dashboard single tap is deferred")
        time.sleep(0.25)
        check("control toggle" in hlog.read_text(), "dashboard single tap toggles LCD after window")

        # Double tap on dashboard: opens reader, cancels pending single toggle.
        hlog.write_text("")
        uptime.write_text("1001.000 0.00\n")
        press(2)
        uptime.write_text("1001.200 0.00\n")
        press(3)
        time.sleep(0.25)
        out = hlog.read_text()
        check("reader double" in out, "dashboard double tap opens reader", out)
        check("control toggle" not in out, "double tap does not fire single toggle", out)

        # Inside reader: single tap becomes reader single; double becomes double.
        active_flag.write_text("1")
        hlog.write_text("")
        uptime.write_text("1002.000 0.00\n")
        press(4)
        time.sleep(0.25)
        check("reader single" in hlog.read_text() and "control toggle" not in hlog.read_text(),
              "reader single tap scrolls", hlog.read_text())

        hlog.write_text("")
        uptime.write_text("1003.000 0.00\n")
        press(5)
        uptime.write_text("1003.200 0.00\n")
        press(6)
        time.sleep(0.25)
        out = hlog.read_text()
        check("reader double" in out and "reader single" not in out,
              "reader double tap selects/back", out)

        # 3 s hold is no longer a reader toggle.
        hlog.write_text("")
        press(7, seen=3)
        time.sleep(0.1)
        out = hlog.read_text()
        check("reader toggle" not in out and "reader double" not in out and
              "reader single" not in out, "3 s hold no longer opens reader", out)

    print(f"\n{checks - failures} passed, {failures} failed")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
