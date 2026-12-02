#!/usr/bin/env bash
# lib/auto_merge.sh - bot auto-merge decision (issue #1149).
#
# .github/workflows/auto-merge.yml enables GitHub auto-merge on a PR that an
# agent marked `ready-to-merge` after independent verification. The
# decision is pure: plain data in, a decision out, no GitHub API call;
# fetching the data and acting on the decision is the workflow's job.
#
# Public API:
#   auto_merge_decide <event> <action> <label> <draft> <fork> <labels> <approved>
#       <event>:    pull_request_target or issue_comment
#       <action>:   the event action (labeled, synchronize, ...)
#       <label>:    the label that was just added (labeled only)
#       <draft>/<fork>: `true` or `false` (anything else fails closed)
#       <labels>:   the PR's label names, one per line
#       <approved>: `yes` when lib/approval.sh passes for the PR (the
#                   milestone path only; anything else is not approved)
#       -> prints two lines, the decision (enable | skip | disable) and a
#          zh-TW reason; always returns 0.
#
# This is a library: it defines functions and must be sourced, not
# executed. It sets no shell options and prints nothing at source time.

# 0 when the newline-separated label list $2 contains $1 exactly.
_auto_merge_has_label() {
    local _l
    while IFS= read -r _l; do
        [[ "${_l}" == "$1" ]] && return 0
    done <<< "$2"
    return 1
}

_auto_merge_out() {
    printf '%s\n%s\n' "$1" "$2"
}

auto_merge_decide() {
    local _event="${1:-}" _action="${2:-}" _label="${3:-}" _draft="${4:-}"
    local _fork="${5:-}" _labels="${6:-}" _approved="${7:-}"

    case "${_event}:${_action}" in
        pull_request_target:synchronize | pull_request_target:reopened | pull_request_target:converted_to_draft)
            _auto_merge_out disable '新 commit、重開或轉為 draft,需重新獨立複驗,停用 auto-merge 並移除 ready-to-merge'
            return 0
            ;;
        pull_request_target:labeled | issue_comment:created | issue_comment:edited) ;;
        *)
            _auto_merge_out skip '此事件不觸發自動合併'
            return 0
            ;;
    esac

    if [[ "${_draft}" != 'false' ]]; then
        _auto_merge_out skip 'PR 是 draft 或狀態不明,略過'
        return 0
    fi
    if [[ "${_fork}" != 'false' ]]; then
        _auto_merge_out skip 'PR 來自 fork 或來源不明,略過'
        return 0
    fi

    if [[ "${_event}" == 'issue_comment' ]]; then
        if ! _auto_merge_has_label milestone-gate "${_labels}"; then
            _auto_merge_out skip '非 milestone-gate PR,留言路徑不處理'
        elif [[ "${_approved}" == 'yes' ]]; then
            _auto_merge_out enable '維護者核准成立,啟用 auto-merge'
        else
            _auto_merge_out skip '尚無維護者核准,不動作'
        fi
        return 0
    fi

    if [[ "${_label}" != 'ready-to-merge' ]]; then
        _auto_merge_out skip '標籤不是 ready-to-merge,略過'
    elif _auto_merge_has_label milestone-gate "${_labels}"; then
        _auto_merge_out skip 'milestone-gate PR 不走標籤路徑,略過'
    else
        _auto_merge_out enable 'ready-to-merge 標籤成立,啟用 auto-merge'
    fi
    return 0
}
