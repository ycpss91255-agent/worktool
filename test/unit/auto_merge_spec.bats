#!/usr/bin/env bats
# shellcheck source-path=SCRIPTDIR  # resolve `source=` relative to this file's dir
# test/unit/auto_merge_spec.bats - lib/auto_merge.sh decision (issue #1149)
#
# Contract under test: auto_merge_decide <event> <action> <label> <draft>
# <fork> <labels> <approved> prints two lines, the decision (enable, skip or
# disable) and a zh-TW reason, and returns 0. It is pure: plain data in, no
# GitHub API call.
#
#   - label path (pull_request_target `labeled`): enable only for the label
#     `ready-to-merge` on a non-draft, non-fork PR without `milestone-gate`;
#   - `synchronize`, `reopened` and `converted_to_draft` always disable (a
#     new head needs a new independent review);
#   - milestone path (issue_comment): enable only for a `milestone-gate` PR
#     that is not draft, not from a fork, and whose approval is `yes`;
#   - anything unknown or malformed skips (fail closed).
#
# One data-driven case table, one @test: every row is
# `event|action|label|draft|fork|labels|approved|expected`.

load "${BATS_TEST_DIRNAME}/../helper/common"

@test "auto_merge_decide covers the label path, the milestone path and every fail-closed input" {
    # shellcheck source=../../lib/auto_merge.sh
    source "${LIB_DIR}/auto_merge.sh"
    local rows=(
        'pull_request_target|labeled|ready-to-merge|false|false|ready-to-merge|no|enable'
        'pull_request_target|labeled|bug|false|false|bug|no|skip'
        'pull_request_target|labeled|ready-to-merge|false|false|ready-to-merge,milestone-gate|no|skip'
        'pull_request_target|labeled|ready-to-merge|false|false|ready-to-merge,milestone-gate|yes|skip'
        'pull_request_target|labeled|ready-to-merge|true|false|ready-to-merge|no|skip'
        'pull_request_target|labeled|ready-to-merge|false|true|ready-to-merge|no|skip'
        'pull_request_target|labeled|ready-to-merge|maybe|false|ready-to-merge|no|skip'
        'pull_request_target|synchronize||false|false|ready-to-merge|no|disable'
        'pull_request_target|converted_to_draft||true|false|ready-to-merge|no|disable'
        'pull_request_target|reopened||false|false|ready-to-merge|no|disable'
        'pull_request_target|unlabeled|ready-to-merge|false|false||no|skip'
        'issue_comment|created||false|false|milestone-gate|yes|enable'
        'issue_comment|edited||false|false|milestone-gate|yes|enable'
        'issue_comment|created||false|false|milestone-gate|no|skip'
        'issue_comment|created||false|false|milestone-gate||skip'
        'issue_comment|created||false|false|ready-to-merge|yes|skip'
        'issue_comment|created||true|false|milestone-gate|yes|skip'
        'issue_comment|created||false|true|milestone-gate|yes|skip'
        'push|labeled|ready-to-merge|false|false|ready-to-merge|no|skip'
        '||||||no|skip'
    )
    local row event action label draft fork labels approved expected out
    local failed=0
    for row in "${rows[@]}"; do
        IFS='|' read -r event action label draft fork labels approved expected <<< "${row}"
        run auto_merge_decide "${event}" "${action}" "${label}" "${draft}" "${fork}" "${labels//,/$'\n'}" "${approved}"
        out="${lines[0]:-}"
        if [[ "${status}" -ne 0 || "${out}" != "${expected}" || "${#lines[@]}" -ne 2 || -z "${lines[1]:-}" ]]; then
            echo "FAIL row: ${row} -> status=${status} output=${output}" >&2
            failed=1
        fi
    done
    [ "${failed}" -eq 0 ]
}
