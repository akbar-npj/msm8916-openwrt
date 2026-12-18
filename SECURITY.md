# Security policy

## Supported branches

Security fixes are aimed at:

- the `main` branch,
- the current supported release line.

Older releases and release branches are handled on a best-effort basis. Boards and images that are no longer built or released may not receive backports.

## Reporting a vulnerability

Do not open a public issue for a suspected security vulnerability.

> TODO: owner reporting route. No private security reporting channel or contact has been provided yet. The maintainer must supply the reporting route before this policy is published or linked from the issue chooser. Do not add an email address, form URL or contact here without owner confirmation.

Until that route is confirmed, this file is an unpublished local draft and no private channel is monitored.

## Scope

Areas this policy covers:

- firmware, boot and recovery flows, including recovery and EDL (9008) handling,
- package feeds, feed and image signing keys,
- CI workflows, build secrets and repository configuration,
- the web interface and LuCI authentication,
- modem, data and remote-access configuration shipped by this repository.

## What to include in a report

Provide enough detail to reproduce and assess the issue:

- affected board, firmware or package version,
- description of the vulnerability and its impact,
- reproduction steps and any relevant configuration,
- logs or output, redacted before posting.

Do not include IMEI, ICCID, phone numbers, account data, Wi-Fi passphrases, private keys or full modem identity material in reports or logs.

## Disclosure and response

Please allow coordinated investigation and a fix before any public disclosure. Responses are best effort; there is no fixed acknowledgement or patch timeline until the reporting route and maintainer availability are confirmed.
