#!/usr/bin/env bats
# test/unit/auto_merge_yml_spec.bats - .github/workflows/auto-merge.yml wiring
# (issue #1149)
#
# WHAT THIS PROVES (textual assertions, comment lines dropped; the test image
# has no YAML parser). One @test, one failure line per broken rule:
#   - triggers: pull_request_target (labeled, synchronize, reopened,
#     converted_to_draft) and issue_comment (created, edited); never
#     pull_request;
#   - permissions are exactly contents: write and pull-requests: write;
#   - only the workflow token (github.token) is used, no secrets;
#   - trusted code only: the checkout is pinned to the default branch with
#     persist-credentials: false and nothing fetches the PR head;
#   - the decision comes from lib/auto_merge.sh (auto_merge_decide) and the
#     milestone path from lib/approval.sh (approval_evaluate);
#   - enable runs `gh pr merge ... --auto --merge --match-head-commit`,
#     disable runs `--disable-auto` and removes the ready-to-merge label;
#   - untrusted event text is never interpolated into the script;
#   - the unit spec is a required spec of test.sh.

load "${BATS_TEST_DIRNAME}/../helper/common"

@test "auto-merge.yml is wired as issue 1149 specifies" {
    local yml="${REPO_ROOT}/.github/workflows/auto-merge.yml"
    [ -f "${yml}" ]
    local body perms
    body="$(grep -vE '^ *#' "${yml}")"
    perms="$(awk '/^permissions:$/ {on=1; next} on && /^  [a-z-]+: / {sub(/^  /,""); print; next} on {exit}' <<< "${body}" | sort)"
    local failed=0
    _need() { # <description> <fixed string>
        grep -qF -- "$2" <<< "${body}" || { echo "MISSING: $1 ($2)" >&2; failed=1; }
    }
    _forbid() { # <description> <fixed string>
        if grep -qF -- "$2" <<< "${body}"; then echo "FORBIDDEN: $1 ($2)" >&2; failed=1; fi
    }
    [ "${perms}" = "$(printf '%s\n' 'contents: write' 'pull-requests: write')" ] \
        || { echo "permissions are: ${perms}" >&2; failed=1; }
    grep -qE '^  pull_request_target:' <<< "${body}" || { echo "MISSING pull_request_target" >&2; failed=1; }
    grep -qE '^  issue_comment:' <<< "${body}" || { echo "MISSING issue_comment" >&2; failed=1; }
    if grep -qE '^  pull_request:' <<< "${body}"; then echo "FORBIDDEN pull_request trigger" >&2; failed=1; fi
    _need 'labeled' 'labeled'
    _need 'synchronize' 'synchronize'
    _need 'reopened' 'reopened'
    _need 'converted_to_draft' 'converted_to_draft'
    _need 'default-branch checkout' "ref: \${{ github.event.repository.default_branch }}"
    _need 'no persisted credentials' 'persist-credentials: false'
    _forbid 'PR head checkout' 'pull_request.head.ref'
    _forbid 'refs/pull' 'refs/pull/'
    _need 'workflow token' "GH_TOKEN: \${{ github.token }}"
    _forbid 'secrets' 'secrets.'
    _need 'decision library' 'source lib/auto_merge.sh'
    _need 'decision call' 'auto_merge_decide'
    _need 'approval library' 'source lib/approval.sh'
    _need 'approval call' 'approval_evaluate'
    _need 'enable' '--auto --merge --match-head-commit'
    _need 'disable' '--disable-auto'
    _need 'remove label' '--remove-label ready-to-merge'
    _forbid 'comment body interpolation' 'github.event.comment'
    _forbid 'title interpolation' 'github.event.pull_request.title'
    _forbid 'head ref interpolation' 'github.head_ref'
    run bash -c 'source "$1" && _required_specs unit' _ "${REPO_ROOT}/script/test/test.sh"
    grep -qxF "unit/$(basename -- "${BATS_TEST_FILENAME}")" <<< "${output}" \
        || { echo "spec is not a required unit spec" >&2; failed=1; }
    [ "${failed}" -eq 0 ]
}
