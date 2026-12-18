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


def main():
    with tempfile.TemporaryDirectory(prefix="lcd-pipeline-") as tmp:
        tmp = pathlib.Path(tmp)
        (tmp / "ctl").mkdir()
        harness = Harness(tmp / "ctl")
        test_long_page_list(harness)
    print("pipeline checks passed")


if __name__ == "__main__":
    main()
