# 2026-09-21 — HMU05 — list corruption in a wait queue (`qmi-proxy`)

| | |
|---|---|
| Board | HMU05 (`HMU05 4G Modem Stick`) |
| Kernel | `6.12.94` |
| Uptime at warning | 398.1 s |
| Raw dump | [`dumps/2026-09-21-hmu05-list-corruption-warning.txt`](dumps/2026-09-21-hmu05-list-corruption-warning.txt) |
| Status | **OPEN** — warning only, no panic |

## Signature

```text
[  398.107032] WARNING: CPU: 1 PID: 4836 at lib/list_debug.c:62 __list_del_entry_valid_or_report+0xd0/0xfc
[  398.173040] CPU: 1 UID: 0 PID: 4836 Comm: qmi-proxy Tainted: G           O       6.12.94 #0
[  398.297322] Call trace:
[  398.304409]  __list_del_entry_valid_or_report+0xd0/0xfc
[  398.306682]  remove_wait_queue+0x7c/0x80
[  398.311885]  poll_freewait+0x44/0xbc
[  398.316047]  do_sys_poll+0x3ec/0x4ec
[  398.319606]  __arm64_sys_ppoll+0x88/0xe8
```

## Reading

`remove_wait_queue()` found a **corrupt wait-queue list** while `qmi-proxy` was
returning from `ppoll()`. A wait-queue entry whose `next`/`prev` no longer form a
consistent list means something wrote over that entry — the same corruption
family as the panics, caught early because `CONFIG_DEBUG_LIST` turned it into a
warning instead of a wild write.

`qmi-proxy` is a plausible *place* to see this (it polls the QMI device and sits
on bam-dmux), but the corruption may well have happened elsewhere and merely
landed on its wait queue.

## Why it matters

It is the earliest captured symptom (2026-09-21) of the corruption that later
produced the 2026-10-29 init panic and the 2026-12-10 kmalloc panic. If a
`slub_debug`/KASAN build ever reproduces the family, this warning is the cheapest
early tripwire to look for.
