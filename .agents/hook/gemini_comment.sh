#!/usr/bin/env bash
# Adapt Gemini BeforeTool to the shared Bash comment guard (exit 2 blocks).
set -euo pipefail
_HERE="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
if ! command -v jq >/dev/null 2>&1; then
    # Exit 2 blocks the tool call (issue #1103: fail closed, never open).
    printf '%s\n' 'gemini_comment: BLOCKED - jq is not installed, so this guard cannot read the tool call (fail closed). Run it where jq exists or ask the maintainer to install jq.' >&2
    exit 2
fi
jq -c '.tool_name = "Bash"' |
    "${_HERE}/enforce_milestone_gate_approval.sh" gemini
