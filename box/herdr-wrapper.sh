#!/bin/sh
# box/herdr-wrapper.sh - the `herdr` on PATH in the box image (issue #1126).
#
# herdr-install.sh installs the real, root-owned, read-only binary at
# /usr/local/libexec/worktool/herdr and this wrapper at /usr/local/bin/herdr
#. The version is pinned in
# box/herdr.pins, so the self-update commands are refused:
#   herdr update [...]        (also after --session/--machine/--remote X)
#   herdr channel set ...
# Everything else - including the word "update" as an argument of another
# command - goes straight to the real binary. herdr's background check only
# ever announces a newer version ("waiting for explicit install"); it never
# installs, and the binary cannot replace itself (read-only, root-owned).
# The real binary is found relative to this file (<prefix>/bin/herdr ->
# <prefix>/libexec/worktool/herdr); HERDR_REAL_BIN overrides it (tests).

REAL="${HERDR_REAL_BIN:-$(dirname -- "$0")/../libexec/worktool/herdr}"

_refuse() {
    printf 'herdr: "%s" is disabled in the worktool box: the herdr version is pinned (box/herdr.pins); see doc/manifest.md for how to upgrade it.\n' "$1" >&2
    exit 2
}

# Find the subcommand: skip the global options that take a value.
_i=1
_sub=""
_next=""
_ssh=""
for _a in "$@"; do
    if [ "${_skip:-0}" -eq 1 ]; then _skip=0; continue; fi
    case "${_a}" in
        --session) _skip=1; continue ;;
        --machine|--remote)
            if [ -z "${_sub}" ]; then _ssh=yes; fi
            _skip=1
            continue ;;
        --machine=*|--remote=*)
            if [ -z "${_sub}" ]; then _ssh=yes; fi
            continue ;;
        -*) continue ;;
    esac
    if [ -z "${_sub}" ]; then _sub="${_a}"; continue; fi
    if [ -z "${_next}" ]; then _next="${_a}"; fi
done

case "${_sub}" in
    update) _refuse "herdr update" ;;
    channel) [ "${_next}" = "set" ] && _refuse "herdr channel set" ;;
esac

# Distrobox sets SHELL to a basename. OpenSSH uses it as an executable
# path when evaluating the box's Match exec rule.
case "${_sub}:${_ssh}" in
    machine:*|*:yes)
        case "${SHELL:-}" in
            ''|*/*) ;;
            *)
                if _shell_path="$(command -v -- "${SHELL}")" && [ -x "${_shell_path}" ]; then
                    export SHELL="${_shell_path}"
                fi ;;
        esac ;;
esac
exec "${REAL}" "$@"
