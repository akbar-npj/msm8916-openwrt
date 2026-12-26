# 2026-12-26 — MF601 (THWC) — CPU1 RCU stall at 629 s, watchdog reset

| | |
|---|---|
| Board | MF601STC_V02 (`mf601stc-v02`), THWC |
| Kernel / release | `6.12.122 #0` / `25.12.7-r1` (pre-ISB candidate, `CONFIG_LRU_GEN_ENABLED=y`) |
| Test image | `boot.img` sha256 `106b3e9035268060387c9912b0ad45167795fb240350c914f94c6d9280c02892` |
| When | ~629 s after boot `b1447e28-d7ab-4b56-886d-57ddd4688ede`, the boot immediately following the `rq_online_fair` panic |
| Raw dump | [`rcu-stall-watchdog-console-ramoops-0`](dumps/2026-12-26-mf601-25127-rcu-stall-watchdog-console-ramoops-0.txt) |
| Status | **OPEN** — candidate replaced by the arm64 ISB-fix build under soak |

## Context

The `rq_online_fair` panic rebooted by `panic=5`; the next boot came up
normally and was reachable over SSH at uptime ~104 s. It ran with WiFi,
USB gadget and ModemManager active and logged the usual `bam-dmux` RX
watchdog line once per minute:

```text
[  107.643427] bam-dmux ... RX watchdog: quiesced 60s (pc_state=0, pc_line=0, rx=held, ring disarmed)
...
[  587.633612] bam-dmux ... RX watchdog: quiesced 540s (pc_state=0, pc_line=0, rx=held, ring disarmed)
```

## Signature

The next console line is an RCU stall on CPU 1:

```text
[  629.676556] rcu: INFO: rcu_preempt detected stalls on CPUs/tasks:
[  629.677346] rcu: 	1-...0: (1 GPs behind) idle=0afc/1/0x4000000000000002 softirq=55271/55275 fqs=1258
[  629.682600] rcu: 	(detected by 0, t=6305 jiffies, g=112209, q=3955 ncpus=4)

ECC: 520 Corrected bytes, 1 unrecoverable blocks
```

No NMI stack or further console output was captured. The unit stopped
answering SSH and was reset by the watchdog; the subsequent boot showed
`bootstatus=32` (`Watchdog has previously reset the system`). The pstore
`dmesg-ramoops-*` slots still held the earlier `rq_online_fair` panic from the
previous boot, so this event has only the console capture.

## Assessment

CPU 1 stopped making RCU progress without printing an Oops; the console ends
at the stall line and only a watchdog reset recovers the board. This is the
second failure in two consecutive boots of the pre-ISB candidate (after the
0.849 s `rq_online_fair` Oops). Both were absent from the 5-cycle reboot run
of the arm64 ISB-patched image, which then entered a 60-minute soak.
