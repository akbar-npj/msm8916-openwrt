#!/usr/bin/env python3
"""Exercise the controller, collector and daemon scheduling offline.

The scripts run against a small fake uci, stubbed external tools and a
controlled clock; rendering uses the shim-wrapped renderer built by run.sh.
No device path is touched.
"""
import json
import os
import pathlib
import signal
import subprocess
import sys
import tempfile

ROOT = pathlib.Path(os.environ.get("ROOT", pathlib.Path(__file__).resolve().parents[2]))
BIN = os.environ.get("BIN")
if not BIN:
    sys.exit("BIN must point to the shim-wrapped renderer binary")
BIN = str(BIN)
FILES = ROOT / "packages" / "lcd-dashboard" / "files"

FAKE_UCI = '''#!/usr/bin/env python3
import json
import os
import sys

path = os.environ["UCI_FAKE"]
try:
    with open(path) as handle:
        data = json.load(handle)
except FileNotFoundError:
    data = {}
args = sys.argv[1:]
while args and args[0].startswith("-"):
    option = args.pop(0)
    if option in ("-P", "-c", "-t", "-C"):
        args.pop(0)
command = args[0] if args else ""
if command == "get" and len(args) >= 2:
    if args[1] in data:
        print(data[args[1]])
        sys.exit(0)
    sys.exit(1)
if command == "set":
    for item in args[1:]:
        key, _, value = item.partition("=")
        data[key] = value
    with open(path, "w") as handle:
        json.dump(data, handle)
    sys.exit(0)
if command == "delete":
    for name in args[1:]:
        for key in [k for k in data if k == name or k.startswith(name + ".")]:
            del data[key]
    with open(path, "w") as handle:
        json.dump(data, handle)
    sys.exit(0)
if command == "commit":
    sys.exit(0)
if command == "show":
    sys.exit(0)
sys.exit(1)
'''


FAKE_MMCLI = '''#!/usr/bin/env python3
import os
import sys

args = sys.argv[1:]
if "-L" in args:
    print("/org/freedesktop/ModemManager1/Modem/0 [TEST]")
    sys.exit(0)
if "--messaging-list-sms" in args:
    count = int(os.environ.get("FAKE_SMS_COUNT", "0"))
    if count == 0:
        print("No SMS found")
    for index in range(count):
        print(f"/org/freedesktop/ModemManager1/SMS/{index} (received)")
    sys.exit(0)
if "--voice-list-calls" in args:
    if os.environ.get("FAKE_ACTIVE_CALL", "0") == "1":
        print("/org/freedesktop/ModemManager1/Call/0 (ringing)")
    sys.exit(0)
if len(args) == 2 and args[0] == "-m":
    if os.environ.get("FAKE_MM_NO_SIM", "0") != "1":
        print("  |     primary sim path: /org/freedesktop/ModemManager1/SIM/0")
    print("  |                  operator name: TEST")
    if os.environ.get("FAKE_MM_NO_NET", "0") == "1":
        print("  |               registration: searching")
    else:
        print("  |               registration: home")
    sys.exit(0)
sys.exit(0)
'''


def executable(path, text):
    path.write_text(text)
    path.chmod(0o755)


def replace_once(text, old, new, count=1):
    assert text.count(old) == count, (old, text.count(old))
    return text.replace(old, new)


class Harness:
    def __init__(self, tmp):
        self.tmp = tmp
        self.bin = tmp / "bin"
        self.bin.mkdir()
        self.run = tmp / "run"
        self.run.mkdir()
        self.scratch = tmp / "tmp"
        self.scratch.mkdir()
        self.uci_file = tmp / "uci.json"
        self.uci_file.write_text("{}")
        self.brightness = tmp / "brightness"
        self.brightness.write_text("1\n")
        executable(self.bin / "uci", FAKE_UCI)
        for tool in ("mmcli", "qmicli", "iw", "ip"):
            executable(self.bin / tool, "#!/bin/sh\nexit 1\n")
        self.renderer_stub = tmp / "lcd-dashboard-stub"
        executable(self.renderer_stub, "#!/bin/sh\nexit 0\n")

        self.collector = tmp / "lcd-dashboard-collect"
        source = (FILES / "lcd-dashboard-collect").read_text()
        source = replace_once(source, "RUN=/var/run/lcd-dashboard",
                              "RUN=" + str(self.run))
        executable(self.collector, source)

        self.ctl = tmp / "lcd-dashboard-ctl"
        source = (FILES / "lcd-dashboard-ctl").read_text()
        source = replace_once(source, "RUN=/var/run/lcd-dashboard",
                              "RUN=" + str(self.run))
        source = replace_once(source, "/usr/sbin/lcd-dashboard-collect",
                              str(self.collector), 3)
        source = replace_once(source, "/usr/sbin/lcd-dashboard\n",
                              str(self.renderer_stub) + "\n", 3)
        source = replace_once(source,
                              "/sys/class/backlight/backlight-lcd/brightness",
                              str(self.brightness), 3)
        executable(self.ctl, source)

        self.env = dict(os.environ,
                        PATH=str(self.bin) + ":" + os.environ["PATH"],
                        UCI_FAKE=str(self.uci_file),
                        TMPDIR=str(self.scratch))

    def ctl_set(self, *pairs):
        result = subprocess.run(["sh", str(self.ctl), "--set", *pairs],
                                env=self.env, stdout=subprocess.PIPE,
                                stderr=subprocess.STDOUT, timeout=30)
        summary = result.stdout.decode(errors="replace")
        assert result.returncode == 0, summary
        assert "saved" in summary, summary

    def uci_get(self, key):
        result = subprocess.run([str(self.bin / "uci"), "-q", "get", key],
                                env=self.env, stdout=subprocess.PIPE,
                                stderr=subprocess.DEVNULL)
        if result.returncode != 0:
            return None
        return result.stdout.decode().strip()

    def read_view(self):
        values = {}
        for line in (self.run / "view").read_text().splitlines():
            if "=" in line:
                key, value = line.split("=", 1)
                values[key] = value
        return values

    def render(self, view, state, at=None):
        run_dir = self.tmp / "render-run"
        run_dir.mkdir(exist_ok=True)
        if isinstance(view, dict):
            view = "".join(f"{key}={value}\n" for key, value in view.items())
        (run_dir / "view").write_text(view)
        (run_dir / "state").write_text(state)
        (run_dir / "notify").unlink(missing_ok=True)
        fb = self.tmp / "fb"
        fb.write_bytes(bytes(65536))
        command = ["bwrap", "--die-with-parent", "--ro-bind", "/", "/",
                   "--dev", "/dev", "--bind", str(fb), "/dev/fb0",
                   "--tmpfs", "/run",
                   "--ro-bind", str(run_dir), "/run/lcd-dashboard"]
        if at is not None:
            command += ["--setenv", "LCD_PREVIEW_TIME", str(at)]
        command.append(BIN)
        result = subprocess.run(command, stdout=subprocess.PIPE,
                                stderr=subprocess.STDOUT, timeout=30)
        assert result.returncode == 0, result.stdout
        return fb.read_bytes()


