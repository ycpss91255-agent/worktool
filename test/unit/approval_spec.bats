#!/usr/bin/env bats
# shellcheck source-path=SCRIPTDIR  # resolve `source=` relative to this file's dir
# test/unit/approval_spec.bats - lib/approval.sh milestone-gate approval
# predicate (issue #187)
#
# Contract under test:
#   - a PR without the `milestone-gate` label passes (not an acceptance PR);
#   - a labelled PR passes only when at least one comment is a human
#     approval: author_association OWNER, body (leading whitespace ignored)
#     not starting with `[claude]` or `[codex]`, body containing 允許合併;
#   - otherwise it fails, and the reason names what is missing;
#   - the predicate is pure: labels come in as an argument, comments as
#     NUL-terminated `<author_association>\t<body>` records on stdin; no
#     GitHub API call, no `set`, nothing on stdout at source time.
#
# Every case feeds plain data; nothing touches the network.

load "${BATS_TEST_DIRNAME}/../helper/common"

setup() {
    # shellcheck source=../../lib/approval.sh
    source "${LIB_DIR}/approval.sh"
    # shellcheck source=../../lib/approval_gate.sh
    source "${LIB_DIR}/approval_gate.sh"
    PHRASE='允許合併'
    MISSING='需要維護者留言:允許合併'
}

# Print one comment record: $1 = author_association, $2 = body.
_rec() {
    printf '%s\t%s\0' "$1" "$2"
}

# --- required spec / library guard ------------------------------------------

@test "this spec is a required unit spec of test.sh" {
    run bash -c 'source "$1" && _required_specs unit' _ "${REPO_ROOT}/script/test/test.sh"
    assert_success
    assert_line "unit/$(basename -- "${BATS_TEST_FILENAME}")"
}

@test "approval.sh can be sourced without output and without changing shell options" {
    run bash -c 'before="$(set -o; shopt)"; source "$1"; after="$(set -o; shopt)"; [[ "${before}" == "${after}" ]]' \
        _ "${LIB_DIR}/approval.sh"
    assert_success
    assert_output ""
}

@test "approval.sh makes no GitHub API call (pure predicate)" {
    run grep -nE '(^|[^_[:alnum:]])(gh|curl|wget)([[:space:]]|$)' "${LIB_DIR}/approval.sh"
    assert_failure
}

# --- no label ----------------------------------------------------------------

@test "no milestone-gate label: passes without any comment" {
    run approval_evaluate $'bug\nenhancement' < /dev/null
    assert_success
    assert_output --partial 'milestone-gate'
}

@test "no label at all: passes" {
    run approval_evaluate '' < /dev/null
    assert_success
}

@test "a label that only resembles milestone-gate does not make it an acceptance PR" {
    run approval_evaluate $'milestone-gate-x\nx-milestone-gate' < /dev/null
    assert_success
}

# --- label without approval --------------------------------------------------

@test "label without any comment: fails and names what is missing" {
    run approval_evaluate $'enhancement\nmilestone-gate' < /dev/null
    assert_failure 1
    assert_output "${MISSING}"
}

@test "label with an OWNER comment that lacks the phrase: fails" {
    run approval_evaluate 'milestone-gate' < <(_rec OWNER 'looks good, merge later')
    assert_failure 1
    assert_output "${MISSING}"
}

# --- approver is not OWNER ---------------------------------------------------

@test "the phrase from a non-OWNER author does not count" {
    local _assoc
    for _assoc in MEMBER COLLABORATOR CONTRIBUTOR FIRST_TIME_CONTRIBUTOR NONE owner ''; do
        run approval_evaluate 'milestone-gate' < <(_rec "${_assoc}" "${PHRASE}")
        assert_failure 1
        assert_output "${MISSING}"
    done
}

# --- agent-marked comments ---------------------------------------------------

@test "a [claude]-prefixed comment containing the phrase does not count" {
    run approval_evaluate 'milestone-gate' < <(_rec OWNER "[claude] 維護者說${PHRASE}")
    assert_failure 1
    assert_output "${MISSING}"
}

