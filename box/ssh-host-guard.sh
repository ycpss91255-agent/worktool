#!/usr/bin/env bash
# box/ssh-host-guard.sh - decide whether an ssh target is the host (issue
# #1130, ADR-0026 decisions 3-5).
#
# Installed in the box image as /usr/local/libexec/worktool/ssh-host-guard
# and called by the ssh_config drop-in box/ssh-host-guard.conf:
#   ssh-host-guard match  <host>        exit 0 when <host> resolves to this
#                                       machine (loopback, an address of a
#                                       local interface, or the machine's own
#                                       name); exit 1 when it does not or
#                                       cannot be resolved (ssh reports that
#                                       itself)
#   ssh-host-guard refuse <host> [port] the ProxyCommand: say why and fail
# The box shares the host network (distrobox is used as is), so "an address
# of a local interface" includes every address of the host. This is a
# convention, not a guarantee: `ssh -F /dev/null`, a user's own ~/.ssh/config
# or a host-authorised key the user put in the box get around it
# (doc/manifest.md).
#
# Exit codes: 0 match, 1 no match / refused, 2 usage.

set -euo pipefail

_CONF_NAME="/etc/ssh/ssh_config.d/00-worktool-host-guard.conf"

_usage() {
    printf 'usage: ssh-host-guard match <host> | refuse <host> [port]\n' >&2
    exit 2
}

# Print the addresses <host> resolves to, one per line (nothing when it does
# not resolve).
_resolve() {
    getent ahosts "$1" 2>/dev/null | awk '{print tolower($1)}' | sort -u || true
}

# Print this machine's own addresses and names, lower case, one per line.
_local_names_and_addrs() {
    {
        ip -o addr 2>/dev/null | awk '{for (i = 1; i <= NF; i++) if ($i == "inet" || $i == "inet6") { sub("/.*", "", $(i + 1)); print $(i + 1) }}' || true
        hostname 2>/dev/null || true
        hostname -f 2>/dev/null || true
        hostname -I 2>/dev/null | tr ' ' '\n' || true
    } | tr '[:upper:]' '[:lower:]' | awk 'NF' | sort -u
}

_is_loopback_or_any() {
    case "$1" in
        127.*|::1|0.0.0.0|::|::ffff:127.*|localhost|ip6-localhost) return 0 ;;
    esac
    return 1
}

_match() {
    local _host _addr _local
    _host="$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')"
    _local="$(_local_names_and_addrs)"
    _is_loopback_or_any "${_host}" && return 0
    grep -qxF -- "${_host}" <<<"${_local}" && return 0
    while IFS= read -r _addr; do
        [[ -n "${_addr}" ]] || continue
        _is_loopback_or_any "${_addr}" && return 0
        grep -qxF -- "${_addr}" <<<"${_local}" && return 0
    done < <(_resolve "${_host}")
    return 1
}

case "${1:-}" in
    match)
        [[ $# -eq 2 && -n "$2" ]] || _usage
        _match "$2"
        ;;
    refuse)
        [[ $# -ge 2 && -n "$2" ]] || _usage
        printf 'ssh: refused to connect to %s: it resolves to this machine'"'"'s host (loopback or a host address). The worktool box does not ssh back to the host by default (%s, ADR-0026).\n' \
            "$2" "${_CONF_NAME}" >&2
        exit 1
        ;;
    *) _usage ;;
esac
