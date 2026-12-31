#!/usr/bin/env python3
"""Offline timing checks for the LCD dashboard controller, collector and daemon."""
import json
import os
import pathlib
import signal
import subprocess
import sys
import threading
import time

ROOT = pathlib.Path(os.environ.get("ROOT", pathlib.Path(__file__).resolve().parents[2]))
FILES = ROOT / "packages" / "lcd-dashboard" / "files"
SH = os.environ.get("LCD_TEST_SH", "sh")

SAFE_MAX = 86400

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
    if os.path.exists(os.environ.get("UCI_COMMIT_FAIL", "")):
        sys.exit(1)
    sys.exit(0)
if command == "show":
    sys.exit(0)
sys.exit(1)
'''

FAKE_DATE = '''#!/usr/bin/env python3
import os
import pathlib
print(pathlib.Path(os.environ["LCD_TEST_CLOCK"]).read_text().strip())
'''

FAKE_SLEEP = '''#!/usr/bin/env python3
import json
import os
import pathlib
import signal
import subprocess
import sys
import time

clock = pathlib.Path(os.environ["LCD_TEST_CLOCK"])
old = int(clock.read_text().strip())
duration = int(sys.argv[1])
time.sleep(float(os.environ.get("LCD_TEST_TICK_DELAY", "0")))
with open(os.environ["LCD_TEST_SLEEPS"], "a") as log:
    log.write(f"{old} {duration}\\n")
actions = json.loads(os.environ.get("LCD_TEST_ACTIONS", "{}"))
interp = os.environ.get("LCD_TEST_GUEST_SH",
                        os.environ.get("LCD_TEST_SH", "sh"))
async_ctl = os.environ.get("LCD_TEST_ASYNC_CTL")
async_gate = os.environ.get("LCD_TEST_ASYNC_GATE")
if async_ctl and async_gate and str(old) in os.environ.get("LCD_TEST_ASYNC_AT", "").split(","):
    gate = pathlib.Path(async_gate + "." + str(old))
    if not gate.exists():
        gate.write_text("started" + chr(10))
        clear = os.environ.get("LCD_TEST_ASYNC_CLEAR_GATE")
        if clear:
            pathlib.Path(clear).unlink(missing_ok=True)
        args = json.loads(os.environ.get("LCD_TEST_ASYNC_ARGS", "{}")).get(str(old), [])
        env2 = dict(os.environ)
        if os.environ.get("LCD_TEST_ASYNC_CLOCK"):
            env2["LCD_TEST_COMMIT_CLOCK"] = os.environ["LCD_TEST_ASYNC_CLOCK"]
        with open(os.environ["LCD_TEST_ASYNC_LOG"], "a") as log:
            subprocess.Popen([interp, async_ctl, *args],
                             env=env2, stdout=log, stderr=subprocess.STDOUT)
for action in actions.get(str(old), []):
    if action and action[0] == "__gate__":
        pathlib.Path(action[1]).write_text("go" + chr(10))
        continue
    if os.environ.get("LCD_TEST_COMMIT_CLOCK"):
        clock.write_text(os.environ["LCD_TEST_COMMIT_CLOCK"] + "\\n")
    with open(os.environ["LCD_TEST_ACTION_LOG"], "a") as log:
        result = subprocess.run([interp, os.environ["LCD_TEST_CTL"], *action],
                                stdout=log, stderr=subprocess.STDOUT, timeout=30)
    if result.returncode != 0:
        sys.exit(87)
now = old + duration
clock.write_text(str(now) + "\\n")
limit = int(os.environ["LCD_TEST_LIMIT"])
if now >= limit:
    os.kill(os.getppid(), signal.SIGTERM)