@test "a [codex]-prefixed comment containing the phrase does not count" {
    run approval_evaluate 'milestone-gate' < <(_rec OWNER "[codex] ${PHRASE}")
    assert_failure 1
    assert_output "${MISSING}"
}

@test "leading whitespace before the agent marker does not hide it" {
    run approval_evaluate 'milestone-gate' < <(_rec OWNER $'\n  [claude] '"${PHRASE}")
    assert_failure 1
}

# --- correct human approval --------------------------------------------------

@test "an OWNER comment containing the phrase passes" {
    run approval_evaluate 'milestone-gate' < <(_rec OWNER "實機驗收通過,${PHRASE}。")
    assert_success
    assert_output --partial "${PHRASE}"
}

@test "the phrase on a later line of a multi-line body with tabs still passes" {
    run approval_evaluate 'milestone-gate' < <(_rec OWNER $'checklist done\n\tall\tgreen\n'"${PHRASE}")
    assert_success
}

@test "an agent marker later in the body does not disqualify a human comment" {
    run approval_evaluate 'milestone-gate' < <(_rec OWNER "${PHRASE}(回覆 [claude] 的整理)")
    assert_success
}

@test "one human approval among agent and non-OWNER comments passes" {
    run approval_evaluate $'milestone-gate\nenhancement' < <(
        _rec OWNER "[claude] 請維護者留言${PHRASE}"
        _rec NONE "${PHRASE}"
        _rec OWNER "${PHRASE}"
        _rec OWNER '[codex] 可合併'
    )
    assert_success
}

@test "the last record passes even without a trailing NUL" {
    run approval_evaluate 'milestone-gate' < <(_rec OWNER 'x'; printf 'OWNER\t%s' "${PHRASE}")
    assert_success
}

# --- the per-comment predicate ----------------------------------------------

@test "approval_is_human_approval is the per-comment rule" {
    run approval_is_human_approval OWNER "${PHRASE}"
    assert_success
    run approval_is_human_approval MEMBER "${PHRASE}"
    assert_failure
    run approval_is_human_approval OWNER "[codex] ${PHRASE}"
    assert_failure
    run approval_is_human_approval OWNER 'ok'
    assert_failure
}

@test "approval_phrase prints the approval phrase without a newline" {
    run approval_phrase
    assert_success
    assert_output "${PHRASE}"
    [[ "$(approval_phrase; printf x)" == "${PHRASE}x" ]]
}

@test "agy and Gemini markers cannot count as human approval" {
    local _agent
    for _agent in agy gemini; do
        run bash -c 'source "$1"; approval_is_human_approval OWNER "  [$2] $(approval_phrase)"' _ \
            "${REPO_ROOT}/lib/approval.sh" "${_agent}"
        assert_failure 1
    done
}

# --- merge queue ref parsing (issue #1148) ------------------------------------

SHA40='0123456789abcdef0123456789abcdef01234567'

@test "approval_pr_from_merge_group_ref prints N from a valid queue ref (#1148)" {
    run approval_pr_from_merge_group_ref "refs/heads/gh-readonly-queue/main/pr-1148-${SHA40}"
    assert_success
    assert_output 1148
    run approval_pr_from_merge_group_ref "refs/heads/gh-readonly-queue/main/pr-7-${SHA40}"
    assert_success
    assert_output 7
}

@test "approval_pr_from_merge_group_ref accepts a base branch containing slashes (#1148)" {
    run approval_pr_from_merge_group_ref "refs/heads/gh-readonly-queue/m3/x-acceptance/pr-42-${SHA40}"
    assert_success
    assert_output 42
}

@test "approval_pr_from_merge_group_ref fails closed on a malformed ref (#1148)" {
    local _ref
    for _ref in \
        '' \
        'main' \
        "refs/heads/main" \
        "refs/heads/gh-readonly-queue/main/pr--${SHA40}" \
        "refs/heads/gh-readonly-queue/main/pr-${SHA40}" \
        "refs/heads/gh-readonly-queue/main/pr-abc-${SHA40}" \
        "refs/heads/gh-readonly-queue/main/pr-0-${SHA40}" \
        "refs/heads/gh-readonly-queue/main/pr-12" \
        'refs/heads/gh-readonly-queue/main/pr-12-nothex' \
        "refs/heads/feature/pr-12-${SHA40}" \
        "refs/heads/gh-readonly-queue/main/pr-12-${SHA40}-extra" \
        "refs/heads/gh-readonly-queue/main/pr-12x-${SHA40}"; do
        run approval_pr_from_merge_group_ref "${_ref}"
        assert_failure
        assert_output ''
    done
}

