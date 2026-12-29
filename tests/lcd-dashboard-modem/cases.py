#!/usr/bin/env python3
"""Offline modem-link checks for the LCD dashboard collector."""
import json
import os
import pathlib
import subprocess
import sys
import time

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
status = os.environ.get("LCD_TEST_UBUS_FILE")
path = pathlib.Path(status) if status else (tmp / "ubus.json")
text = path.read_text() if path.exists() else ""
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
import time

args = sys.argv[1:]
tmp = pathlib.Path(os.environ["LCD_TEST_TMP"])
gate = os.environ.get("LCD_TEST_IP_GATE")
if gate:
    pathlib.Path(gate).write_text("entered" + chr(10))
    release = os.environ.get("LCD_TEST_IP_RELEASE")
    for _ in range(300):
        if release and pathlib.Path(release).exists():
            break
        time.sleep(0.05)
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
        if uptime is not None:
            self.uptime.write_text(f"{uptime:.3f} 0\n")
        result = subprocess.run([str(self.collector)], env=self.env,
                                stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                timeout=30)
        assert result.returncode == 0, result.stdout.decode(errors="replace")
        return self.read_state()

    def read_state(self):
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


def test_overlap_disconnect_order(tmp):
    fx = Fixture(tmp / "overlap-disconnect")
    fx.uci_set({"network.lan.ipaddr": "192.168.8.1"})
    fx.set_ips({"wwan1": "100.64.9.7"})
    fx.set_net("wwan1", 4000, 2000, ifindex=9)
    fx.set_modem({"up": True, "device": "wwan0", "l3_device": "wwan1"})
    state, prev = fx.collect(100.0)
    assert state["ip"] == "100.64.9.7" and prev == "100000 4000 2000 wwan1:9", (state, prev)
    fx.set_net("wwan1", 9000, 7000, ifindex=9)
    state, prev = fx.collect(105.0)
    assert state["speed"] == "2000" and prev == "105000 9000 7000 wwan1:9", (state, prev)

    up_file = tmp / "overlap-disconnect" / "ubus-up.json"
    down_file = tmp / "overlap-disconnect" / "ubus-down.json"
    up_file.write_text(json.dumps({"up": True, "device": "wwan0", "l3_device": "wwan1"}))
    down_file.write_text(json.dumps({"up": False, "device": "wwan0", "l3_device": "wwan1"}))
    gate = tmp / "overlap-disconnect" / "old-entered-ip"
    release = tmp / "overlap-disconnect" / "release-old"
    old_env = dict(fx.env, LCD_TEST_UBUS_FILE=str(up_file),
                   LCD_TEST_IP_GATE=str(gate), LCD_TEST_IP_RELEASE=str(release))
    old = subprocess.Popen([str(fx.collector)], env=old_env,
                           stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    for _ in range(200):
        if gate.exists():
            break
        time.sleep(0.05)
    assert gate.exists(), "older collector never reached the IPv4 lookup"
    down_env = dict(fx.env, LCD_TEST_UBUS_FILE=str(down_file))
    newer = subprocess.Popen([str(fx.collector)], env=down_env,
                             stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    time.sleep(0.3)
    release.write_text("go" + chr(10))
    old_out, _ = old.communicate(timeout=30)
    assert old.returncode == 0, old_out.decode(errors="replace")
    newer_out, _ = newer.communicate(timeout=30)
    assert newer.returncode == 0, newer_out.decode(errors="replace")
    state, prev = fx.read_state()
    assert state["ip"] == "192.168.8.1", (state, prev)
    check_traffic(state, 0, 0, 0)
    assert prev is None, ("newer disconnect overwritten by older sample", prev)

    fx.set_modem({"up": True, "device": "wwan0", "l3_device": "wwan1"})
    fx.set_net("wwan1", 10000, 8000, ifindex=9)
    state, prev = fx.collect(115.0)
    assert state["ip"] == "100.64.9.7" and prev == "115000 10000 8000 wwan1:9", (state, prev)
    check_traffic(state, 0, 0, 0)
    fx.set_net("wwan1", 15000, 13000, ifindex=9)
    state, prev = fx.collect(120.0)
    check_traffic(state, 2000, 1, 1)
    print("ok overlap-disconnect-order")


def test_missing_rx_keeps_wan_ip(tmp):
    fx = Fixture(tmp / "missing-rx")
    fx.uci_set({"network.lan.ipaddr": "192.168.8.1"})
    fx.set_ips({"wwan1": "100.64.9.7"})
    fx.set_net("wwan1", 4000, 2000, ifindex=9)
    fx.set_modem({"up": True, "device": "wwan0", "l3_device": "wwan1"})
    state, prev = fx.collect(100.0)
    assert state["ip"] == "100.64.9.7" and prev == "100000 4000 2000 wwan1:9", (state, prev)
    (fx.sysnet / "wwan1" / "statistics" / "rx_bytes").unlink()
    state, prev = fx.collect(105.0)
    assert state["ip"] == "100.64.9.7", ("active WAN IP lost", state)
    check_traffic(state, 0, 0, 0)
    assert prev is None, ("unusable baseline retained", prev)
    fx.set_net("wwan1", 4000, 2000, ifindex=9)
    state, prev = fx.collect(110.0)
    assert state["ip"] == "100.64.9.7" and prev == "110000 4000 2000 wwan1:9", (state, prev)
    check_traffic(state, 0, 0, 0)
    fx.set_net("wwan1", 9000, 7000, ifindex=9)
    state, prev = fx.collect(115.0)
    check_traffic(state, 2000, 1, 1)
    print("ok missing-rx-keeps-wan-ip")


def test_invalid_uptime(tmp):
    fx = Fixture(tmp / "invalid-uptime")
    fx.set_ips({"wwan1": "100.64.9.7"})
    fx.set_net("wwan1", 4000, 2000, ifindex=9)
    fx.set_modem({"up": True, "device": "wwan0", "l3_device": "wwan1"})
    state, prev = fx.collect(100.0)
    assert state["ip"] == "100.64.9.7" and prev == "100000 4000 2000 wwan1:9", (state, prev)
    fx.uptime.write_text("not-a-number\n")
    fx.set_net("wwan1", 9000, 7000, ifindex=9)
    state, prev = fx.collect(None)
    assert state["ip"] == "100.64.9.7", (state, prev)
    check_traffic(state, 0, 0, 0)
    assert prev is None, ("invalid uptime stored as baseline", prev)
    state, prev = fx.collect(105.0)
    assert prev == "105000 9000 7000 wwan1:9", (state, prev)
    check_traffic(state, 0, 0, 0)
    fx.set_net("wwan1", 14000, 12000, ifindex=9)
    state, prev = fx.collect(110.0)
    assert prev == "110000 14000 12000 wwan1:9", (state, prev)
    check_traffic(state, 2000, 1, 1)
    print("ok invalid-uptime")


def main():
    tmp = pathlib.Path(os.environ["LCD_TEST_TMP"])
    test_healthy_control(tmp)
    test_renumber(tmp)
    test_disconnect_and_recover(tmp)
    test_sample_validity(tmp)
    test_query_limits(tmp)
    test_overlap_disconnect_order(tmp)
    test_missing_rx_keeps_wan_ip(tmp)
    test_invalid_uptime(tmp)
    print("modem checks passed")


if __name__ == "__main__":
    main()