LONG_PAGES = ("operator,cpu_temp,custom1,custom2;sim,wifi,traffic,battery;"
              "sms,missed,vpn,cpu_temp;operator,custom1,custom2,cpu_temp")


def test_long_page_list(harness):
    assert len(LONG_PAGES.encode()) == 116
    harness.ctl_set("tile_rotate=1", "tile_pages=" + LONG_PAGES,
                    "rotate_interval=10", "icon_set=modern",
                    "colour_order=rgb", "custom1=ALPHA", "custom2=BETA")
    assert harness.uci_get("lcd-dashboard.main.tile_pages") == LONG_PAGES
    view = harness.read_view()
    assert view["tile_pages"] == LONG_PAGES
    assert len(view["tile_pages"].encode()) == 116

    state = (harness.run / "state").read_text()
    actual = harness.render(view, state, at=30)
    control = dict(view)
    control.update(tile_rotate="0", tile1="operator", tile2="custom1",
                   tile3="custom2", tile4="cpu_temp")
    expected = harness.render(control, state, at=30)
    assert actual == expected, "long page list did not render its fourth page"

    overlong = LONG_PAGES + ",custom1" * 20
    result = subprocess.run(["sh", str(harness.ctl), "--set",
                             "tile_pages=" + overlong], env=harness.env,
                            stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                            timeout=30)
    assert result.returncode != 0
    assert b"too long" in result.stdout
    assert harness.uci_get("lcd-dashboard.main.tile_pages") == LONG_PAGES
    print("ok long-page-list")


def test_layout_setting(harness):
    harness.ctl_set("layout=compact", "colour_order=rgb")
    assert harness.uci_get("lcd-dashboard.main.layout") == "compact"
    assert harness.read_view()["layout"] == "compact"
    harness.ctl_set("layout=status")
    assert harness.uci_get("lcd-dashboard.main.layout") == "status"
    assert harness.read_view()["layout"] == "status"
    result = subprocess.run(["sh", str(harness.ctl), "--set", "layout=wide"],
                            env=harness.env, stdout=subprocess.PIPE,
                            stderr=subprocess.STDOUT, timeout=30)
    assert result.returncode != 0, result.stdout
    assert b"bad layout" in result.stdout, result.stdout
    harness.ctl_set("layout=standard")
    assert harness.read_view()["layout"] == "standard"
    print("ok layout-setting")


def test_screen_timeout_setting(harness):
    harness.ctl_set("screen_timeout=90")
    assert harness.uci_get("lcd-control.general.timeout") == "90"
    result = subprocess.run(["sh", str(harness.ctl), "--show"],
                            env=harness.env, stdout=subprocess.PIPE,
                            stderr=subprocess.STDOUT, timeout=30)
    assert result.returncode == 0
    assert b"screen_timeout\t90" in result.stdout, result.stdout
    for bad in ("screen_timeout=0", "screen_timeout=4",
                "screen_timeout=86401", "screen_timeout=abc"):
        result = subprocess.run(["sh", str(harness.ctl), "--set", bad],
                                env=harness.env, stdout=subprocess.PIPE,
                                stderr=subprocess.STDOUT, timeout=30)
        assert result.returncode != 0, (bad, result.stdout)
    assert harness.uci_get("lcd-control.general.timeout") == "90"
    print("ok screen-timeout")