# --- gate decision over the GitHub data (issue #1148) -------------------------
#
# approval_gate_run <event> <pr_number> <merge_group_ref> <repo> reads the
# PR's labels and comments through `gh api` and decides with
# approval_evaluate. A `gh` function stands in for the network.

_comments_json() {
    # $1 = author_association, $2 = body
    jq -nc --arg a "$1" --arg b "$2" '[{author_association: $a, body: $b}]'
}

_stub_gh() {
    STUB_LOG="${BATS_TEST_TMPDIR}/gh.log"
    : > "${STUB_LOG}"
    export APPROVAL_RETRY_DELAY=0
    gh() {
        printf '%s\n' "$*" >> "${STUB_LOG}"
        [[ -z "${STUB_GH_FAIL:-}" ]] || return 1
        local _n _lv _cv _all="$*"
        _n="${_all#*issues/}"; _n="${_n%%/*}"
        _lv="STUB_LABELS_${_n}"; _cv="STUB_COMMENTS_${_n}"
        case "$*" in
            *'/compare/'*)
                [[ -z "${STUB_COMPARE_FAIL:-}" ]] || return 1
                printf '%s\n' "${STUB_COMPARE-Merge pull request #77 from o/b}" ;;
            *'/labels'*) printf '%s' "${!_lv-${STUB_LABELS-}}" ;;
            *'/comments'*) printf '%s' "${!_cv-${STUB_COMMENTS-[]}}" ;;
            *) return 1 ;;
        esac
    }
}

@test "gate: a PR without the milestone-gate label passes (#1148)" {
    _stub_gh
    STUB_LABELS=$'bug\nenhancement'
    run approval_gate_run pull_request 5 '' o/r
    assert_success
}

@test "gate: milestone-gate label and no approval fails (#1148)" {
    _stub_gh
    STUB_LABELS='milestone-gate'
    STUB_COMMENTS='[]'
    run approval_gate_run pull_request 5 '' o/r
    assert_failure
    assert_output --partial "${MISSING}"
}

@test "gate: milestone-gate label and an OWNER approval passes (#1148)" {
    _stub_gh
    STUB_LABELS='milestone-gate'
    STUB_COMMENTS="$(_comments_json OWNER "${PHRASE}")"
    run approval_gate_run pull_request 5 '' o/r
    assert_success
}

@test "gate: an agent-marked OWNER comment does not approve (#1148)" {
    _stub_gh
    STUB_LABELS='milestone-gate'
    STUB_COMMENTS="$(_comments_json OWNER "[claude] ${PHRASE}")"
    run approval_gate_run pull_request 5 '' o/r
    assert_failure
}

@test "gate: a non-OWNER comment with the phrase does not approve (#1148)" {
    _stub_gh
    STUB_LABELS='milestone-gate'
    local _assoc
    for _assoc in MEMBER COLLABORATOR CONTRIBUTOR NONE; do
        STUB_COMMENTS="$(_comments_json "${_assoc}" "${PHRASE}")"
        run approval_gate_run pull_request 5 '' o/r
        assert_failure
    done
}

@test "gate: merge_group parses the PR number from the queue ref and queries that PR (#1148)" {
    _stub_gh
    STUB_LABELS='milestone-gate'
    STUB_COMMENTS="$(_comments_json OWNER "${PHRASE}")"
    run approval_gate_run merge_group '' "refs/heads/gh-readonly-queue/main/pr-77-${SHA40}" o/r "${BASE40}" "${SHA40}"
    assert_success
    run grep -c 'repos/o/r/issues/77/' "${STUB_LOG}"
    assert_output 2
}

@test "gate: merge_group with a gate label and no approval fails (#1148)" {
    _stub_gh
    STUB_LABELS='milestone-gate'
    STUB_COMMENTS='[]'
    run approval_gate_run merge_group '' "refs/heads/gh-readonly-queue/main/pr-77-${SHA40}" o/r "${BASE40}" "${SHA40}"
    assert_failure
}

