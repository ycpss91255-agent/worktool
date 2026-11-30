#!/usr/bin/env bash
# lib/head_sha.sh - the commit an acceptance record was measured on.
#
# Sourced; sets no shell options. A record that names no commit cannot be
# tied to the head it claims to verify (#1096), so the lookup fails closed:
# a failed git call or an answer that is not a full SHA is never turned into
# an empty or partial value.
#
#   head_sha <dir>   print the full 40-hex HEAD SHA of the checkout at <dir>;
#                    return 1 with the reason on stderr when it cannot be
#                    resolved
#   head_sha_clean <dir>
#                    return 0 when the checkout at <dir> has no tracked
#                    change and no untracked, non-ignored file; 1 with the
#                    reason on stderr when it is dirty or git cannot tell

head_sha() {
    local _dir="$1" _sha
    _sha="$(git -C "${_dir}" rev-parse --verify HEAD)" || {
        printf 'head_sha: git rev-parse HEAD failed in %s\n' "${_dir}" >&2
        return 1
    }
    [[ "${_sha}" =~ ^[0-9a-f]{40}$ ]] || {
        printf "head_sha: '%s' from %s is not a full commit SHA\n" "${_sha}" "${_dir}" >&2
        return 1
    }
    printf '%s\n' "${_sha}"
}

head_sha_clean() {
    local _dir="$1" _status
    _status="$(git -C "${_dir}" status --porcelain)" || {
        printf 'head_sha_clean: cannot tell whether %s is clean (git status failed)\n' "${_dir}" >&2
        return 1
    }
    [[ -z "${_status}" ]] || {
        printf 'head_sha_clean: %s has uncommitted changes:\n%s\n' "${_dir}" "${_status}" >&2
        return 1
    }
}
