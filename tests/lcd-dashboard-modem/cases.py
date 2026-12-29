#!/usr/bin/env python3
"""Offline modem-link checks for the LCD dashboard collector."""
import json
import os
import pathlib
import subprocess
import sys

ROOT = pathlib.Path(os.environ.get("ROOT", pathlib.Path(__file__).resolve().parents[2]))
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
if command in ("commit", "show"):
    sys.exit(0)
sys.exit(1)
'''

FAKE_UBUS = '''#!/usr/bin/env python3
import os
import pathlib
import sys

tmp = pathlib.Path(os.environ["LCD_TEST_TMP"])
with open(tmp / "ubus.log", "a") as log:
    log.write(" ".join(sys.argv[1:]) + "\\n")
if (tmp / "ubus.fail").exists():
    sys.exit(124)
text = (tmp / "ubus.json").read_text() if (tmp / "ubus.json").exists() else ""
if text:
    sys.stdout.write(text)
'''

FAKE_JSONFILTER = '''#!/usr/bin/env python3
import json
import sys

expr = sys.argv[-1]
data = sys.stdin.read()
try:
    obj = json.loads(data)
except ValueError as exc:
    sys.stderr.write(f"Failed to parse JSON data: {exc}\\n")
    sys.exit(126)
if expr == "@.up":
    key = "up"
elif expr == '@["l3_device"]':
    key = "l3_device"
else:
    sys.exit(1)
if key not in obj:
    sys.exit(1)
value = obj[key]
if isinstance(value, bool):
    print("true" if value else "false")
elif isinstance(value, str):
    print(value)
else:
    print(json.dumps(value))
'''

FAKE_IP = '''#!/usr/bin/env python3
import json
import os
import pathlib
import sys

args = sys.argv[1:]
tmp = pathlib.Path(os.environ["LCD_TEST_TMP"])
if "-brief" in args:
    sys.exit(0)
if "-4" in args and "show" in args and "dev" in args:
    dev = args[args.index("dev") + 1]
    path = tmp / "ip.json"
    if path.exists():
        addresses = json.loads(path.read_text())
        addr = addresses.get(dev, "")
        if addr:
            print(f"inet {addr}/24 brd 10.0.0.255 scope global {dev}")
            sys.exit(0)
    sys.exit(1)
