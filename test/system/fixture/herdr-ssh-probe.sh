#!/usr/bin/env bash
# Observe the effective config while keeping Herdr's original SSH arguments.
set -euo pipefail

if [[ "${WORKTOOL_SSH_CONTROL:-}" == 1 ]]; then
    set -- -o ProxyCommand=none "$@"
fi
/usr/bin/ssh -G "$@" | awk '$1 == "port" { print $2 }' >>"${WORKTOOL_SSH_PORT_LOG}"
exec /usr/bin/ssh "$@"