def test_collector_lte_dbm(harness):
    qmicli = harness.bin / "qmicli"
    fake = (
        "#!/bin/sh\n"
        "cat <<'EOF'\n"
        "[/dev/wwan0qmi0] Successfully got signal strength\n"
        "Current:\n"
        "\tNetwork 'lte': '-76 dBm'\n"
        "RSSI:\n"
        "\tNetwork 'lte': '-76 dBm'\n"
        "RSRP:\n"
        "\tNetwork 'lte': '-104 dBm'\n"
        "EOF\n"
    )
    executable(qmicli, fake)
    result = subprocess.run([str(harness.collector)], env=harness.env,
                            stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                            timeout=30)
    assert result.returncode == 0, result.stdout
    state = dict(line.split("=", 1) for line in
                 (harness.run / "state").read_text().splitlines() if "=" in line)
    assert state.get("lte_dbm") == "-104", state
    # -128 dBm is the QMI no-service sentinel and must be suppressed.
    executable(qmicli, "#!/bin/sh\nprintf \"RSRP:\\n\\tNetwork 'lte': '-128 dBm'\\n\"\n")
    result = subprocess.run([str(harness.collector)], env=harness.env,
                            stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                            timeout=30)
    assert result.returncode == 0, result.stdout
    state = dict(line.split("=", 1) for line in
                 (harness.run / "state").read_text().splitlines() if "=" in line)
    assert state.get("lte_dbm", "") == "", state
    executable(qmicli, "#!/bin/sh\nexit 1\n")
    print("ok collector-lte-dbm")


def test_rotation_booleans(harness):
    for key, other in (("tile_rotate", "bottom_rotate"),
                       ("bottom_rotate", "tile_rotate")):
        for flag, expected in (("1", "1"), ("true", "1"), ("on", "1"),
                               ("0", "0"), ("false", "0"), ("off", "0")):
            harness.ctl_set(f"{key}={flag}", f"{other}=0")
            assert harness.uci_get("lcd-dashboard.main." + key) == flag
            view = harness.read_view()
            assert view[key] == expected, (key, flag, view[key])
            assert view[other] == "0", (key, flag, view[other])
    print("ok rotation-booleans")


def test_collector_sources(harness):
    executable(harness.bin / "mmcli", FAKE_MMCLI)
    cases = (
        ({"FAKE_SMS_COUNT": "0", "FAKE_ACTIVE_CALL": "0"}, "0", "0", "TEST"),
        ({"FAKE_SMS_COUNT": "2", "FAKE_ACTIVE_CALL": "0"}, "2", "0", "TEST"),
        ({"FAKE_SMS_COUNT": "0", "FAKE_ACTIVE_CALL": "1"}, "0", "1", "TEST"),
        ({"FAKE_SMS_COUNT": "2", "FAKE_ACTIVE_CALL": "1"}, "2", "1", "TEST"),
        ({"FAKE_MM_NO_NET": "1"}, "0", "0", "No Network"),
        ({"FAKE_MM_NO_SIM": "1"}, "0", "0", "No SIM"),
    )
    for extra, sms, call, operator in cases:
        env = dict(harness.env, **extra)
        result = subprocess.run([str(harness.collector)], env=env,
                                stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                timeout=30)
        assert result.returncode == 0, result.stdout
        state = {}
        for line in (harness.run / "state").read_text().splitlines():
            if "=" in line:
                key, value = line.split("=", 1)
                state[key] = value
        assert state.get("sms_unread") == sms, state
        assert state.get("call_active") == call, state
        assert state.get("operator") == operator, state
        assert state.get("speed", "").isdigit(), state
        assert state.get("missed_calls") == "0", state
    print("ok collector-sources")


FAKE_IP_VPN = '''#!/bin/sh
if [ "$1" = "-brief" ] && [ "$2" = "link" ]; then
    if [ "$3" = "show" ] && [ "$4" = "dev" ]; then
        case "$FAKE_VPN_STATE" in
            on)   echo "$5 UNKNOWN <POINTOPOINT,NOARP,UP,LOWER_UP>" ;;
            down) echo "$5 DOWN <POINTOPOINT,NOARP>" ;;
            *)    exit 1 ;;
        esac
        exit 0
    fi
    if [ -n "$FAKE_VPN_IFACE" ]; then
        echo "$FAKE_VPN_IFACE UNKNOWN <POINTOPOINT,NOARP,UP,LOWER_UP>"
    fi
    exit 0
fi
exit 1
'''


def test_collector_missed_calls(harness):
    missed = harness.tmp / "missed-calls"
    missed.write_text("1700000000\t31/12 01:00\t+910000000001\n"
                      "1700000001\t31/12 01:01\t+910000000002\n")
    env = dict(harness.env, UFIVOICE_MISSED_FILE=str(missed))
    (harness.run / "notify").unlink(missing_ok=True)
    result = subprocess.run([str(harness.collector)], env=env,
                            stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                            timeout=30)
    assert result.returncode == 0, result.stdout
    state = {}
    for line in (harness.run / "state").read_text().splitlines():
        if "=" in line:
            key, value = line.split("=", 1)
            state[key] = value
    assert state.get("missed_calls") == "2", state
    notify = harness.run / "notify"
    if notify.exists():
        notify.unlink()
    missed.write_text("1700000002\t31/12 01:02\t+910000000003\n" +
                      missed.read_text())
    result = subprocess.run([str(harness.collector)], env=env,
                            stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                            timeout=30)
    assert result.returncode == 0, result.stdout
    assert notify.exists() and "Missed call" in notify.read_text(), notify
    print("ok collector-missed-calls")


