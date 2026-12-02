#!/usr/bin/env bash
# lib/approval_gate.sh - the ci-passed milestone approval gate (issue #1148).
#
# Fetches the data lib/approval.sh decides on. approval.sh itself stays a
# pure predicate (no GitHub API call); everything that talks to `gh` lives
# here. ci.yml's `ci-passed` sources this file from a trusted checkout of
# the default branch.
#
# Public API:
#   approval_gate_run <event> <pr_number> <merge_group_ref> <repo>
#       The ci-passed gate: finds the PR (pull_request: <pr_number>;
#       merge_group: parsed from the ref; any other event has no PR and
#       passes), reads its labels and comments with `gh api` (retried), and
#       decides with approval_evaluate. Any unreadable input fails (fail
#       closed). One zh-TW reason line on stdout or stderr.
#
# Library: define functions only, no shell options, no output at source time.

# shellcheck source-path=SCRIPTDIR
# shellcheck source=./approval.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/approval.sh"

# _approval_api <gh api args...> - gh api with a short retry.
_approval_api() {
    local _try
    for _try in 1 2 3; do
        gh api "$@" && return 0
        sleep "${APPROVAL_RETRY_DELAY:-2}"
    done
    return 1
}

approval_gate_run() {
    local _event="$1" _pr="$2" _ref="$3" _repo="$4"
    local _labels _comments _records _rc
    case "${_event}" in
        pull_request)
            if ! [[ "${_pr}" =~ ^[1-9][0-9]*$ ]]; then
                printf '%s\n' '無法判斷 PR 編號,保守視為未核准' >&2
                return 1
            fi
            ;;
        merge_group)
            if ! _pr="$(approval_pr_from_merge_group_ref "${_ref}")"; then
                printf '%s\n' '無法從合併佇列分支解析 PR 編號,保守視為未核准' >&2
                return 1
            fi
            ;;
        *)
            printf '%s\n' '非 PR 事件,不需核准'
            return 0
            ;;
    esac
    if ! _labels="$(_approval_api --paginate "repos/${_repo}/issues/${_pr}/labels" --jq '.[].name')"; then
        printf '%s\n' "無法讀取 PR #${_pr} 的標籤,保守視為未核准" >&2
        return 1
    fi
    if ! _comments="$(_approval_api --paginate "repos/${_repo}/issues/${_pr}/comments")"; then
        printf '%s\n' "無法讀取 PR #${_pr} 的留言,保守視為未核准" >&2
        return 1
    fi
    _records="$(mktemp)" || return 1
    # One NUL-terminated `<author_association>\t<body>` record per comment.
    if ! jq -j '.[] | .author_association + "\t" + (.body // "") + "\u0000"' \
        <<< "${_comments}" > "${_records}"; then
        rm -f "${_records}"
        printf '%s\n' "無法解析 PR #${_pr} 的留言,保守視為未核准" >&2
        return 1
    fi
    approval_evaluate "${_labels}" < "${_records}"
    _rc=$?
    rm -f "${_records}"
    return "${_rc}"
}
