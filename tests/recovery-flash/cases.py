#!/usr/bin/env python3
import hashlib
import os
import pathlib
import shutil
import subprocess
import sys
import tempfile

HERE = pathlib.Path(__file__).resolve().parent
ROOT = pathlib.Path(os.environ.get("ROOT") or HERE.parent.parent)
FIXTURES = HERE / "fixtures"
LCD_FIXTURE = FIXTURES / "sysupgrade-mf800b-lcd.bin"
SIBLING_FIXTURE = FIXTURES / "sysupgrade-mf800b.bin"
LCD_SHA256 = "4566d9281912beac91ab6a0e1f10d32d4c314674dd54d9d7a6ef58336bbb60ec"
SIBLING_SHA256 = "4b4e3896d05e07b92eda750bccb8a491ec81d17c1f5d38a0a1aadac16795ba88"
CGI = pathlib.Path(os.environ.get("RECOVERY_TEST_CGI") or ROOT / "msm89xx/recovery/irfs/www/cgi-bin/flash")
LIB = ROOT / "msm89xx/recovery/irfs/www/cgi-bin/lib.sh"
SUCCESS_OPS = [
    "dd of=/fixture/boot",
    "dd of=/fixture/rootfs",
    "dd of=/fixture/rootfs_data",
    "sync",
]


def fail(message):
    print(f"recovery-flash: {message}", file=sys.stderr)
    sys.exit(2)


