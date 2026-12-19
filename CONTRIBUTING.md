# Contributing

Thanks for helping with the msm89xx OpenWrt firmware and its supported boards. This is a short entry point; the detailed guides live in [`Docs/`](Docs/).

## Documentation

- [Adding a device board](Docs/ADDING_A_DEVICE_BOARD.md)
- [Releasing firmware](Docs/RELEASING_FIRMWARE.md)
- [Patches and packaging](Docs/PATCHES_AND_PACKAGING.md)
- [Private branches](Docs/PRIVATE_BRANCHES.md)

For security issues, see [SECURITY.md](SECURITY.md) and do not open a public issue.

## Docs changes vs board changes

Docs-only changes skip the board build and hardware evidence. Board changes need the board-profile self-check (`bash tests/board-profile/run.sh --self-check`), `tests/board-profile/signoff.sh <board>` output and hardware evidence.

## Branching and pull requests

- Branch from `main` and keep each pull request focused on one change.
- Board pull requests: run `bash tests/board-profile/run.sh --self-check`, sign off with `tests/board-profile/signoff.sh <board>` and paste the output in the pull request.
- Add the `board-build` label to board pull requests so CI builds the board images. This label is for pull-request builds, not issue templates.
- Run the relevant local checks with `bash tests/<suite>/run.sh --self-check`, for example:
  - `bash tests/modem-led-monitor/run.sh --self-check`
  - `bash tests/uplink-manager/run.sh --self-check`
  - `bash tests/modem-watchdog/run.sh --self-check`
  - `bash tests/board-profile/run.sh --self-check`
- The full CI test list and every test command are in [`.github/workflows/tests.yml`](.github/workflows/tests.yml).

## Data and secrets

Do not put IMEI, ICCID, phone numbers, account details, Wi-Fi passphrases or private keys in issues, pull requests, logs or screenshots. Redact logs before pasting them.