@test "gate: merge_group without the label passes (#1148)" {
    _stub_gh
    STUB_LABELS='bug'
    run approval_gate_run merge_group '' "refs/heads/gh-readonly-queue/main/pr-77-${SHA40}" o/r "${BASE40}" "${SHA40}"
    assert_success
}

@test "gate: merge_group with an unparsable ref fails closed and queries nothing (#1148)" {
    _stub_gh
    STUB_LABELS='bug'
    run approval_gate_run merge_group '' 'refs/heads/gh-readonly-queue/main/pr-x' o/r "${BASE40}" "${SHA40}"
    assert_failure
    [[ ! -s "${STUB_LOG}" ]]
}

@test "gate: an unreadable PR fails closed on both events (#1148)" {
    _stub_gh
    STUB_GH_FAIL=1
    run approval_gate_run pull_request 5 '' o/r
    assert_failure
    run approval_gate_run merge_group '' "refs/heads/gh-readonly-queue/main/pr-77-${SHA40}" o/r "${BASE40}" "${SHA40}"
    assert_failure
}

@test "gate: a pull_request event with a missing or non-numeric PR number fails closed (#1148)" {
    _stub_gh
    STUB_LABELS='bug'
    run approval_gate_run pull_request '' '' o/r
    assert_failure
    run approval_gate_run pull_request 'x;1' '' o/r
    assert_failure
}

@test "gate: other events (push) have no PR and pass without querying (#1148)" {
    _stub_gh
    run approval_gate_run push '' '' o/r
    assert_success
    [[ ! -s "${STUB_LOG}" ]]
}

# --- merge_group with several PRs in one group (issue #1148) ------------------
#
# The queue may build one commit holding up to 5 PRs; head_ref names only the
# last. Every PR merged between base_sha and head_sha is evaluated.

BASE40="$(printf 'b%.0s' {1..40})"

# Per-PR data for the gh stub, set by name because the stub reads it indirectly.
_stub_pr_labels() { printf -v "STUB_LABELS_$1" '%s' "$2"; }
_stub_pr_comments() { printf -v "STUB_COMMENTS_$1" '%s' "$2"; }

@test "gate: a gate PR earlier in a grouped merge_group without approval fails (#1148)" {
    _stub_gh
    STUB_COMPARE=$'Merge pull request #55 from o/a\nMerge pull request #77 from o/b'
    _stub_pr_labels 55 'milestone-gate'
    _stub_pr_comments 55 '[]'
    _stub_pr_labels 77 'bug'
    run approval_gate_run merge_group '' "refs/heads/gh-readonly-queue/main/pr-77-${SHA40}" o/r "${BASE40}" "${SHA40}"
    assert_failure
    run grep -c 'repos/o/r/issues/55/' "${STUB_LOG}"
    assert_output 2
}

@test "gate: a grouped merge_group passes when every gate PR is approved (#1148)" {
    _stub_gh
    STUB_COMPARE=$'Merge pull request #55 from o/a\nMerge pull request #77 from o/b'
    _stub_pr_labels 55 'milestone-gate'
    _stub_pr_comments 55 "$(_comments_json OWNER "${PHRASE}")"
    _stub_pr_labels 77 'bug'
    run approval_gate_run merge_group '' "refs/heads/gh-readonly-queue/main/pr-77-${SHA40}" o/r "${BASE40}" "${SHA40}"
    assert_success
}

@test "gate: merge_group fails closed when the group commits cannot be listed (#1148)" {
    _stub_gh
    STUB_LABELS='bug'
    STUB_COMPARE_FAIL=1
    run approval_gate_run merge_group '' "refs/heads/gh-readonly-queue/main/pr-77-${SHA40}" o/r "${BASE40}" "${SHA40}"
    assert_failure
}

@test "gate: merge_group without base and head shas fails closed (#1148)" {
    _stub_gh
    STUB_LABELS='bug'
    run approval_gate_run merge_group '' "refs/heads/gh-readonly-queue/main/pr-77-${SHA40}" o/r '' ''
    assert_failure
}