sys.exit(1)
'''

FAKE_TIMEOUT = '''#!/bin/sh
shift
exec "$@"
'''

FAKE_EMPTY = '''#!/bin/sh
exit 1
'''


def executable(path, text):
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
    def __init__(self, tmp):
        self.tmp = pathlib.Path(tmp)
        self.tmp.mkdir(parents=True, exist_ok=True)
        self.bin = self.tmp / "bin"
        self.bin.mkdir()
        self.run = self.tmp / "run"
        self.run.mkdir()
        self.sysnet = self.tmp / "sys-net"
        self.sysnet.mkdir()
        self.uptime = self.tmp / "uptime"
        self.uptime.write_text("100.000 0\n")
        self.uci_file = self.tmp / "uci.json"
        self.uci_file.write_text("{}")
        self.ubus_log = self.tmp / "ubus.log"
        self.ubus_log.write_text("")
        self.env = dict(os.environ,
                        PATH=str(self.bin) + ":" + os.environ["PATH"],
                        UCI_FAKE=str(self.uci_file),
                        LCD_TEST_TMP=str(self.tmp))
        executable(self.bin / "uci", FAKE_UCI)
        executable(self.bin / "ubus", FAKE_UBUS)
        executable(self.bin / "jsonfilter", FAKE_JSONFILTER)
        executable(self.bin / "ip", FAKE_IP)
        executable(self.bin / "timeout", FAKE_TIMEOUT)
        for tool in ("mmcli", "qmicli", "iw"):
            executable(self.bin / tool, FAKE_EMPTY)
        source = (FILES / "lcd-dashboard-collect").read_text()
        source = repath(source, self.run)
        source = source.replace("/sys/class/net", str(self.sysnet))
        source = source.replace("/proc/uptime", str(self.uptime))
        self.collector = self.tmp / "lcd-dashboard-collect"
        executable(self.collector, source)

    def uci_set(self, data):
        self.uci_file.write_text(json.dumps(data))

    def set_modem(self, obj=None, raw=None, fail=False):
        path = self.tmp / "ubus.fail"
        if fail:
            path.write_text("fail\n")
        else:
            path.unlink(missing_ok=True)
        json_path = self.tmp / "ubus.json"
        json_path.unlink(missing_ok=True)
        if raw is not None:
            json_path.write_text(raw)
        elif obj is not None:
            json_path.write_text(json.dumps(obj))

    def set_ips(self, addresses):
        (self.tmp / "ip.json").write_text(json.dumps(addresses))

    def set_net(self, dev, rx, tx, ifindex=2, present=True):
        base = self.sysnet / dev
        if not present:
            import shutil
            shutil.rmtree(base, ignore_errors=True)
            return
        (base / "statistics").mkdir(parents=True, exist_ok=True)
        (base / "statistics" / "rx_bytes").write_text(str(rx) + "\n")
        (base / "statistics" / "tx_bytes").write_text(str(tx) + "\n")
        if ifindex is not None:
            (base / "ifindex").write_text(str(ifindex) + "\n")
        else:
            (base / "ifindex").unlink(missing_ok=True)

    def collect(self, uptime):
        self.uptime.write_text(f"{uptime:.3f} 0\n")
        result = subprocess.run([str(self.collector)], env=self.env,
                                stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                timeout=30)
        assert result.returncode == 0, result.stdout.decode(errors="replace")
        state = {}
        for line in (self.run / "state").read_text().splitlines():
            if "=" in line:
                key, value = line.split("=", 1)
                state[key] = value
        prev = (self.run / "net_prev").read_text().strip() if (self.run / "net_prev").exists() else None
        return state, prev

    def ubus_calls(self):
        return [line for line in self.ubus_log.read_text().splitlines() if line.strip()]


def check_traffic(state, speed, rx_active, tx_active):
    assert state["speed"] == str(speed), state
    assert state["rx_active"] == str(rx_active), state
    assert state["tx_active"] == str(tx_active), state


def test_healthy_control(tmp):
    fx = Fixture(tmp / "healthy")
    fx.uci_set({"network.lan.ipaddr": "192.168.8.1"})
    fx.set_ips({"wwan0": "100.64.5.6"})
    fx.set_net("wwan0", 4000, 2000, ifindex=2)
    fx.set_modem({"up": True, "device": "wwan0", "l3_device": "wwan0"})
    state, prev = fx.collect(100.0)
    assert state["ip"] == "100.64.5.6", state
    check_traffic(state, 0, 0, 0)
    assert state["rx"] == "4000" and state["tx"] == "2000", state
    fx.set_net("wwan0", 9000, 7000, ifindex=2)
    state, prev = fx.collect(105.0)
    assert state["ip"] == "100.64.5.6", state
    check_traffic(state, 2000, 1, 1)
    assert state["rx"] == "9000" and state["tx"] == "7000", state
    state, prev = fx.collect(110.0)
    check_traffic(state, 0, 0, 0)
    assert len(fx.ubus_calls()) == 3, fx.ubus_calls()
    print("ok healthy-control")


def test_renumber(tmp):
    fx = Fixture(tmp / "renumber")
    fx.uci_set({"network.lan.ipaddr": "192.168.8.1"})
    fx.set_ips({"wwan0": "100.64.5.6", "wwan1": "100.64.9.7"})
    fx.set_net("wwan0", 4000, 2000, ifindex=2)
    fx.set_net("wwan1", 100, 50, ifindex=3)
    fx.set_modem({"up": True, "device": "wwan0", "l3_device": "wwan0"})
    state, _ = fx.collect(100.0)
    assert state["ip"] == "100.64.5.6" and state["speed"] == "0", state
    fx.set_modem({"up": True, "device": "wwan0", "l3_device": "wwan1"})
    state, _ = fx.collect(105.0)
    assert state["ip"] == "100.64.9.7", state
    check_traffic(state, 0, 0, 0)
    fx.set_net("wwan1", 5100, 5050, ifindex=3)
    state, _ = fx.collect(110.0)
    assert state["ip"] == "100.64.9.7", state
    check_traffic(state, 2000, 1, 1)
    assert state["rx"] == "5100" and state["tx"] == "5050", state

    fx2 = Fixture(tmp / "renumber-lower")
    fx2.uci_set({"network.lan.ipaddr": "192.168.8.1"})
    fx2.set_ips({"wwan0": "100.64.5.6", "wwan1": "100.64.9.7"})
    fx2.set_net("wwan0", 90000, 80000, ifindex=2)
    fx2.set_net("wwan1", 100, 50, ifindex=3)
    fx2.set_modem({"up": True, "device": "wwan0", "l3_device": "wwan0"})
    fx2.collect(100.0)
    fx2.set_modem({"up": True, "device": "wwan0", "l3_device": "wwan1"})
    state, _ = fx2.collect(105.0)
    check_traffic(state, 0, 0, 0)
    fx2.set_net("wwan1", 5100, 5050, ifindex=3)
    state, _ = fx2.collect(110.0)
    check_traffic(state, 2000, 1, 1)
    print("ok renumber")


def test_disconnect_and_recover(tmp):
    cases = [
        ("down-with-device", {"up": False, "device": "wwan0", "l3_device": "wwan0"}),
        ("no-l3-device", {"up": True, "device": "wwan0"}),
        ("malformed", None),
        ("bad-name", {"up": True, "l3_device": "wwan0 wwan1"}),
        ("path-name", {"up": True, "l3_device": "../evil"}),
        ("long-name", {"up": True, "l3_device": "wwan0123456789abcdef"}),
        ("array-name", {"up": True, "l3_device": ["wwan0", "wwan1"]}),
    ]
    for name, obj in cases:
        fx = Fixture(tmp / name)
        fx.uci_set({"network.lan.ipaddr": "192.168.8.1"})
        fx.set_ips({"wwan0": "100.64.5.6"})
        fx.set_net("wwan0", 4000, 2000, ifindex=2)
        fx.set_modem({"up": True, "device": "wwan0", "l3_device": "wwan0"})
        state, _ = fx.collect(100.0)
        assert state["ip"] == "100.64.5.6", (name, state)
        if obj is None:
            fx.set_modem(raw="{")
        else:
            fx.set_modem(obj)
        state, _ = fx.collect(105.0)
        assert state["ip"] == "192.168.8.1", (name, state)
        check_traffic(state, 0, 0, 0)
        assert (fx.run / "net_prev").exists() is False, (name, "stale baseline")

    fx = Fixture(tmp / "query-fail")
    fx.uci_set({})
    fx.set_modem(fail=True)
    state, _ = fx.collect(100.0)
    assert state["ip"] == "NONE", state
    check_traffic(state, 0, 0, 0)

    fx = Fixture(tmp / "missing-link")
    fx.set_ips({"wwan0": "100.64.5.6"})
    fx.set_modem({"up": True, "l3_device": "wwan0"})
    state, _ = fx.collect(100.0)
    fx.set_net("wwan0", 0, 0, present=False)
    state, _ = fx.collect(105.0)
    assert state["ip"] == "NONE", state
    check_traffic(state, 0, 0, 0)
    assert not (fx.run / "net_prev").exists()

    fx = Fixture(tmp / "ipv6-only")
    fx.uci_set({"network.lan.ipaddr": "192.168.8.1"})
    fx.set_ips({})
    fx.set_net("wwan1", 4000, 2000, ifindex=3)
    fx.set_modem({"up": True, "device": "wwan0", "l3_device": "wwan1"})
    state, _ = fx.collect(100.0)
    assert state["ip"] == "192.168.8.1", state
    fx.set_net("wwan1", 9000, 7000, ifindex=3)
    state, _ = fx.collect(105.0)
    assert state["ip"] == "192.168.8.1", state
    check_traffic(state, 2000, 1, 1)

    fx = Fixture(tmp / "recover")
    fx.uci_set({"network.lan.ipaddr": "192.168.8.1"})
    fx.set_ips({"wwan1": "100.64.9.7"})
    fx.set_net("wwan1", 4000, 2000, ifindex=3)
    fx.set_modem(fail=True)
    state, _ = fx.collect(100.0)
    assert state["ip"] == "192.168.8.1" and state["speed"] == "0", state
    fx.set_modem({"up": True, "device": "wwan0", "l3_device": "wwan1"})
    state, _ = fx.collect(105.0)
    assert state["ip"] == "100.64.9.7", state
    check_traffic(state, 0, 0, 0)
    fx.set_net("wwan1", 9000, 7000, ifindex=3)
    state, _ = fx.collect(110.0)
    check_traffic(state, 2000, 1, 1)
    print("ok disconnect-and-recover")


def test_sample_validity(tmp):
    fx = Fixture(tmp / "old-cache")
    fx.uci_set({"network.lan.ipaddr": "192.168.8.1"})
    fx.set_ips({"wwan0": "100.64.5.6"})
    fx.set_net("wwan0", 4000, 2000, ifindex=2)
    fx.set_modem({"up": True, "device": "wwan0", "l3_device": "wwan0"})
    (fx.run / "net_prev").write_text("95000 4000 2000\n")
    state, prev = fx.collect(100.0)
    check_traffic(state, 0, 0, 0)
    assert len(prev.split()) == 4, prev

    (fx.run / "net_prev").write_text("garbage\n")
    state, _ = fx.collect(105.0)
    check_traffic(state, 0, 0, 0)
    fx.set_net("wwan0", 9000, 7000, ifindex=2)
    state, _ = fx.collect(110.0)
    check_traffic(state, 2000, 1, 1)

    (fx.run / "net_prev").write_text("109999 9000 x 2\n")
    state, _ = fx.collect(115.0)
    check_traffic(state, 0, 0, 0)

    fx.set_net("wwan0", 1000, 1000, ifindex=2)
    state, _ = fx.collect(120.0)
    check_traffic(state, 0, 0, 0)
    fx.set_net("wwan0", 6000, 6000, ifindex=2)
    state, _ = fx.collect(125.0)
    check_traffic(state, 2000, 1, 1)

    fx.set_net("wwan0", 11000, 11000, ifindex=9)
    state, _ = fx.collect(130.0)
    check_traffic(state, 0, 0, 0)
    fx.set_net("wwan0", 16000, 16000, ifindex=9)
    state, _ = fx.collect(135.0)
    check_traffic(state, 2000, 1, 1)

    (fx.run / "net_prev").write_text("140000 16000 16000 wwan0:9\n")
    state, _ = fx.collect(135.0)
    check_traffic(state, 0, 0, 0)

    fx.set_net("wwan0", 16000, 16000, ifindex=9)
    results = []
    with concurrent_processes([
        lambda: subprocess.run([str(fx.collector)], env=fx.env,
                               stdout=subprocess.PIPE, stderr=subprocess.STDOUT),
        lambda: subprocess.run([str(fx.collector)], env=fx.env,
                               stdout=subprocess.PIPE, stderr=subprocess.STDOUT),
    ]) as outputs:
        results = outputs
    assert all(r.returncode == 0 for r in results), results
    parts = (fx.run / "net_prev").read_text().split()
    assert len(parts) == 4 and all(p.isdigit() or ":" in p for p in parts), parts
    state = {}
    for line in (fx.run / "state").read_text().splitlines():
        if "=" in line:
            k, v = line.split("=", 1)
            state[k] = v
    assert int(state["speed"]) <= 1000, state
    print("ok sample-validity")


class concurrent_processes:
    def __init__(self, funcs):
        self.funcs = funcs
        self.outputs = None

    def __enter__(self):
        procs = []
        for func in self.funcs:
            import threading
            result = {}
            thread = threading.Thread(target=lambda f=func, r=result: r.update(value=f()))
            thread.start()
            procs.append((thread, result))
        for thread, _ in procs:
            thread.join()
        self.outputs = [r["value"] for _, r in procs]
        return self.outputs

    def __exit__(self, *args):
        return False


def test_query_limits(tmp):
    fx = Fixture(tmp / "query-limits")
    fx.set_ips({"wwan1": "100.64.9.7"})
    fx.set_net("wwan1", 4000, 2000, ifindex=3)
    fx.set_modem({"up": True, "device": "wwan0", "l3_device": "wwan1"})
    fx.collect(100.0)
    fx.collect(105.0)
    calls = fx.ubus_calls()
    assert len(calls) == 2, calls
    assert all(call == "-t 2 call network.interface.modem status" for call in calls), calls
    print(f"ok query-limits ({len(calls)} ubus calls for 2 collections)")


def main():
    tmp = pathlib.Path(os.environ["LCD_TEST_TMP"])
    test_healthy_control(tmp)
    test_renumber(tmp)
    test_disconnect_and_recover(tmp)
    test_sample_validity(tmp)
    test_query_limits(tmp)
    print("modem checks passed")


if __name__ == "__main__":
    main()