def sha256(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def first_line(command):
    proc = subprocess.run(command, capture_output=True, text=True)
    lines = (proc.stdout or proc.stderr).splitlines()
    return lines[0].strip() if lines else "unknown"


def busybox_path():
    value = os.environ.get("RECOVERY_TEST_BUSYBOX", "").strip()
    if value:
        path = pathlib.Path(value)
        if not path.is_file():
            fail(f"RECOVERY_TEST_BUSYBOX is not a file: {value}")
        return path
    found = shutil.which("busybox")
    if not found:
        fail("busybox not found; set RECOVERY_TEST_BUSYBOX or install busybox-static")
    return pathlib.Path(found)


def verify_fixture(path, expected):
    if not path.is_file():
        fail(f"missing fixture: {path}")
    digest = sha256(path)
    if digest != expected:
        fail(f"fixture digest changed: {path} is {digest}, expected {expected}")


def write_script(path, body):
    path.write_text("#!/bin/busybox sh\n" + body)
    path.chmod(0o755)


def copy_host_shell(root):
    shell = pathlib.Path(os.environ.get("RECOVERY_TEST_SHELL", "/bin/sh")).resolve()
    dest = root / "bin/sh"
    shutil.copyfile(shell, dest)
    dest.chmod(0o755)
    proc = subprocess.run(["ldd", str(shell)], capture_output=True, text=True)
    for line in proc.stdout.splitlines():
        if "=>" in line:
            lib = line.split("=>", 1)[1].split("(", 1)[0].strip()
        else:
            lib = line.split("(", 1)[0].strip()
        if not lib or lib == "not found" or not lib.startswith("/"):
            continue
        target = root / lib.lstrip("/")
        target.parent.mkdir(parents=True, exist_ok=True)
        if not target.exists():
            shutil.copyfile(lib, target)
            target.chmod(0o755)
    return shell


def build_root(busybox, use_busybox_shell=False):
    root = pathlib.Path(tempfile.mkdtemp(prefix="recovery-flash-root-"))
    for name in ("bin", "www/cgi-bin", "stub", "dev", "proc", "tmp"):
        (root / name).mkdir(parents=True, exist_ok=True)
    shutil.copyfile(busybox, root / "bin/busybox")
    (root / "bin/busybox").chmod(0o755)
    shell = None
    if not use_busybox_shell:
        shell = copy_host_shell(root)
    for applet in (
        "awk", "basename", "cat", "crc32", "grep", "head", "mkdir", "mktemp",
        "od", "rm", "sed", "sort", "tail", "tar", "tr", "wc",
    ):
        os.symlink("/bin/busybox", root / "stub" / applet)
    write_script(
        root / "stub/df",
        '''n=0
[ -f /tmp/df_calls ] && n=$(cat /tmp/df_calls)
n=$((n + 1))
echo "$n" > /tmp/df_calls
if [ "$n" -eq 1 ]; then avail=$(cat /tmp/df_before); else avail=$(cat /tmp/df_after); fi
printf 'Filesystem 1K-blocks Used Available Use%% Mounted on\\n'
printf 'fixture 300000 0 %s 0%% /tmp\\n' "$avail"
''',
    )
    write_script(
        root / "stub/dd",
        '''printf 'dd %s\\n' "$2" >> /tmp/ops.log
fault=$(cat /tmp/fault 2>/dev/null)
if [ -n "$fault" ] && [ "$2" = "of=$fault" ]; then exit 5; fi
exit 0
''',
    )
    write_script(
        root / "stub/sync",
        '''printf 'sync\\n' >> /tmp/ops.log
fault=$(cat /tmp/fault 2>/dev/null)
[ "$fault" != sync ] || exit 5
exit 0
''',
    )
    for name in ("reboot", "reset"):
        write_script(
            root / "bin" / name,
            f"printf '{name}\\n' >> /tmp/ops.log\n",
        )
    shutil.copyfile(CGI, root / "www/cgi-bin/flash")
    (root / "www/cgi-bin/flash").chmod(0o755)
    (root / "www/cgi-bin/lib.sh").write_text(
        LIB.read_text()
        + '''
find_part() {
    case "$1" in
        boot|rootfs|rootfs_data) printf '/fixture/%s\\n' "$1" ;;
        *) return 1 ;;
    esac
}
part_size() {
    case "$1" in
        /fixture/boot) echo 67108864 ;;
        /fixture/rootfs) echo 134217728 ;;
        /fixture/rootfs_data) echo 3461315072 ;;
        *) return 1 ;;
    esac
}
'''
    )
    return root, shell


def run_case(base, root, bwrap, label, body, shell, *, mode="mode=sysupgrade",
             identity="mf800b-lcd,generic", before=120000, after=120000, fault=""):
    case = base / label
    case.mkdir()
    if identity is not None:
        (case / "sysinfo").mkdir()
        (case / "sysinfo/board_name").write_text(identity + "\n")
    (case / "df_before").write_text(str(before))
    (case / "df_after").write_text(str(after))
    (case / "fault").write_text(fault)
    if shell is None:
        shell_command = ["/bin/busybox", "sh", "/www/cgi-bin/flash"]
    else:
        shell_command = ["/bin/sh", "/www/cgi-bin/flash"]
    command = [
        bwrap, "--unshare-user", "--unshare-net", "--unshare-pid", "--die-with-parent",
        "--ro-bind", str(root), "/", "--dev", "/dev", "--proc", "/proc",
        "--bind", str(case), "/tmp",
        "--setenv", "PATH", "/stub:/bin:/sbin:/usr/bin:/usr/sbin",
        "--setenv", "REQUEST_METHOD", "POST",
        "--setenv", "QUERY_STRING", mode,
        "--setenv", "CONTENT_LENGTH", str(len(body)),
        *shell_command,
    ]
    proc = subprocess.run(command, input=body, stdout=subprocess.PIPE,
                          stderr=subprocess.STDOUT, timeout=60)
    output = proc.stdout.decode(errors="replace")
    ops_path = case / "ops.log"
    ops = ops_path.read_text().splitlines() if ops_path.exists() else []
    return proc.returncode, output, ops


def main():
    busybox = busybox_path()
    bwrap = shutil.which("bwrap")
    if not bwrap:
        fail("bwrap not found")
    if not CGI.is_file():
        fail(f"recovery CGI not found: {CGI}")
    if not LIB.is_file():
        fail(f"recovery library not found: {LIB}")
    verify_fixture(LCD_FIXTURE, LCD_SHA256)
    verify_fixture(SIBLING_FIXTURE, SIBLING_SHA256)

    use_busybox_shell = os.environ.get("RECOVERY_TEST_SHELL", "") == "busybox"
    print(f"runtime busybox applets: {first_line([str(busybox), '--help'])}")
    if use_busybox_shell:
        print("runtime shell: /bin/busybox sh")
    else:
        print(f"runtime shell: {os.environ.get('RECOVERY_TEST_SHELL', '/bin/sh')} -> {pathlib.Path(os.environ.get('RECOVERY_TEST_SHELL', '/bin/sh')).resolve()}")
    print(f"runtime cgi: {CGI} sha256 {sha256(CGI)}")
    print(f"runtime bwrap: {first_line([bwrap, '--version'])}")

    lcd = LCD_FIXTURE.read_bytes()
    sibling = SIBLING_FIXTURE.read_bytes()
    corrupt = bytearray(lcd)
    corrupt[len(corrupt) // 2] ^= 0xFF
    corrupt = bytes(corrupt)

    cases = [
        ("matching-lcd", dict(body=lcd), True,
         ["DONE", "runtime board: mf800b-lcd,generic", "board: sysupgrade-generic-mf800b-lcd"],
         SUCCESS_OPS),
        ("plain-sibling", dict(body=sibling), False,
         ["ERROR: image is not for this board"], []),
        ("missing-identity", dict(body=lcd, identity=None), False,
         ["ERROR: no runtime board identity"], []),
        ("raw-lcd-refusal", dict(body=b"raw-image\n", mode="mode=partition&target=boot"), False,
         ["ERROR: single-partition writes are disabled on mf800b-lcd"], []),
        ("corrupted-upload", dict(body=corrupt), False,
         ["ERROR: upload failed full-image CRC check"], []),
        ("ram-fits", dict(body=lcd, after=12), True,
         ["DONE"], SUCCESS_OPS),
        ("ram-short", dict(body=lcd, after=11), False,
         ["ERROR: extracted image does not fit available RAM"], []),
        ("erase-failure", dict(body=lcd, fault="/fixture/rootfs_data"), False,
         ["ERROR: erasing overlay failed (dd exit 5)"], SUCCESS_OPS[:3]),
        ("sync-failure", dict(body=lcd, fault="sync"), False,
         ["ERROR: final sync failed"], SUCCESS_OPS),
    ]

    passed = 0
    failed = 0
    with tempfile.TemporaryDirectory(prefix="recovery-flash-") as tmp:
        base = pathlib.Path(tmp) / "cases"
        base.mkdir()
        root, shell = build_root(busybox, use_busybox_shell)
        try:
            for label, kwargs, success, texts, expected_ops in cases:
                rc, output, ops = run_case(base, root, bwrap, label, shell=shell, **kwargs)
                lines = output.splitlines()
                checks = [
                    (f"{label} exits 0", rc == 0, f"rc={rc}"),
                ]
                if not success:
                    checks.append((f"{label} has no DONE after failure", "DONE" not in lines, output))
                for text in texts:
                    checks.append((f"{label} contains {text!r}", text in output, output))
                checks.append((f"{label} operations are {expected_ops}", ops == expected_ops,
                               f"got {ops}"))
                checks.append((f"{label} calls no reset or reboot",
                               not any(op.split()[0] in ("reset", "reboot") for op in ops),
                               f"got {ops}"))
                for check_label, condition, check_detail in checks:
                    if condition:
                        passed += 1
                        print(f"  ok   {check_label}")
                    else:
                        failed += 1
                        print(f"  FAIL {check_label}: {check_detail}")
        finally:
            shutil.rmtree(root, ignore_errors=True)

    print()
    print(f"Passed: {passed}, Failed: {failed}")
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