def test_collector_vpn(harness):
    executable(harness.bin / "ip", FAKE_IP_VPN)
    for iface, state_name, want in (
            ("", "", "off"),
            ("wg0", "down", "down"),
            ("wg0", "on", "on")):
        env = dict(harness.env, FAKE_VPN_IFACE=iface,
                   FAKE_VPN_STATE=state_name)
        result = subprocess.run([str(harness.collector)], env=env,
                                stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                timeout=30)
        assert result.returncode == 0, result.stdout
        state = {}
        for line in (harness.run / "state").read_text().splitlines():
            if "=" in line:
                key, value = line.split("=", 1)
                state[key] = value
        assert state.get("vpn") == want, (iface, state_name, state)
    print("ok collector-vpn")


DAEMON_DATE = '''#!/usr/bin/env python3
import os
import pathlib

print(pathlib.Path(os.environ["LCD_TEST_CLOCK"]).read_text().strip())
'''

DAEMON_SLEEP = '''#!/usr/bin/env python3
import os
import pathlib
import signal
import sys

clock = pathlib.Path(os.environ["LCD_TEST_CLOCK"])
now = int(clock.read_text().strip()) + int(sys.argv[1])
clock.write_text(str(now) + "\\n")
if now >= int(os.environ["LCD_TEST_LIMIT"]):
    os.kill(os.getppid(), signal.SIGTERM)
'''

DAEMON_RENDER = '''#!/usr/bin/env python3
import os
import pathlib
import subprocess
import sys

clock = pathlib.Path(os.environ["LCD_TEST_CLOCK"]).read_text().strip()
with open("/dev/fb0", "wb") as handle:
    handle.write(bytes(65536))
result = subprocess.run([os.environ["LCD_TEST_RENDERER"]],
                        env=dict(os.environ, LCD_PREVIEW_TIME=clock),
                        stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
if result.returncode:
    sys.stderr.write(result.stdout.decode(errors="replace"))
    sys.exit(result.returncode)
pathlib.Path(os.environ["LCD_TEST_FRAMES"], clock + ".raw").write_bytes(
    pathlib.Path("/dev/fb0").read_bytes())
'''

DAEMON_STATE = {
    "operator": "TEST", "signal": "4", "sim": "present", "wifi_mode": "AP",
    "wifi_error": "0", "clients": "2", "rx_active": "1", "tx_active": "1",
    "battery": "80", "charging": "0", "sms_unread": "0",
    "call_active": "0", "vpn": "on", "cpu_temp": "47", "ssid": "SSID-TEST",
    "key": "KEY-TEST", "ip": "192.0.2.7", "custom1": "ALPHA",
    "custom2": "BETA",
}


