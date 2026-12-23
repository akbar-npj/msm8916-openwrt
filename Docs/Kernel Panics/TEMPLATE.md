# <YYYY-MM-DD> — <board> — <one-line summary>

| | |
|---|---|
| Board | e.g. HM-MIFIB-V12 (`hbl-mifib-v12`) |
| Kernel | `6.12.112 #0` |
| Image | release / branch / commit |
| Uptime at crash | e.g. 54 s |
| Boot id | `...` |
| Raw dump | [`dumps/<file>.txt`](dumps/<file>.txt) |
| Status | OPEN / CLOSED (link to fix) |

## What the user saw

One or two sentences: reboot, hang, SSH loss, nothing at all.

## Signature

```text
<the fault line, the pc/lr line, the call trace, the panic line>
```

## Reading of the trace

- Fault address: garbage / NULL / poison?
- Which subsystem was interrupted, and which one faulted?
- What does that tell us (victim vs. cause)?

## Context before the crash

Boot sequence, modem state, traffic, recent config changes. Anything that could
be the trigger — and say explicitly which of these is correlation only.

## Reproduction attempts

| # | Workload | Duration | Result |
|---|---|---|---|
| 1 | | | |

State plainly whether it reproduced. "Not reproduced in N runs" is a valid and
useful result.

## Proven / not proven

- Proven: ...
- Not proven: ...
- Ruled out: ...

## Next step

The single cheapest experiment that would discriminate.
