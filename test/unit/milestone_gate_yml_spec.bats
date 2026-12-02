#!/usr/bin/env bats
# test/unit/milestone_gate_yml_spec.bats - .github/workflows/milestone-gate.yml
# wiring (issues #187, #1148)
#
# WHAT THIS PROVES
#   Since issue #1148 the milestone approval check lives inside ci.yml's
#   `ci-passed` (it must also run on merge_group, where a commit status on
#   the PR head cannot satisfy the queue). milestone-gate.yml is reduced to
#   the re-evaluation trigger: decision recorded here, an issue_comment
#   event (an approval appearing, being edited or deleted) re-runs the
#   `ci-passed` job of the PR's latest ci.yml run. Label changes need no
#   trigger here: ci.yml itself runs on labeled / unlabeled.
#
#   - it triggers on issue_comment (created, edited, deleted) only; never on
#     pull_request or pull_request_target, and it runs only when the issue
#     is a PR;
#   - it runs no PR code: there is no checkout at all, PR data is read
#     through gh api;
#   - permissions are exactly actions: write (re-run a job), issues: read
#     and pull-requests: read;
#   - it no longer posts the `milestone-gate-approval` commit status, and
#     no job id or name equals that context or `ci-passed`;
#   - it re-runs only the `ci-passed` job, and only for a PR that carries
#     the `milestone-gate` label;
#   - it has no concurrency group (a cancelled run would leave a cancelled
#     check run, issue #1120);
#   - untrusted event text is never interpolated into the script.
#
# HOW
#   Textual assertions on the checked-in YAML (the test image has no YAML
#   parser), comment lines dropped.

load "${BATS_TEST_DIRNAME}/../helper/common"

setup() {
    GATE_YML="${REPO_ROOT}/.github/workflows/milestone-gate.yml"
    CI_YML="${REPO_ROOT}/.github/workflows/ci.yml"
}

# Print the non-comment lines of the workflow.
_body() {
    grep -vE '^ *#' "${GATE_YML}"
}

# Print the items of the `types: [...]` flow list directly under trigger
# $1 (the first `types:` line after `  $1:`), one per line, sorted.
_types() {
    _body | awk -v ev="  $1:" '
        $0 == ev { on = 1; next }
        on && /^    types: \[/ { print; exit }
        on && /^  [a-z_]+:/ { exit }
    ' \
        | sed -E 's/^ +types: \[(.*)\]$/\1/' \
        | tr ',' '\n' \
        | sed -E 's/^ +//; s/ +$//' \
        | sort
}

# Print every job id and every job-level `name:` value under `jobs:`,
# one per line.
_job_ids_and_names() {
    _body | awk '
        /^jobs:$/ { on = 1; next }
        on && /^[^ ]/ { exit }
        on && /^  [A-Za-z0-9_-]+:$/ { id = $0; sub(/^  /, "", id); sub(/:$/, "", id); print id; next }
        on && /^    name: / { n = $0; sub(/^    name: /, "", n); print n }
    '
}

# Print the top-level `permissions:` block entries, sorted.
_permissions() {
    _body | awk '
        /^permissions:$/ { on = 1; next }
        on && /^  [a-z-]+: / { sub(/^  /, ""); print; next }
        on { exit }
    ' | sort
}

@test "this spec is a required unit spec of test.sh" {
    run bash -c 'source "$1" && _required_specs unit' _ "${REPO_ROOT}/script/test/test.sh"
    assert_success
    assert_line "unit/$(basename -- "${BATS_TEST_FILENAME}")"
}

@test "milestone-gate.yml exists" {
    assert [ -f "${GATE_YML}" ]
}

@test "issue_comment triggers are exactly created, edited, deleted" {
    run _types issue_comment
    assert_output "$(printf '%s\n' created deleted edited)"
}

@test "issue_comment is the only trigger (#1148)" {
    run _body
    refute_line --regexp '^  pull_request:'
    refute_line --regexp '^  pull_request_target:'
    refute_line --regexp '^  (push|schedule|workflow_run|merge_group):'
}

@test "the job runs only when the issue is a PR" {
    run _body
    assert_line --regexp '^    if: .*github\.event\.issue\.pull_request'
}

@test "nothing checks out code or fetches the PR head (#1148)" {
    run _body
    refute_line --partial 'actions/checkout'
    refute_line --regexp 'ref: .*pull_request\.head'
    refute_line --partial 'refs/pull/'
    refute_line --regexp 'git (fetch|checkout|switch)'
    refute_line --partial 'source lib/'
}

@test "permissions are exactly actions write, issues read, pull-requests read (#1148)" {
    run _permissions
    assert_output "$(printf '%s\n' 'actions: write' 'issues: read' 'pull-requests: read')"
}

@test "it no longer posts the milestone-gate-approval commit status (#1148)" {
    run _body
    refute_line --partial 'milestone-gate-approval'
    refute_line --partial '/statuses/'
    refute_line --partial 'statuses: write'
}

@test "ci.yml does not carry the milestone-gate-approval context" {
    run grep -c 'milestone-gate-approval' "${CI_YML}"
    assert_output 0
}

@test "no job id or job name equals milestone-gate-approval or ci-passed" {
    run _job_ids_and_names
    assert_success
    assert [ "${#lines[@]}" -ge 2 ]
    refute_line 'milestone-gate-approval'
    refute_line 'ci-passed'
}

@test "it re-runs only the ci-passed job of the PR's latest ci.yml run, for a gate-labelled PR (#1148)" {
    run _body
    assert_line --partial 'workflows/ci.yml/runs'
    assert_line --partial 'milestone-gate'
    assert_line --partial 'ci-passed'
    assert_line --regexp 'actions/jobs/.*/rerun'
    refute_line --partial 'gh run rerun --failed'
    refute_line --regexp 'actions/runs/.*/rerun'
}

@test "there is no concurrency block, so no run is ever cancelled (issue #1120)" {
    run _body
    refute_line --regexp '^concurrency:'
    refute_line --partial 'cancel-in-progress'
}

@test "untrusted event text (comment body, titles, branch names) is never interpolated into the script" {
    run _body
    refute_line --partial 'github.event.comment'
    refute_line --partial 'github.event.issue.title'
    refute_line --partial 'github.event.pull_request.title'
    refute_line --partial 'github.head_ref'
    refute_line --partial 'github.event.pull_request.head.ref'
}
