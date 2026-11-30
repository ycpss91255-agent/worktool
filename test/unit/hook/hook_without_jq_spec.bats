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
