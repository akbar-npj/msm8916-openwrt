<!--
  Board pull requests: run the checks below before asking for review.
  `tests/board-profile/signoff.sh <board>` prints the exact commands.
-->

## What this changes

<!-- One or two sentences. If it adds a board, name it and link the issue. -->

## Tests run

<!-- Commands and results, for example `bash tests/<suite>/run.sh --self-check`. -->

## Hardware tested / not tested

<!-- What was checked on real hardware, or write: no hardware test. Board PRs also complete the evidence block below. -->

Documentation-only changes skip the board support and hardware evidence sections. Run `git diff --check` plus YAML and link checks.

---

## Board support (skip if this is not a board)

| | |
|---|---|
| Board / stock name | |
| SoC / baseband | |
| RAM / eMMC sectors | |
| Battery | none / capacity, charge limit |
| SIM slots | |
| Closes | # |

## Checklist

- [ ] Local validation is complete and stable before this PR was opened
      (relevant tests/build, plus hardware/soak where behavior needs it)
- [ ] `bash tests/board-profile/run.sh --self-check` passes locally
- [ ] The `board-build` label is on this PR and the board build is green
- [ ] `tests/board-profile/signoff.sh <board>` output pasted below
- [ ] `Docs/ADDING_A_DEVICE_BOARD.md` section 9 walked through
- [ ] Any change to a file under `msm89xx/base-files/` is gated on
      `board_name` / `device-tree/compatible` or carries a `# BOARDS: <list>` marker

## Hardware evidence

```
<paste: identity, modem/data, failsafe, LEDs, three cold boots, 20 min soak, image sha256>
```

## Anything reviewers should know

<!-- Known gaps, untested paths, hardware you could not confirm. -->
