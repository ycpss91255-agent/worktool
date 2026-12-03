#!/usr/bin/env bash
set -euo pipefail

guard=/usr/local/libexec/worktool/ssh-host-guard.original
if [[ "${1:-}" == refuse ]]; then
    exec "${guard}" "$@" 2>>"${WORKTOOL_SSH_REFUSAL_LOG}"
fi
exec "${guard}" "$@"
