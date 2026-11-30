#!/usr/bin/env bash
# head_sha.sh - the full commit SHA of a checkout (issue #1095).
# Sourced; sets no shell options.

# Print the full 40-character HEAD SHA of the checkout at $1. Anything that
# is not a checkout, and any git answer that is not a full lowercase SHA,
# fails closed: exit 1 with nothing on stdout.
head_sha() {
    local _sha
    _sha="$(git -C "$1" rev-parse --verify --quiet 'HEAD^{commit}' 2>/dev/null)" || return 1
    [[ "${_sha}" =~ ^[0-9a-f]{40}$ ]] || return 1
    printf '%s\n' "${_sha}"
}
