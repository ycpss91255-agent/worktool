#!/usr/bin/env bats
# test/unit/hook/hook_without_jq_spec.bats - issue #1103
#
# The host guarantees only docker, just, git and gh (ADR-0011), so a guard
# hook must never let a violating tool call through just because jq is
# missing (ADR-0007: no silent failure). Each case runs a hook with jq
# absent from PATH and a violating payload: the call must still be blocked
# (exit 2) with a message naming the missing tool.

load "${BATS_TEST_DIRNAME}/../../helper/common"
load "${BATS_TEST_DIRNAME}/../../helper/hook"

setup() {
    BODY="${BATS_TEST_TMPDIR}/body"
    printf '[claude] note\n' >"${BODY}"
}

@test "the nojq PATH really has no jq" {
    run env PATH="$(nojq_path)" bash -c 'command -v jq'
    assert_failure
}

@test "milestone gate: gh pr merge is blocked without jq" {
    run_hook_nojq enforce_milestone_gate_approval \
        "$(hook_json 'gh pr merge 12 -R ycpss91255/worktool --squash')"
    assert_failure 2
    assert_output --partial 'jq'
}

@test "milestone gate: an untagged gh issue comment is blocked without jq" {
    run_hook_nojq enforce_milestone_gate_approval \
        "$(hook_json "gh issue comment 5 -R ycpss91255/worktool --body 'looks fine'")"
    assert_failure 2
    assert_output --partial 'jq'
}

# Every hook below reads its payload with jq. With jq absent each must block
# (exit 2) and name jq on stderr; none may exit 0 or fail with a bare
# "command not found".
_assert_closed() {
    assert_failure 2
    assert_output --partial 'jq'
    refute_output --partial 'command not found'
}

@test "milestone ready evidence: a readiness comment is blocked without jq" {
    run_hook_nojq enforce_milestone_ready_evidence \
        "$(hook_json "gh pr comment 7 --repo ycpss91255/worktool --body-file ${BODY}")"
    _assert_closed
}

@test "no attribution: a Co-Authored-By commit is blocked without jq" {
    run_hook_nojq enforce_no_attribution \
        "$(hook_json "git commit -m 'fix' -m 'Co-Authored-By: Someone <a@b.c>'")"
    _assert_closed
}

@test "no local paths: a body naming a host path is blocked without jq" {
    run_hook_nojq enforce_no_local_paths \
        "$(hook_json "gh issue create --title t --body 'see /home/someone/x'")"
    _assert_closed
}

@test "issue milestone: gh issue create without milestone intent is blocked without jq" {
    run_hook_nojq enforce_issue_milestone \
        "$(hook_json "gh issue create --title t --body-file ${BODY}")"
    _assert_closed
}

@test "gh body file: an inline gh issue create body is blocked without jq" {
    run_hook_nojq enforce_gh_body_file \
        "$(hook_json "gh issue create --title t --body 'inline text'")"
    _assert_closed
}

@test "shellcheck disable approval: a Write adding a disable is blocked without jq" {
    run_hook_nojq enforce_shellcheck_disable_approval \
        "$(jq -n --arg c "$(disable_line SC2034)" \
            '{tool_name:"Write", tool_input:{file_path:"/x/a.sh", content:$c}}')"
    _assert_closed
}

@test "codex apply_patch: a patch is blocked without jq" {
    run_hook_nojq codex_apply_patch \
        "$(jq -n '{tool_name:"apply_patch", tool_input:{command:"*** Begin Patch\n*** End Patch\n"}}')"
    _assert_closed
}

@test "main session coordinates only: an edit payload is blocked without jq" {
    run_hook_nojq enforce_main_session_coordinates_only \
        "$(jq -n '{tool_name:"Write", tool_input:{file_path:"/x/a.sh", content:"x"}}')"
    _assert_closed
}

@test "reply language: an English final reply is blocked without jq" {
    run_hook_nojq enforce_reply_language \
        "$(jq -n '{last_assistant_message:"This is a long English reply that should have been written in Chinese instead."}')"
    _assert_closed
}

@test "every remaining hook blocks, never passes, without jq" {
    local _h _name
    for _h in "${HOOK_DIR}"/*.sh; do
        _name="${_h##*/}"
        _name="${_name%.sh}"
        case "${_name}" in
            test-must-use-docker) continue ;;  # sed fallback, covered below
            agy_comment) continue ;;  # denies in JSON on stdout, covered below
        esac
        run_hook_nojq "${_name}" "$(hook_json 'gh pr merge 12 -R ycpss91255/worktool --squash')"
        if [[ "${status}" -eq 0 ]]; then
            printf 'hook %s exited 0 without jq\n' "${_name}" >&2
            return 1
        fi
        if [[ "${output}" == *'command not found'* ]]; then
            printf 'hook %s failed with a bare command-not-found: %s\n' "${_name}" "${output}" >&2
            return 1
        fi
    done
}

# agy denies through a JSON object on stdout (exit 0 is agy's own contract),
# so the proof is the deny decision, not the exit code.
@test "agy comment guard: denies in agy's JSON and names jq without jq" {
    run_hook_nojq agy_comment "$(hook_json 'gh pr merge 12 -R ycpss91255/worktool --squash')"
    assert_success
    assert_output --partial '"decision"'
    assert_output --partial 'deny'
    assert_output --partial 'jq'
    refute_output --partial 'command not found'
}

@test "test-must-use-docker: keeps blocking a host bats run through its sed fallback without jq" {
    run_hook_nojq test-must-use-docker "$(hook_json 'bats test/unit/x_spec.bats')"
    assert_failure 2
}