def daemon_cadence(base_tmp, name, which, refresh, interval, middle_pages,
                   bottom_pages, limit, expected_times):
    tmp = base_tmp / name
    tmp.mkdir()
    harness = Harness(tmp)
    daemon_bin = tmp / "daemon-bin"
    daemon_bin.mkdir()
    executable(daemon_bin / "uci", FAKE_UCI)
    executable(daemon_bin / "date", DAEMON_DATE)
    executable(daemon_bin / "sleep", DAEMON_SLEEP)
    executable(daemon_bin / "board-profile",
               "#!/bin/sh\n[ \"$1\" = has ] && [ \"$2\" = lcd ] && exit 0\nexit 1\n")
    clock = tmp / "clock"
    clock.write_text("0\n")
    frames = tmp / "frames"
    frames.mkdir()
    fb = tmp / "daemon-fb"
    fb.write_bytes(bytes(65536))
    brightness = tmp / "daemon-brightness"
    brightness.write_text("1\n")

    view = {
        "rotation": "0", "colour_order": "rgb", "icon_set": "modern",
        "lang": "en", "top_left": "none", "top_right": "none",
        "tile1": "none", "tile2": "none", "tile3": "none", "tile4": "none",
        "bottom1": "none", "bottom2": "none", "tile_rotate": "0",
        "bottom_rotate": "0", "tile_pages": "", "bottom_pages": "",
        "rotate_interval": str(interval),
    }
    pages = []
    if which in ("middle", "both"):
        view["tile_rotate"] = "1"
        view["tile_pages"] = ";".join(middle_pages)
        pages = middle_pages
    if which in ("bottom", "both"):
        view["bottom_rotate"] = "1"
        view["bottom_pages"] = ";".join(bottom_pages)
        pages = bottom_pages
    view_text = "".join(f"{k}={v}\n" for k, v in view.items())
    state_text = "".join(f"{k}={v}\n" for k, v in DAEMON_STATE.items())

    run_dir = tmp / "daemon-run"
    run_dir.mkdir()
    (run_dir / "view").write_text(view_text)
    (run_dir / "state").write_text(state_text)
    collector_stub = tmp / "collector-stub"
    executable(collector_stub, "#!/bin/sh\nexit 0\n")
    renderer = tmp / "renderer-wrapper"
    executable(renderer, DAEMON_RENDER)
    source = (FILES / "lcd-dashboardd").read_text()
    source = replace_once(source, "RUN=/var/run/lcd-dashboard",
                          "RUN=" + str(run_dir))
    source = replace_once(source,
                          "BL=/sys/class/backlight/backlight-lcd/brightness",
                          "BL=" + str(brightness))
    source = replace_once(source, "/usr/sbin/lcd-dashboard-collect",
                          str(collector_stub))
    source = replace_once(source, "/usr/sbin/lcd-dashboard", str(renderer))
    daemon = tmp / "lcd-dashboardd"
    executable(daemon, source)
    harness.uci_file.write_text(json.dumps(
        {"lcd-dashboard.main.refresh": str(refresh)}))

    command = ["bwrap", "--die-with-parent", "--ro-bind", "/", "/",
               "--tmpfs", "/sys", "--tmpfs", "/tmp", "--tmpfs", "/run",
               "--bind", str(tmp), str(tmp),
               "--dev", "/dev", "--bind", str(fb), "/dev/fb0",
               "--bind", str(run_dir), "/run/lcd-dashboard",
               "--dir", "/sys/class/backlight/backlight-lcd",
               "--ro-bind", str(brightness),
               "/sys/class/backlight/backlight-lcd/brightness",
               "--setenv", "PATH", str(daemon_bin) + ":" + os.environ["PATH"],
               "--setenv", "UCI_FAKE", str(harness.uci_file),
               "--setenv", "LCD_TEST_CLOCK", str(clock),
               "--setenv", "LCD_TEST_LIMIT", str(limit),
               "--setenv", "LCD_TEST_RENDERER", BIN,
               "--setenv", "LCD_TEST_FRAMES", str(frames),
               "sh", str(daemon)]
    result = subprocess.run(command, stdout=subprocess.PIPE,
                            stderr=subprocess.STDOUT, timeout=60)
    (tmp / "daemon.log").write_bytes(result.stdout)
    assert result.returncode in (-signal.SIGTERM, 128 + signal.SIGTERM), (
        name, result.returncode, result.stdout.decode(errors="replace"))

    frame_files = sorted(frames.glob("*.raw"), key=lambda p: int(p.stem))
    observed_times = [int(p.stem) for p in frame_files]
    assert observed_times == expected_times, (name, observed_times)

    controls = [harness.render(view_text, state_text, at=i * interval)
                for i in range(len(pages))]
    indexes = []
    for frame in frame_files:
        index = (int(frame.stem) // interval) % len(pages)
        assert frame.read_bytes() == controls[index], (name, frame.stem, index)
        indexes.append(index)
    assert set(indexes) == set(range(len(pages))), (name, indexes)
    first_seen = []
    for index in indexes:
        if index not in first_seen:
            first_seen.append(index)
    assert first_seen == list(range(len(pages))), (name, first_seen)
    print(f"ok daemon-{name}")


def test_daemon_cadence(base_tmp):
    middle_five = ["sim", "wifi", "traffic", "battery", "vpn"]
    bottom_five = ["ssid,key", "ip,custom1", "custom2,ssid", "key,ip",
                   "custom1,custom2"]
    middle_two = ["sms,missed,vpn,cpu_temp", "sim,wifi,traffic,battery"]
    bottom_two = ["ssid,key", "ip,custom1"]
    daemon_cadence(base_tmp, "middle-interval-1", "middle", 5, 1,
                   middle_five, [], 11, list(range(11)))
    daemon_cadence(base_tmp, "bottom-interval-1", "bottom", 5, 1,
                   [], bottom_five, 11, list(range(11)))
    daemon_cadence(base_tmp, "middle-default", "middle", 5, 10,
                   middle_two, [], 26, list(range(0, 26, 5)))
    daemon_cadence(base_tmp, "bottom-default", "bottom", 5, 10,
                   [], bottom_two, 26, list(range(0, 26, 5)))


LIVE_SLEEP = '''#!/usr/bin/env python3
import os
import pathlib
import signal
import subprocess
import sys

clock = pathlib.Path(os.environ["LCD_TEST_CLOCK"])
old = int(clock.read_text().strip())
now = old + int(sys.argv[1])
action = None
if old == 0:
    action = ["--set", "refresh=2"]
elif old == 9:
    action = ["--reset"]
if action is not None:
    with open(os.environ["LCD_TEST_ACTION_LOG"], "a") as log:
        result = subprocess.run(
            ["sh", os.environ["LCD_TEST_CTL"], *action],
            stdout=log, stderr=subprocess.STDOUT, timeout=30)
    if result.returncode != 0:
        sys.exit(87)
clock.write_text(str(now) + "\\n")
if now >= int(os.environ["LCD_TEST_LIMIT"]):
    os.kill(os.getppid(), signal.SIGTERM)
'''


def test_daemon_live_refresh(base_tmp):
    tmp = base_tmp / "live-refresh"
    tmp.mkdir()
    harness = Harness(tmp)
    clock = tmp / "clock"
    clock.write_text("0\n")
    daemon_bin = tmp / "daemon-bin"
    daemon_bin.mkdir()
    executable(daemon_bin / "uci", FAKE_UCI)
    executable(daemon_bin / "date", DAEMON_DATE)
    executable(daemon_bin / "sleep", LIVE_SLEEP)
    executable(daemon_bin / "board-profile",
               "#!/bin/sh\n[ \"$1\" = has ] && [ \"$2\" = lcd ] && exit 0\nexit 1\n")
    board = tmp / "board_name"
    board.write_text("mf800b-lcd,generic\n")
    times = tmp / "times"
    times.write_text("")
    ctl_times = tmp / "ctl-times"
    ctl_times.write_text("")
    counted = tmp / "collector-counted"
    executable(counted, f"#!/bin/sh\ncat '{clock}' >> '{ctl_times}'\n"
                        f"exec '{harness.collector}'\n")
    recording = tmp / "collector-recording"
    executable(recording, f"#!/bin/sh\ncat '{clock}' >> '{times}'\n"
                          f"exec '{harness.collector}'\n")

    source = (FILES / "lcd-dashboard-ctl").read_text()
    source = replace_once(source, "RUN=/var/run/lcd-dashboard",
                          "RUN=" + str(harness.run))
    source = replace_once(source, "/usr/sbin/lcd-dashboard-collect",
                          str(counted), 3)
    source = replace_once(source, "/usr/sbin/lcd-dashboard\n",
                          str(harness.renderer_stub) + "\n", 3)
    source = replace_once(source,
                          "/sys/class/backlight/backlight-lcd/brightness",
                          str(harness.brightness), 3)
    source = replace_once(source, "/tmp/sysinfo/board_name", str(board))
    ctl = tmp / "lcd-dashboard-ctl-live"
    executable(ctl, source)

    source = (FILES / "lcd-dashboardd").read_text()
    source = replace_once(source, "RUN=/var/run/lcd-dashboard",
                          "RUN=" + str(harness.run))
    source = replace_once(source,
                          "BL=/sys/class/backlight/backlight-lcd/brightness",
                          "BL=" + str(harness.brightness))
    source = replace_once(source, "/usr/sbin/lcd-dashboard-collect",
                          str(recording))
    source = replace_once(source, "/usr/sbin/lcd-dashboard",
                          str(harness.renderer_stub))
    source = replace_once(source, "/var/run/lcd-dashboardd.pid",
                          str(tmp / "pid"))
    source = replace_once(source, "/dev/kmsg", "/dev/null")
    daemon = tmp / "lcd-dashboardd-live"
    executable(daemon, source)
    harness.uci_file.write_text(json.dumps(
        {"lcd-dashboard.main.refresh": "5"}))
    action_log = tmp / "action.log"
    action_log.write_text("")

    command = ["bwrap", "--die-with-parent", "--ro-bind", "/", "/",
               "--tmpfs", "/sys", "--tmpfs", "/tmp", "--tmpfs", "/run",
               "--bind", str(tmp), str(tmp),
               "--dev", "/dev",
               "--setenv", "PATH",
               str(daemon_bin) + ":" + str(harness.bin) + ":"
               + os.environ["PATH"],
               "--setenv", "UCI_FAKE", str(harness.uci_file),
               "--setenv", "LCD_TEST_CLOCK", str(clock),
               "--setenv", "LCD_TEST_LIMIT", "22",
               "--setenv", "LCD_TEST_CTL", str(ctl),
               "--setenv", "LCD_TEST_ACTION_LOG", str(action_log),
               "sh", str(daemon)]
    result = subprocess.run(command, stdout=subprocess.PIPE,
                            stderr=subprocess.STDOUT, timeout=60)
    (tmp / "daemon.log").write_bytes(result.stdout)
    assert result.returncode in (-signal.SIGTERM, 128 + signal.SIGTERM), (
        "live-refresh", result.returncode,
        result.stdout.decode(errors="replace"))
    scheduled = [int(line) for line in times.read_text().splitlines()
                 if line.strip()]
    immediate = [int(line) for line in ctl_times.read_text().splitlines()
                 if line.strip()]
    assert scheduled == [0, 3, 5, 7, 9, 15, 20], scheduled
    assert immediate == [0, 9], immediate
    assert harness.uci_get("lcd-dashboard.main.refresh") == "5"
    assert harness.uci_get("lcd-dashboard.main.colour_order") == "rgb"
    assert harness.uci_get("lcd-dashboard.main.icon_set") == "modern"
    actions = action_log.read_text()
    assert "saved" in actions, actions
    assert "reset" in actions, actions
    print("ok daemon-live-refresh")


SAVED_SLEEP = '''#!/usr/bin/env python3
import os
import pathlib
import signal
import subprocess
import sys

clock = pathlib.Path(os.environ["LCD_TEST_CLOCK"])
old = int(clock.read_text().strip())
now = old + int(sys.argv[1])
if old == 0:
    with open(os.environ["LCD_TEST_ACTION_LOG"], "a") as log:
        result = subprocess.run(
            ["sh", os.environ["LCD_TEST_CTL"], "--set",
             "refresh=" + os.environ["LCD_TEST_SAVED"]],
            stdout=log, stderr=subprocess.STDOUT, timeout=30)
    if result.returncode != 0:
        sys.exit(87)
clock.write_text(str(now) + "\\n")
if now >= int(os.environ["LCD_TEST_LIMIT"]):
    os.kill(os.getppid(), signal.SIGTERM)
'''


def test_daemon_live_refresh_saved_values(base_tmp):
    cases = [
        ("08", 20, [0, 9, 17]),
        ("010", 24, [0, 11, 21]),
        ("0", 15, [0, 6, 11]),
    ]
    for saved, limit, expected in cases:
        tmp = base_tmp / ("live-refresh-" + saved)
        tmp.mkdir()
        harness = Harness(tmp)
        clock = tmp / "clock"
        clock.write_text("0\n")
        daemon_bin = tmp / "daemon-bin"
        daemon_bin.mkdir()
        executable(daemon_bin / "uci", FAKE_UCI)
        executable(daemon_bin / "date", DAEMON_DATE)
        executable(daemon_bin / "sleep", SAVED_SLEEP)
        executable(daemon_bin / "board-profile",
                   "#!/bin/sh\n[ \"$1\" = has ] && [ \"$2\" = lcd ] && exit 0\nexit 1\n")
        board = tmp / "board_name"
        board.write_text("mf800b-lcd,generic\n")
        times = tmp / "times"
        times.write_text("")
        ctl_times = tmp / "ctl-times"
        ctl_times.write_text("")
        counted = tmp / "collector-counted"
        executable(counted, f"#!/bin/sh\ncat '{clock}' >> '{ctl_times}'\n"
                            f"exec '{harness.collector}'\n")
        recording = tmp / "collector-recording"
        executable(recording, f"#!/bin/sh\ncat '{clock}' >> '{times}'\n"
                              f"exec '{harness.collector}'\n")
        source = (FILES / "lcd-dashboard-ctl").read_text()
        source = replace_once(source, "RUN=/var/run/lcd-dashboard",
                              "RUN=" + str(harness.run))
        source = replace_once(source, "/usr/sbin/lcd-dashboard-collect",
                              str(counted), 3)
        source = replace_once(source, "/usr/sbin/lcd-dashboard\n",
                              str(harness.renderer_stub) + "\n", 3)
        source = replace_once(source,
                              "/sys/class/backlight/backlight-lcd/brightness",
                              str(harness.brightness), 3)
        source = replace_once(source, "/tmp/sysinfo/board_name", str(board))
        ctl = tmp / "lcd-dashboard-ctl-live"
        executable(ctl, source)
        source = (FILES / "lcd-dashboardd").read_text()
        source = replace_once(source, "RUN=/var/run/lcd-dashboard",
                              "RUN=" + str(harness.run))
        source = replace_once(source,
                              "BL=/sys/class/backlight/backlight-lcd/brightness",
                              "BL=" + str(harness.brightness))
        source = replace_once(source, "/usr/sbin/lcd-dashboard-collect",
                              str(recording))
        source = replace_once(source, "/usr/sbin/lcd-dashboard",
                              str(harness.renderer_stub))
        source = replace_once(source, "/var/run/lcd-dashboardd.pid",
                              str(tmp / "pid"))
        source = replace_once(source, "/dev/kmsg", "/dev/null")
        daemon = tmp / "lcd-dashboardd-live"
        executable(daemon, source)
        harness.uci_file.write_text(json.dumps(
            {"lcd-dashboard.main.refresh": "5"}))
        action_log = tmp / "action.log"
        action_log.write_text("")
        command = ["bwrap", "--die-with-parent", "--ro-bind", "/", "/",
                   "--tmpfs", "/sys", "--tmpfs", "/tmp", "--tmpfs", "/run",
                   "--bind", str(tmp), str(tmp),
                   "--dev", "/dev",
                   "--setenv", "PATH",
                   str(daemon_bin) + ":" + str(harness.bin) + ":"
                   + os.environ["PATH"],
                   "--setenv", "UCI_FAKE", str(harness.uci_file),
                   "--setenv", "LCD_TEST_CLOCK", str(clock),
                   "--setenv", "LCD_TEST_LIMIT", str(limit),
                   "--setenv", "LCD_TEST_SAVED", saved,
                   "--setenv", "LCD_TEST_CTL", str(ctl),
                   "--setenv", "LCD_TEST_ACTION_LOG", str(action_log),
                   "sh", str(daemon)]
        result = subprocess.run(command, stdout=subprocess.PIPE,
                                stderr=subprocess.STDOUT, timeout=60)
        (tmp / "daemon.log").write_bytes(result.stdout)
        assert result.returncode in (-signal.SIGTERM,
                                     128 + signal.SIGTERM), (
            "live-refresh-" + saved, result.returncode,
            result.stdout.decode(errors="replace"))
        scheduled = [int(line) for line in times.read_text().splitlines()
                     if line.strip()]
        immediate = [int(line) for line in ctl_times.read_text().splitlines()
                     if line.strip()]
        assert scheduled == expected, (saved, scheduled)
        assert immediate == [0], (saved, immediate)
        assert harness.uci_get("lcd-dashboard.main.refresh") == saved
        actions = action_log.read_text()
        assert "saved" in actions, actions
        print(f"ok daemon-live-refresh-{saved}")


def daemon_rotation_interval(base_tmp, saved, interval):
    name = "daemon-rotation-" + saved
    tmp = base_tmp / name
    tmp.mkdir()
    harness = Harness(tmp)
    clock = tmp / "clock"
    clock.write_text("100\n")
    daemon_bin = tmp / "daemon-bin"
    daemon_bin.mkdir()
    executable(daemon_bin / "uci", FAKE_UCI)
    executable(daemon_bin / "date", DAEMON_DATE)
    executable(daemon_bin / "sleep", DAEMON_SLEEP)
    executable(daemon_bin / "board-profile",
               "#!/bin/sh\n[ \"$1\" = has ] && [ \"$2\" = lcd ] && exit 0\nexit 1\n")
    first = 100 + interval - 100 % interval
    limit = first + 2 * interval + 1
    frames = tmp / "frames"
    frames.mkdir()
    fb = tmp / "daemon-fb"
    fb.write_bytes(bytes(65536))
    brightness = tmp / "daemon-brightness"
    brightness.write_text("1\n")
    middle_pages = ["sim", "wifi", "traffic", "battery", "vpn"]
    view = {
        "rotation": "0", "colour_order": "rgb", "icon_set": "modern",
        "lang": "en", "top_left": "none", "top_right": "none",
        "tile1": "none", "tile2": "none", "tile3": "none", "tile4": "none",
        "bottom1": "none", "bottom2": "none", "tile_rotate": "1",
        "bottom_rotate": "0", "tile_pages": ";".join(middle_pages),
        "bottom_pages": "", "rotate_interval": str(interval),
    }
    view_text = "".join(f"{k}={v}\n" for k, v in view.items())
    state_text = "".join(f"{k}={v}\n" for k, v in DAEMON_STATE.items())
    run_dir = tmp / "daemon-run"
    run_dir.mkdir()
    (run_dir / "view").write_text(view_text)
    (run_dir / "state").write_text(state_text)
    collect_times = tmp / "collect-times"
    collect_times.write_text("")
    collector = tmp / "collector-recording"
    executable(collector, f"#!/bin/sh\ncat '{clock}' >> '{collect_times}'\nexit 0\n")
    renderer = tmp / "renderer-wrapper"
    executable(renderer, DAEMON_RENDER)
    source = (FILES / "lcd-dashboardd").read_text()
    source = replace_once(source, "RUN=/var/run/lcd-dashboard",
                          "RUN=" + str(run_dir))
    source = replace_once(source,
                          "BL=/sys/class/backlight/backlight-lcd/brightness",
                          "BL=" + str(brightness))
    source = replace_once(source, "/usr/sbin/lcd-dashboard-collect",
                          str(collector))
    source = replace_once(source, "/usr/sbin/lcd-dashboard", str(renderer))
    source = replace_once(source, "/var/run/lcd-dashboardd.pid",
                          str(tmp / "pid"))
    source = replace_once(source, "/dev/kmsg", "/dev/null")
    daemon = tmp / "lcd-dashboardd"
    executable(daemon, source)
    harness.uci_file.write_text(json.dumps({"lcd-dashboard.main.refresh": "900"}))
    harness.ctl_set("refresh=900", "tile_rotate=1",
                    "tile_pages=" + ";".join(middle_pages),
                    "rotate_interval=" + saved)
    assert harness.read_view()["rotate_interval"] == str(interval)
    command = ["bwrap", "--die-with-parent", "--ro-bind", "/", "/",
               "--tmpfs", "/sys", "--tmpfs", "/tmp", "--tmpfs", "/run",
               "--bind", str(tmp), str(tmp),
               "--dev", "/dev", "--bind", str(fb), "/dev/fb0",
               "--bind", str(run_dir), "/run/lcd-dashboard",
               "--dir", "/sys/class/backlight/backlight-lcd",
               "--ro-bind", str(brightness),
               "/sys/class/backlight/backlight-lcd/brightness",
               "--setenv", "PATH", str(daemon_bin) + ":" + os.environ["PATH"],
               "--setenv", "UCI_FAKE", str(harness.uci_file),
               "--setenv", "LCD_TEST_CLOCK", str(clock),
               "--setenv", "LCD_TEST_LIMIT", str(limit),
               "--setenv", "LCD_TEST_RENDERER", BIN,
               "--setenv", "LCD_TEST_FRAMES", str(frames),
               "sh", str(daemon)]
    result = subprocess.run(command, stdout=subprocess.PIPE,
                            stderr=subprocess.STDOUT, timeout=60)
    (tmp / "daemon.log").write_bytes(result.stdout)
    assert result.returncode in (-signal.SIGTERM,
                                 128 + signal.SIGTERM), (name, result.returncode,
                                                        result.stdout.decode(errors="replace"))
    frame_files = sorted(frames.glob("*.raw"), key=lambda p: int(p.stem))
    observed = [int(p.stem) for p in frame_files]
    expected = [100, first, first + interval, first + 2 * interval]
    assert observed == expected, (name, observed, expected)
    for frame in frame_files:
        at = int(frame.stem)
        assert frame.read_bytes() == harness.render(view_text, state_text, at=at), (name, at)
    assert [int(x) for x in collect_times.read_text().splitlines() if x.strip()] == [100]
    print(f"ok {name}")


def main():
    with tempfile.TemporaryDirectory(prefix="lcd-pipeline-") as tmp:
        tmp = pathlib.Path(tmp)
        (tmp / "ctl").mkdir()
        harness = Harness(tmp / "ctl")
        test_long_page_list(harness)
        test_layout_setting(harness)
        test_screen_timeout_setting(harness)
        test_rotation_booleans(harness)
        test_collector_sources(harness)
        test_collector_lte_dbm(harness)
        test_collector_missed_calls(harness)
        test_collector_vpn(harness)
        test_daemon_cadence(tmp)
        test_daemon_live_refresh(tmp)
        test_daemon_live_refresh_saved_values(tmp)
        for saved, interval in (("8", 8), ("08", 8), ("10", 10), ("010", 10)):
            daemon_rotation_interval(tmp, saved, interval)
    print("pipeline checks passed")


if __name__ == "__main__":
    main()