'''

FAKE_TIMEOUT = '''#!/bin/sh
shift
exec "$@"
'''

FAKE_EMPTY = '''#!/bin/sh
exit 1
'''


PY_WRAP = os.environ.get("LCD_TEST_PY_WRAP") == "1"


def executable(path, text):
    if PY_WRAP:
        bb = os.environ.get("LCD_TEST_BUSYBOX", "/bin/busybox")
        if text.startswith("#!/usr/bin/env python3\n"):
            py = path.with_name(path.name + ".py")
            py.write_text(text)
            py.chmod(0o644)
            text = f"#!{bb} ash\nexec env python3 '{py}' \"$@\"\n"
        elif text.startswith("#!/bin/sh\n"):
            text = f"#!{bb} ash\n" + text.split("\n", 1)[1]
    path.write_text(text)
    path.chmod(0o755)


def repath(text, run):
    if "/var/run/lcd-dashboard/settings" in text:
        text = text.replace("/var/run/lcd-dashboard/settings",
                            str(run / "settings"))
    if "/var/run/lcd-dashboard" in text:
        text = text.replace("/var/run/lcd-dashboard", str(run))
    return text


class Fixture:
    def __init__(self, tmp, clock=0, brightness=1, board="mf800b-lcd,generic"):
        self.tmp = pathlib.Path(tmp)
        self.tmp.mkdir(parents=True, exist_ok=True)
        self.bin = self.tmp / "bin"
        self.bin.mkdir()
        self.run = self.tmp / "run"
        self.run.mkdir()
        self.sysnet = self.tmp / "sys-net"
        self.sysnet.mkdir()
        self.uptime = self.tmp / "uptime"
        self.uptime.write_text("0.000 0\n")
        self.clock = self.tmp / "clock"
        self.clock.write_text(str(clock) + "\n")
        self.brightness = self.tmp / "brightness"
        self.brightness.write_text(str(brightness) + "\n")
        self.board = self.tmp / "board_name"
        self.board.write_text(board + "\n")
        self.uci_file = self.tmp / "uci.json"
        self.uci_file.write_text("{}")
        self.sleeps = self.tmp / "sleeps.log"
        self.sleeps.write_text("")
        self.actions = self.tmp / "actions.log"
        self.actions.write_text("")
        self.logs = {}
        for name in ("ctl_collect", "ctl_render", "daemon_collect",
                     "daemon_collect_start", "daemon_collect_done",
                     "daemon_render", "daemon_modem"):
            path = self.tmp / (name + ".log")
            path.write_text("")
            self.logs[name] = path

        executable(self.bin / "uci", FAKE_UCI)
        executable(self.bin / "date", FAKE_DATE)
        executable(self.bin / "sleep", FAKE_SLEEP)
        executable(self.bin / "board-profile",
                   "#!/bin/sh\n[ \"$1\" = has ] && [ \"$2\" = lcd ] && exit 0\nexit 1\n")
        executable(self.bin / "timeout", FAKE_TIMEOUT)
        for tool in ("ubus", "jsonfilter", "mmcli", "qmicli", "iw", "ip"):
            executable(self.bin / tool, FAKE_EMPTY)

        self.env = dict(os.environ,
                        PATH=str(self.bin) + ":" + os.environ["PATH"],
                        UCI_FAKE=str(self.uci_file),
                        LCD_TEST_CLOCK=str(self.clock),
                        LCD_TEST_SLEEPS=str(self.sleeps),
                        LCD_TEST_ACTION_LOG=str(self.actions))

        self.collector = self.build_collector()
        self.ctl = self.build_ctl()
        self.daemon = self.build_daemon()
        self.env["LCD_TEST_CTL"] = str(self.ctl)

    def logger(self, name, target):
        log = self.logs[name]
        script = self.tmp / (name + "-wrapper")
        text = (f"#!/bin/sh\n"
                f"printf '%s\\n' \"$(cat '{self.clock}')\" >> '{log}'\n"
                f"exec '{target}' \"$@\"\n")
        return script, text

    def build_collector(self):
        source = (FILES / "lcd-dashboard-collect").read_text()
        source = repath(source, self.run)
        source = source.replace("/sys/class/net", str(self.sysnet))
        source = source.replace("/proc/uptime", str(self.uptime))
        path = self.tmp / "lcd-dashboard-collect"
        executable(path, source)
        return path

    def build_ctl(self):
        source = (FILES / "lcd-dashboard-ctl").read_text()
        for name, target in (("ctl_collect", self.collector),
                             ("ctl_render", self.renderer_stub())):
            log, text = self.logger(name, target)
            executable(log, text)
            old = "/usr/sbin/lcd-dashboard-collect" if name == "ctl_collect" else "/usr/sbin/lcd-dashboard\n"
            new = str(log) if name == "ctl_collect" else str(log) + "\n"
            assert source.count(old) == 3, (old, source.count(old))
            source = source.replace(old, new)
        assert source.count("/sys/class/backlight/backlight-lcd/brightness") == 3
        source = source.replace("/sys/class/backlight/backlight-lcd/brightness",
                                str(self.brightness))
        assert source.count("/tmp/sysinfo/board_name") == 1
        source = source.replace("/tmp/sysinfo/board_name", str(self.board))
        source = repath(source, self.run)
        path = self.tmp / "lcd-dashboard-ctl"
        executable(path, source)
        return path

    def renderer_stub(self):
        path = self.tmp / "lcd-dashboard-render"
        executable(path, "#!/bin/sh\nexit 0\n")
        return path

    def build_daemon(self):
        source = (FILES / "lcd-dashboardd").read_text()
        start_log = self.logs["daemon_collect_start"]
        done_log = self.logs["daemon_collect_done"]
        collect_log = self.logs["daemon_collect"]
        collector, text = self.logger("daemon_collect", self.collector)
        executable(collector,
                   f"#!/bin/sh\nprintf '%s\\n' \"$(cat '{self.clock}')\" >> '{start_log}'\n"
                   f"printf '%s\\n' \"$(cat '{self.clock}')\" >> '{collect_log}'\n"
                   f"'{self.collector}' \"$@\"\nrc=$?\n"
                   f"printf '%s\\n' \"$(cat '{self.clock}')\" >> '{done_log}'\n"
                   f"exit $rc\n")
        assert source.count("/usr/sbin/lcd-dashboard-collect") == 1
        source = source.replace("/usr/sbin/lcd-dashboard-collect", str(collector))
        log, text = self.logger("daemon_render", self.renderer_stub())
        executable(log, text)
        assert source.count("/usr/sbin/lcd-dashboard") == 1
        source = source.replace("/usr/sbin/lcd-dashboard", str(log))
        source = source.replace("BL=/sys/class/backlight/backlight-lcd/brightness",
                                "BL=" + str(self.brightness))
        assert source.count("/var/run/lcd-dashboardd.pid") == 1
        source = source.replace("/var/run/lcd-dashboardd.pid", str(self.tmp / "pid"))
        source = source.replace("/dev/kmsg", "/dev/null")
        source = repath(source, self.run)
        path = self.tmp / "lcd-dashboardd"
        executable(path, source)
        return path

    def uci_set(self, data):
        self.uci_file.write_text(json.dumps(data))

    def uci_get(self, key):
        result = subprocess.run([str(self.bin / "uci"), "-q", "get", key],
                                env=self.env, stdout=subprocess.PIPE,
                                stderr=subprocess.DEVNULL)
        if result.returncode:
            return None
        return result.stdout.decode().strip()

    def run_ctl(self, *args, env=None):
        result = subprocess.run([SH, str(self.ctl), *args],
                                env=dict(self.env, **(env or {})),
                                stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                timeout=30)
        return result.returncode, result.stdout.decode(errors="replace")

    def events(self, name):
        return [int(line) for line in self.logs[name].read_text().splitlines()
                if line.strip()]

    def delay_view_until(self, gate):
        stage = self.tmp / "stage-run"
        stage.mkdir(exist_ok=True)
        source = (FILES / "lcd-dashboard-collect").read_text()
        source = repath(source, stage)
        source = source.replace("/sys/class/net", str(self.sysnet))
        source = source.replace("/proc/uptime", str(self.uptime))
        staged = self.tmp / "lcd-dashboard-collect-staged"
        executable(staged, source)
        wrapper = self.tmp / "ctl_collect-wrapper"
        executable(wrapper,
                   f"#!/bin/sh\nprintf '%s\\n' \"$(cat '{self.clock}')\" >> '{self.logs['ctl_collect']}'\n"
                   f"'{staged}'\n"
                   f"for i in {' '.join(str(i) for i in range(1, 601))}; do\n"
                   f"  [ -e '{gate}' ] && break\n"
                   f"  [ \"$(cat '{self.clock}')\" -ge 120 ] && break\n"
                   f"  /bin/sleep 0.1\n"
                   f"done\n"
                   f"cp '{stage}/view' '{self.run}/view'\n"
                   f"cp '{stage}/state' '{self.run}/state'\n")

    def slow_collector_until(self, gate):
        source = (FILES / "lcd-dashboard-collect").read_text()
        source = repath(source, self.run)
        source = source.replace("/sys/class/net", str(self.sysnet))
        source = source.replace("/proc/uptime", str(self.uptime))
        hold = (f"for i in {' '.join(str(i) for i in range(1, 601))}; do\n"
                f"  [ -e '{gate}' ] && break\n"
                f"  [ \"$(cat '{self.clock}')\" -ge 110 ] && break\n"
                f"  /bin/sleep 0.1\n"
                f"done\n")
        assert source.count('mv "$VIEW" "$RUN/view"') == 1
        source = source.replace('mv "$VIEW" "$RUN/view"', hold + 'mv "$VIEW" "$RUN/view"')
        slow = self.tmp / "lcd-dashboard-collect-slow"
        executable(slow, source)
        executable(self.tmp / "ctl_collect-wrapper",
                   f"#!/bin/sh\nprintf '%s\\n' \"$(cat '{self.clock}')\" >> '{self.logs['ctl_collect']}'\n"
                   f"exec '{slow}' \"$@\"\n")

    def short_view_collect(self, limit=300):
        wrapper = self.tmp / "short-collect"
        inner = self.tmp / "ctl_collect-wrapper"
        executable(wrapper,
                   "#!/usr/bin/env python3\n"
                   "import os, resource, signal\n"
                   "signal.signal(signal.SIGXFSZ, signal.SIG_IGN)\n"
                   f"resource.setrlimit(resource.RLIMIT_FSIZE, "
                   f"({limit}, {limit}))\n"
                   f"os.execv({str(inner)!r}, [{str(inner)!r}])\n")
        text = self.ctl.read_text()
        assert str(inner) in text
        self.ctl.write_text(text.replace(str(inner), str(wrapper)))

    def arm_view_mv_failure(self, fail_at):
        busybox = os.environ.get("LCD_TEST_BUSYBOX")
        real_mv = (os.path.join(os.path.dirname(busybox), "mv")
                   if busybox else "/bin/mv")
        counter = self.tmp / "mv-view-count"
        counter.write_text("0\n")
        executable(self.bin / "mv",
                   "#!/bin/sh\n"
                   "dest=\"\"\n"
                   "for dest; do :; done\n"
                   f"if [ \"$dest\" != '{self.run / 'view'}' ]; then\n"
                   f"  exec '{real_mv}' \"$@\"\n"
                   "fi\n"
                   f"count=$(cat '{counter}' 2>/dev/null || echo 0)\n"
                   "count=$((count + 1))\n"
                   f"printf '%s\\n' \"$count\" > '{counter}'\n"
                   f"if [ \"$count\" -eq {fail_at} ]; then\n"
                   "  echo 'qa: view rename refused' >&2\n"
                   "  exit 1\n"
                   "fi\n"
                   f"exec '{real_mv}' \"$@\"\n")

    def daemon_run(self, limit, actions=None, clock=None, uci=None, extra_env=None):
        if clock is not None:
            self.clock.write_text(str(clock) + "\n")
        if uci is not None:
            self.uci_set(uci)
        env = dict(self.env,
                   LCD_TEST_LIMIT=str(limit),
                   LCD_TEST_ACTIONS=json.dumps(actions or {}),
                   **(extra_env or {}))
        result = subprocess.run([SH, str(self.daemon)], env=env,
                                stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                timeout=90)
        output = result.stdout.decode(errors="replace")
        return result.returncode, output

    def view(self):
        values = {}
        path = self.run / "view"
        if path.is_file():
            for line in path.read_text().splitlines():
                if "=" in line:
                    key, value = line.split("=", 1)
                    values[key] = value
        return values


def assert_clean_daemon(name, rc, output):
    assert rc in (-signal.SIGTERM, 128 + signal.SIGTERM), (name, rc, output)
    for bad in ("arithmetic syntax error", "Illegal number", "bad number"):
        assert bad not in output, (name, bad, output)


def test_decimal_rotation(tmp):
    cases = [("8", 8), ("08", 8), ("10", 10), ("010", 10)]
    results = {}
    for saved, expected in cases:
        name = "rot-" + saved
        fx = Fixture(tmp / name, clock=100)
        fx.uci_set({"lcd-dashboard.main.refresh": "900",
                    "lcd-dashboard.main.tile_rotate": "1",
                    "lcd-dashboard.main.tile_pages": "sim,wifi;traffic,battery;sms,vpn"})
        code, out = fx.run_ctl("--set", "rotate_interval=" + saved,
                           "refresh=900", "tile_rotate=1",
                           "tile_pages=sim,wifi;traffic,battery;sms,vpn")
        assert code == 0, (name, out)
        view = fx.view()
        assert view.get("rotate_interval") == str(expected), (name, view)
        first = 100 + expected - 100 % expected
        limit = first + 3 * expected + 1
        rc, out = fx.daemon_run(limit=limit, clock=100)
        assert_clean_daemon(name, rc, out)
        renders = fx.events("daemon_render")
        collects = fx.events("daemon_collect")
        assert renders == [100, first, first + expected,
                           first + 2 * expected, first + 3 * expected], (name, renders)
        assert collects == [100], (name, collects)
        results[saved] = (renders, collects)
    assert results["8"] == results["08"], results
    assert results["10"] == results["010"], results
    assert results["8"] != results["10"], results

    fx = Fixture(tmp / "rot-stored", clock=100)
    fx.uci_set({"lcd-dashboard.main.refresh": "900",
                "lcd-dashboard.main.tile_rotate": "1",
                "lcd-dashboard.main.tile_pages": "sim,wifi;traffic,battery",
                "lcd-dashboard.main.rotate_interval": "08"})
    rc, out = fx.daemon_run(limit=117, clock=100)
    assert_clean_daemon("rot-stored-08", rc, out)
    assert fx.events("daemon_render") == [100, 104, 112], fx.events("daemon_render")
    print("ok decimal-rotation")


def test_invalid_timing(tmp):
    cases = [({}, "5", "10"), ({"refresh": ""}, "5", "10"),
             ({"refresh": "0", "rotate_interval": "000"}, "5", "10"),
             ({"refresh": "abc", "rotate_interval": "x"}, "5", "10"),
             ({"refresh": "99999999999999999999",
               "rotate_interval": "99999999999999999999"}, "5", "10"),
             ({"refresh": "08", "rotate_interval": "010"}, "8", "10")]
    for index, (values, refresh, interval) in enumerate(cases):
        refresh = int(refresh)
        interval = str(interval)
        name = f"invalid-{index}"
        fx = Fixture(tmp / name, clock=100)
        fx.uci_set({("lcd-dashboard.main." + k): v for k, v in values.items()})
        rc, out = fx.daemon_run(limit=100 + 3 * refresh + 1, clock=100)
        assert_clean_daemon(name, rc, out)
        first = fx.events("daemon_collect")
        expected = list(range(100, 100 + 3 * refresh + 1, refresh))
        assert first == expected, (name, first, expected)
        code, out = fx.run_ctl("--set", "refresh=1", "rotate_interval=10")
        assert code == 0, (name, out)
        view = fx.view()
        assert view["rotate_interval"] == "10", (name, view)
        assert 1 <= refresh <= SAFE_MAX and 1 <= int(interval) <= SAFE_MAX
    fx = Fixture(tmp / "bad-cli", clock=100)
    fx.uci_set({"lcd-dashboard.main.refresh": "900"})
    code, out = fx.run_ctl("--set", "refresh=bad")
    assert code != 0 and "bad value" in out, out
    assert fx.events("ctl_collect") == [], fx.events("ctl_collect")
    assert fx.events("ctl_render") == [], fx.events("ctl_render")
    assert not (fx.run / "settings").exists()
    rc, out = fx.daemon_run(limit=120, clock=100)
    assert_clean_daemon("bad-cli", rc, out)
    assert fx.events("daemon_collect") == [100], fx.events("daemon_collect")
    print("ok invalid-timing")


def test_long_to_short(tmp):
    fx = Fixture(tmp / "long-to-short", clock=100)
    fx.uci_set({"lcd-dashboard.main.refresh": "900"})
    actions = {"100": [["--set", "refresh=5"]]}
    rc, out = fx.daemon_run(limit=130, clock=100, actions=actions)
    assert_clean_daemon("long-to-short", rc, out)
    ctl_collect = fx.events("ctl_collect")
    auto = fx.events("daemon_collect")
    commit = ctl_collect[0]
    assert len(ctl_collect) == 1, ctl_collect
    assert auto[0] == 100, auto
    assert len(auto) > 1 and auto[1] <= commit + 5 + 1, (commit, auto)
    assert auto[1:] == list(range(auto[1], 130, 5)), auto
    assert fx.events("ctl_render") == [commit], fx.events("ctl_render")

    fx = Fixture(tmp / "fresh-short", clock=100)
    fx.uci_set({"lcd-dashboard.main.refresh": "5"})
    rc, out = fx.daemon_run(limit=121, clock=100)
    assert_clean_daemon("fresh-short", rc, out)
    assert fx.events("daemon_collect") == list(range(100, 121, 5)), fx.events("daemon_collect")

    fx = Fixture(tmp / "unchanged-long", clock=100)
    fx.uci_set({"lcd-dashboard.main.refresh": "900"})
    rc, out = fx.daemon_run(limit=120, clock=100)
    assert_clean_daemon("unchanged-long", rc, out)
    assert fx.events("daemon_collect") == [100], fx.events("daemon_collect")
    print("ok long-to-short")


def test_reverse_and_reset(tmp):
    fx = Fixture(tmp / "reverse", clock=100)
    fx.uci_set({"lcd-dashboard.main.refresh": "5"})
    actions = {"100": [["--set", "refresh=900"]]}
    rc, out = fx.daemon_run(limit=130, clock=100, actions=actions)
    assert_clean_daemon("reverse", rc, out)
    assert fx.events("daemon_collect") == [100], fx.events("daemon_collect")

    fx = Fixture(tmp / "reset", clock=100)
    fx.uci_set({"lcd-dashboard.main.refresh": "900"})
    actions = {"100": [["--reset"]]}
    rc, out = fx.daemon_run(limit=125, clock=100, actions=actions)
    assert_clean_daemon("reset", rc, out)
    assert fx.events("ctl_collect") == [100], fx.events("ctl_collect")
    assert fx.events("daemon_collect")[:3] == [100, 106, 111], fx.events("daemon_collect")
    assert fx.uci_get("lcd-dashboard.main.colour_order") == "rgb"
    assert fx.uci_get("lcd-dashboard.main.icon_set") == "modern"
    assert fx.uci_get("lcd-dashboard.main.layout") == "status"
    assert fx.uci_get("lcd-dashboard.main.refresh") == "5"

    fx = Fixture(tmp / "rotation-toggle", clock=100)
    fx.uci_set({"lcd-dashboard.main.refresh": "900",
                "lcd-dashboard.main.tile_rotate": "1",
                "lcd-dashboard.main.tile_pages": "sim,wifi;traffic,battery",
                "lcd-dashboard.main.rotate_interval": "4"})
    rc, out = fx.daemon_run(limit=112, clock=100)
    assert_clean_daemon("rotation-toggle", rc, out)
    assert fx.events("daemon_render") == [100, 104, 108], fx.events("daemon_render")
    assert fx.events("daemon_collect") == [100], fx.events("daemon_collect")

    fx = Fixture(tmp / "rapid-saves", clock=100)
    fx.uci_set({"lcd-dashboard.main.refresh": "900"})
    actions = {"100": [["--set", "refresh=3"], ["--set", "refresh=7"]]}
    rc, out = fx.daemon_run(limit=125, clock=100, actions=actions)
    assert_clean_daemon("rapid-saves", rc, out)
    assert fx.events("daemon_collect")[:3] == [100, 108, 115], fx.events("daemon_collect")
    print("ok reverse-and-reset")


def test_panel_and_lifecycle(tmp):
    fx = Fixture(tmp / "blank", clock=100, brightness=0)
    fx.uci_set({"lcd-dashboard.main.refresh": "900"})
    actions = {"100": [["--set", "refresh=5"]]}
    rc, out = fx.daemon_run(limit=120, clock=100, actions=actions)
    assert_clean_daemon("blank", rc, out)
    assert fx.events("ctl_render") == [], fx.events("ctl_render")
    assert fx.events("daemon_render") == [100], fx.events("daemon_render")
    assert fx.events("daemon_collect")[:2] == [100, 106], fx.events("daemon_collect")
    assert fx.brightness.read_text().strip() == "0"
    fx.brightness.write_text("1\n")
    code, out = fx.run_ctl("--redraw")
    assert code == 0 and len(fx.events("ctl_render")) == 1, out
    assert fx.events("ctl_render")[0] == int(fx.clock.read_text().strip())

    fx = Fixture(tmp / "stale-marker", clock=100)
    (fx.run / "settings").write_text("999\n")
    fx.uci_set({"lcd-dashboard.main.refresh": "900"})
    rc, out = fx.daemon_run(limit=120, clock=100)
    assert_clean_daemon("stale-marker", rc, out)
    assert fx.events("daemon_collect") == [100], fx.events("daemon_collect")

    fx = Fixture(tmp / "idle", clock=100)
    fx.uci_set({"lcd-dashboard.main.refresh": "5"})
    rc, out = fx.daemon_run(limit=120, clock=100)
    assert_clean_daemon("idle", rc, out)
    assert fx.events("daemon_collect") == list(range(100, 120, 5)), fx.events("daemon_collect")
    assert fx.events("daemon_render") == list(range(100, 120, 5)), fx.events("daemon_render")
    sleeps = [line.split() for line in fx.sleeps.read_text().splitlines() if line.strip()]
    assert all(int(duration) <= 1 for _, duration in sleeps), sleeps[-5:]
    print(f"idle wake cost: {len(sleeps)} sleeps with duration <= 1s, "
          f"{len(fx.events('daemon_collect'))} collects, "
          f"{len(fx.events('daemon_render'))} renders in 20s")
    print("ok panel-and-lifecycle")


def test_commit_before_redraw(tmp):
    for cmd in ("--set", "--reset"):
        for mode in ("healthy", "failed-redraw", "slow-redraw", "failed-commit"):
            name = f"commit-{cmd.strip('-')}-{mode}"
            fx = Fixture(tmp / name, clock=100)
            fx.uci_set({"lcd-dashboard.main.refresh": "900"})
            render_log = fx.logs["ctl_render"]
            if mode == "failed-redraw":
                executable(fx.tmp / "ctl_render-wrapper",
                           f"#!/bin/sh\nprintf '%s\\n' \"$(cat '{fx.clock}')\" >> '{render_log}'\nexit 42\n")
            elif mode == "slow-redraw":
                executable(fx.tmp / "ctl_render-wrapper",
                           f"#!/bin/sh\nprintf '%s\\n' \"$(cat '{fx.clock}')\" >> '{render_log}'\n/bin/sleep 2\nexit 0\n")
            args = ["--set", "refresh=5"] if cmd == "--set" else ["--reset"]
            actions = {"100": [args]}
            extra = {"LCD_TEST_COMMIT_CLOCK": "101"}
            if mode == "failed-commit":
                fail = fx.tmp / "uci-commit-fail"
                fail.write_text("fail\n")
                extra["UCI_COMMIT_FAIL"] = str(fail)
            rc, out = fx.daemon_run(limit=118, clock=100, actions=actions,
                                    extra_env=extra)
            assert_clean_daemon(name, rc, out)
            marker = (fx.run / "settings").exists()
            auto = fx.events("daemon_collect")
            if mode in ("healthy", "failed-redraw", "slow-redraw"):
                assert marker, (name, "successful commit did not notify")
                assert fx.events("ctl_collect") == [101], (name, fx.events("ctl_collect"))
                assert fx.events("ctl_render") == [101], (name, fx.events("ctl_render"))
                assert len(auto) > 1 and auto[1] <= 107, (name, auto)
                assert auto[1:] == list(range(auto[1], 118, 5)), (name, auto)
            else:
                assert not marker, (name, "failed commit notified")
                assert fx.events("ctl_collect") == [], (name, fx.events("ctl_collect"))
                assert auto == [100], (name, auto)
    print("ok commit-before-redraw")


def test_slow_redraw_async(tmp):
    fx = Fixture(tmp / "slow-async", clock=100)
    fx.uci_set({"lcd-dashboard.main.refresh": "900"})
    release = fx.tmp / "release-render"
    render_log = fx.logs["ctl_render"]
    executable(fx.tmp / "ctl_render-wrapper",
               f"#!/bin/sh\nprintf '%s\\n' \"$(cat '{fx.clock}')\" >> '{render_log}'\n"
               f"for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do\n"
               f"  [ -e '{release}' ] && break\n"
               f"  /bin/sleep 0.05\n"
               f"done\nexit 0\n")
    env = dict(fx.env, LCD_TEST_LIMIT="120", LCD_TEST_ACTIONS="{}", LCD_TEST_TICK_DELAY="2.0",
               LCD_TEST_ASYNC_CTL=str(fx.ctl), LCD_TEST_ASYNC_GATE=str(fx.tmp / "async-started"),
               LCD_TEST_ASYNC_AT="100", LCD_TEST_ASYNC_CLOCK="101",
               LCD_TEST_ASYNC_ARGS=json.dumps({"100": ["--set", "refresh=5"]}),
               LCD_TEST_ASYNC_LOG=str(fx.tmp / "async-ctl.log"))
    proc = subprocess.Popen([SH, str(fx.daemon)], env=env,
                            stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    marker_clock = None
    for _ in range(200):
        if (fx.run / "settings").exists():
            marker_clock = int(fx.clock.read_text().strip())
            break
        if int(fx.clock.read_text().strip()) >= 110:
            break
        time.sleep(0.05)
    release.write_text("go" + chr(10))
    out, _ = proc.communicate(timeout=60)
    output = out.decode(errors="replace")
    assert marker_clock is not None and marker_clock <= 102, (marker_clock, output)
    auto = fx.events("daemon_collect")
    assert len(auto) > 1 and auto[1] <= 107, (marker_clock, auto, output)
    assert len(fx.events("ctl_render")) == 1, fx.events("ctl_render")
    print(f"ok slow-redraw-async (marker at {marker_clock}, auto at {auto[1]})")


def test_delayed_view_rotation(tmp):
    fx = Fixture(tmp / "delayed-view", clock=100)
    fx.uci_set({"lcd-dashboard.main.refresh": "900",
                "lcd-dashboard.main.rotate_interval": "2",
                "lcd-dashboard.main.tile_rotate": "0",
                "lcd-dashboard.main.tile_pages": "sim,wifi;traffic,battery"})
    gate = fx.tmp / "publish-gate"
    fx.delay_view_until(gate)
    env = dict(fx.env, LCD_TEST_LIMIT="130", LCD_TEST_TICK_DELAY="1.5",
               LCD_TEST_ACTIONS=json.dumps({"103": [["__gate__", str(gate)]],
                                            "114": [["__gate__", str(gate)]]}),
               LCD_TEST_ASYNC_CTL=str(fx.ctl),
               LCD_TEST_ASYNC_GATE=str(fx.tmp / "async-started"),
               LCD_TEST_ASYNC_AT="100,111",
               LCD_TEST_ASYNC_ARGS=json.dumps({"100": ["--set", "tile_rotate=1"],
                                               "111": ["--set", "tile_rotate=0"]}),
               LCD_TEST_ASYNC_CLEAR_GATE=str(gate),
               LCD_TEST_ASYNC_LOG=str(fx.tmp / "async-ctl.log"))
    proc = subprocess.Popen([SH, str(fx.daemon)], env=env,
                            stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    out, _ = proc.communicate(timeout=90)
    output = out.decode(errors="replace")
    assert proc.returncode in (-signal.SIGTERM, 128 + signal.SIGTERM), (proc.returncode, output)
    renders = fx.events("daemon_render")
    assert [t for t in renders if t <= 114] == [100, 106, 108, 110, 112, 114], renders
    assert not any(t >= 116 for t in renders), ("rotation continued after disable", renders)
    assert fx.events("daemon_collect") == [100], ("rotation-only redraw collected", fx.events("daemon_collect"))
    assert len(fx.events("ctl_collect")) == 2, fx.events("ctl_collect")

    blank = Fixture(tmp / "delayed-view-blank", clock=100, brightness=0)
    blank.uci_set({"lcd-dashboard.main.refresh": "900",
                   "lcd-dashboard.main.rotate_interval": "2",
                   "lcd-dashboard.main.tile_rotate": "1",
                   "lcd-dashboard.main.tile_pages": "sim,wifi;traffic,battery"})
    rc, out = blank.daemon_run(limit=120, clock=100, actions={"100": [["--set", "tile_rotate=1"]]})
    assert_clean_daemon("delayed-view-blank", rc, out)
    assert blank.events("daemon_render") == [100], blank.events("daemon_render")
    assert blank.events("ctl_render") == [], blank.events("ctl_render")
    blank.brightness.write_text("1" + chr(10))
    blank.run_ctl("--redraw")
    assert len(blank.events("ctl_render")) == 1, blank.events("ctl_render")
    print("ok delayed-view-rotation")


def test_delayed_publication_refresh(tmp):
    for cmd in ("--set", "--reset"):
        for mode in ("delayed", "failed-commit"):
            name = f"delayed-pub-{cmd.strip('-')}-{mode}"
            fx = Fixture(tmp / name, clock=100)
            fx.uci_set({"lcd-dashboard.main.refresh": "900"})
            gate = fx.tmp / "publish-gate"
            fx.slow_collector_until(gate)
            args = ["--set", "refresh=5"] if cmd == "--set" else ["--reset"]
            extra = {"LCD_TEST_LIMIT": "130",
                     "LCD_TEST_TICK_DELAY": "1.5" if mode == "failed-commit" else "3.0",
                     "LCD_TEST_ACTIONS": "{}",
                     "LCD_TEST_ASYNC_CTL": str(fx.ctl),
                     "LCD_TEST_ASYNC_GATE": str(fx.tmp / "async-started"),
                     "LCD_TEST_ASYNC_AT": "100",
                     "LCD_TEST_ASYNC_CLOCK": "101",
                     "LCD_TEST_ASYNC_ARGS": json.dumps({"100": args}),
                     "LCD_TEST_ASYNC_LOG": str(fx.tmp / "async-ctl.log")}
            if mode == "failed-commit":
                fail = fx.tmp / "uci-commit-fail"
                fail.write_text("fail\n")
                extra["UCI_COMMIT_FAIL"] = str(fail)
            start_log = fx.logs["daemon_collect_start"]

            def release():
                for _ in range(400):
                    if len(start_log.read_text().splitlines()) >= 2:
                        break
                    time.sleep(0.05)
                fx.clock.write_text("110" + chr(10))
                gate.write_text("go" + chr(10))

            helper = None
            if mode == "delayed":
                helper = threading.Thread(target=release)
                helper.start()
            proc = subprocess.Popen([SH, str(fx.daemon)], env=dict(fx.env, **extra),
                                    stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
            out, _ = proc.communicate(timeout=120)
            if helper is not None:
                helper.join(timeout=5)
            output = out.decode(errors="replace")
            assert proc.returncode in (-signal.SIGTERM,
                                       128 + signal.SIGTERM), (name, proc.returncode, output)
            starts = fx.events("daemon_collect_start")
            dones = fx.events("daemon_collect_done")
            if mode == "delayed":
                assert fx.events("ctl_collect") == [101], (name, fx.events("ctl_collect"))
                assert starts[0] == 100 and len(starts) > 1 and starts[1] <= 107, (name, starts)
                assert len(dones) > 1 and dones[1] >= starts[1], (name, starts, dones)
                settings = (fx.run / "settings").read_text().split()[0]
                assert settings == "101", (name, settings)
                ready = fx.run / "view.ready"
                published = ready.read_text().split()[0] if ready.exists() else str(fx.events("ctl_render")[0])
                assert int(published) >= 110, (name, published)
                print(f"ok {name} (commit {settings}, start {starts[1]}, "
                      f"done {dones[1]}, publish {published})")
            else:
                assert not (fx.run / "settings").exists(), (name, "failed commit rescheduled")
                assert starts == [100], (name, starts)
    print("ok delayed-publication-refresh")


def test_failed_view_rename(tmp):
    cases = (
        ("set", ["--set", "refresh=5", "tile_rotate=0"]),
        ("reset", ["--reset"]),
    )
    for name, args in cases:
        fx = Fixture(tmp / f"failed-view-{name}", clock=100)
        fx.uci_set({"lcd-dashboard.main.refresh": "900",
                    "lcd-dashboard.main.tile_rotate": "1",
                    "lcd-dashboard.main.tile_pages": "sim,wifi;traffic,battery",
                    "lcd-dashboard.main.rotate_interval": "2"})
        code, out = fx.run_ctl("--set", "refresh=900", "tile_rotate=1",
                               "tile_pages=sim,wifi;traffic,battery",
                               "rotate_interval=2")
        assert code == 0, (name, out)
        ready_before = (fx.run / "view.ready").read_text()
        assert fx.view().get("tile_rotate") == "1", (name, fx.view())
        fx.arm_view_mv_failure(1)
        code, out = fx.run_ctl(*args)
        assert code != 0, (name, out)
        assert (fx.run / "settings").exists(), (name, "settings marker missing")
        assert (fx.run / "view.ready").read_text() == ready_before, \
            (name, "view.ready rewritten")
        assert fx.view().get("tile_rotate") == "1", (name, fx.view())
        assert fx.events("ctl_render") == [100], (name, fx.events("ctl_render"))
        assert fx.uci_get("lcd-dashboard.main.refresh") == "5", name
    print("ok failed-view-rename")


def test_failed_view_cadence(tmp):
    fx = Fixture(tmp / "failed-view-cadence", clock=100)
    fx.uci_set({"lcd-dashboard.main.refresh": "900",
                "lcd-dashboard.main.rotate_interval": "2",
                "lcd-dashboard.main.tile_rotate": "1",
                "lcd-dashboard.main.tile_pages": "sim,wifi;traffic,battery"})
    gate = fx.tmp / "publish-gate"
    fx.slow_collector_until(gate)
    fx.arm_view_mv_failure(2)
    env = dict(fx.env, LCD_TEST_LIMIT="130", LCD_TEST_TICK_DELAY="1.5",
               LCD_TEST_ACTIONS=json.dumps({"103": [["__gate__", str(gate)]]}),
               LCD_TEST_ASYNC_CTL=str(fx.ctl),
               LCD_TEST_ASYNC_GATE=str(fx.tmp / "async-started"),
               LCD_TEST_ASYNC_AT="100",
               LCD_TEST_ASYNC_CLOCK="101",
               LCD_TEST_ASYNC_ARGS=json.dumps(
                   {"100": ["--set", "refresh=5", "tile_rotate=0"]}),
               LCD_TEST_ASYNC_LOG=str(fx.tmp / "async-ctl.log"))
    proc = subprocess.Popen([SH, str(fx.daemon)], env=env,
                            stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    out, _ = proc.communicate(timeout=90)
    output = out.decode(errors="replace")
    assert proc.returncode in (-signal.SIGTERM, 128 + signal.SIGTERM), \
        (proc.returncode, output)
    renders = fx.events("daemon_render")
    assert renders[:3] == [100, 102, 104], renders
    auto = fx.events("daemon_collect")
    assert auto[0] == 100 and len(auto) > 1 and auto[1] <= 107, auto
    assert not (fx.run / "view.ready").exists(), "failed publication wrote view.ready"
    assert fx.events("ctl_collect") == [101], fx.events("ctl_collect")
    print("ok failed-view-cadence")


def test_short_view_write(tmp):
    fx = Fixture(tmp / "short-view-write", clock=100)
    fx.uci_set({"lcd-dashboard.main.refresh": "900",
                "lcd-dashboard.main.tile_rotate": "1",
                "lcd-dashboard.main.tile_pages": "sim,wifi;traffic,battery",
                "lcd-dashboard.main.rotate_interval": "2"})
    code, out = fx.run_ctl("--set", "refresh=900", "tile_rotate=1",
                           "tile_pages=sim,wifi;traffic,battery",
                           "rotate_interval=2")
    assert code == 0, out
    view_before = (fx.run / "view").read_text()
    ready_before = (fx.run / "view.ready").read_text()
    fx.short_view_collect()
    code, out = fx.run_ctl("--set", "refresh=5", "tile_rotate=0")
    assert code != 0, out
    assert (fx.run / "view").read_text() == view_before
    assert (fx.run / "view.ready").read_text() == ready_before
    assert fx.events("ctl_render") == [100], fx.events("ctl_render")
    assert fx.uci_get("lcd-dashboard.main.refresh") == "5"
    print("ok short-view-write")


def main():
    tmp = pathlib.Path(os.environ["LCD_TEST_TMP"])
    test_decimal_rotation(tmp)
    test_invalid_timing(tmp)
    test_long_to_short(tmp)
    test_reverse_and_reset(tmp)
    test_panel_and_lifecycle(tmp)
    test_commit_before_redraw(tmp)
    test_slow_redraw_async(tmp)
    test_delayed_view_rotation(tmp)
    test_failed_view_rename(tmp)
    test_failed_view_cadence(tmp)
    test_short_view_write(tmp)
    test_delayed_publication_refresh(tmp)
    print("timing checks passed")


if __name__ == "__main__":
    main()
