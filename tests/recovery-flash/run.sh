#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
#
# Offline tests for the recovery flash CGI with real BusyBox in a private
# mount namespace and partition lookups, writes, reset and sync stubbed.
#
#   bash tests/recovery-flash/run.sh

set -euo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$HERE/../.." && pwd)

if ! command -v bwrap >/dev/null 2>&1; then
    echo "recovery-flash: bwrap is required" >&2
    exit 2
fi
if [ -z "${RECOVERY_TEST_BUSYBOX:-}" ] && ! command -v busybox >/dev/null 2>&1; then
    echo "recovery-flash: busybox is required; set RECOVERY_TEST_BUSYBOX or install busybox-static" >&2
    exit 2
fi
if ! bwrap --unshare-user --unshare-net --unshare-pid --die-with-parent --ro-bind / / -- true 2>/dev/null; then
    if [ "$(id -u)" -ne 0 ] && command -v sudo >/dev/null 2>&1 && sudo -n true 2>/dev/null; then
        retry_env=(env ROOT="$ROOT")
        if [ -n "${RECOVERY_TEST_BUSYBOX:-}" ]; then
            retry_env+=(RECOVERY_TEST_BUSYBOX="$RECOVERY_TEST_BUSYBOX")
        fi
        if [ -n "${RECOVERY_TEST_CGI:-}" ]; then
            retry_env+=(RECOVERY_TEST_CGI="$RECOVERY_TEST_CGI")
        fi
        if [ -n "${RECOVERY_TEST_SHELL:-}" ]; then
            retry_env+=(RECOVERY_TEST_SHELL="$RECOVERY_TEST_SHELL")
        fi
        exec sudo -n "${retry_env[@]}" bash "$0" "$@"
    fi
    echo "recovery-flash: bwrap user namespaces are required" >&2
    exit 2
fi

ROOT="$ROOT" python3 "$HERE/cases.py" "$@"
