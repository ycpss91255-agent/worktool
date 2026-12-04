#!/usr/bin/env bats
# test/unit/script/full_run_spec.bats - .agents/script/monitor/full-run.sh
# (issue #837)
#
# WHAT THIS PROVES
#   Hand-over and release need a green full serial run of the EXACT commit.
#   The script finds the newest Nightly run titled `full-serial <sha>` and
#   answers green (0) only with four successful jobs and checkout proofs; a newer
#   failure beats an older success, a run of another sha never counts, a
#   run still going is pending (3), and no run at all or a failed query is
#   not green (1). --dispatch starts a run for the sha when none exists or
#   the newest failed; --wait N polls a pending run for at most N seconds.
#
# HOW
#   A fake gh on PATH serves `gh run list` from a TSV fixture (the shape the
#   script asks for with --jq), answers the commit check (`gh api
#   repos/<repo>/commits/<sha>`, #865) and records `gh workflow run`. No
#   network. The fake gh applies --jq like gh's built-in jq, and the script
#   runs with jq absent from PATH: the host has only docker, just, gh and
#   git (#1104, ADR-0011).

load "${BATS_TEST_DIRNAME}/../../helper/common"

SHA=0123456789abcdef0123456789abcdef01234567
OTHER=fedcba9876543210fedcba9876543210fedcba98

setup() {
    SCRIPT="${REPO_ROOT}/.agents/script/monitor/full-run.sh"
    BIN="${BATS_TEST_TMPDIR}/bin"
    RUNS="${BATS_TEST_TMPDIR}/runs.tsv"
    GH_CALLS="${BATS_TEST_TMPDIR}/gh-calls"
    VIEW="${BATS_TEST_TMPDIR}/view.json"
    JQ_BIN="$(command -v jq)"
    NOJQ="$(_path_without_jq)"
    jq -n --arg sha "${SHA}" '{displayTitle: ("full-serial " + $sha), headSha: $sha, event: "push", status: "completed", conclusion: "success", jobs:
        ["full-serial (ubuntu-latest)", "full-serial (ubuntu-24.04-arm)",
         "isolation (ubuntu-latest)", "isolation (ubuntu-24.04-arm)"] |
        map({name: ., status: "completed", conclusion: "success", steps:
            [{name: ("Verify checkout " + $sha), status: "completed", conclusion: "success"}]})}' >"${VIEW}"
    mkdir -p "${BIN}"
    : >"${RUNS}"
    cat >"${BIN}/gh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"${GH_CALLS}"
[[ -z "${FAKE_GH_FAIL:-}" ]] || exit 1
case "$1 $2" in
    "api repos/"*/commits/*)
        if [[ -n "${FAKE_GH_NO_COMMIT:-}" ]]; then
            printf 'gh: No commit found for SHA: %s (HTTP %s)\n' "${2##*/}" "${FAKE_GH_NO_COMMIT}" >&2
            exit 1
        fi
        [[ -z "${FAKE_GH_API_DOWN:-}" ]] || { printf 'error connecting to api.github.com\n' >&2; exit 1; }
        printf '%s\n' "${2##*/}" ;;
    "run list") cat -- "${RUNS}" ;;
    "run view")
        [[ -z "${FAKE_GH_VIEW_FAIL:-}" ]] || exit 1
        expr=''
        while [[ $# -gt 0 ]]; do
            [[ "$1" != --jq ]] || expr="$2"
            shift
        done
        if [[ -z "${expr}" ]]; then cat -- "${VIEW}"; else "${JQ_BIN}" -r "${expr}" "${VIEW}" || exit 1; fi ;;
    "workflow run")
        [[ -z "${FAKE_FLIP:-}" ]] || cp -- "${FAKE_FLIP}" "${RUNS}"
        if [[ -n "${FAKE_DISPATCH_URL:-}" ]]; then printf '%s\n' "${FAKE_DISPATCH_URL}"; fi ;;
    *) exit 99 ;;
esac
EOF
    chmod +x "${BIN}/gh"
    cat >"${BIN}/date" <<'EOF'
#!/usr/bin/env bash
printf '1794276000 2026-11-10T02:30:00Z\n'
EOF
    chmod +x "${BIN}/date"
    export WORKTOOL_AGENT_STATE_DIR="${BATS_TEST_TMPDIR}/state"
    export RUNS GH_CALLS VIEW JQ_BIN
}

# Mirror every PATH command except jq into one directory.
_path_without_jq() {
    local dir="${BATS_TEST_TMPDIR}/no-jq" entry tool
    local -a entries
    mkdir -p "${dir}"
    IFS=: read -ra entries <<<"${PATH}"
    for entry in "${entries[@]}"; do
        for tool in "${entry}"/*; do
            [[ -f "${tool}" && -x "${tool}" && "${tool##*/}" != jq ]] || continue
            [[ -e "${dir}/${tool##*/}" ]] || ln -s "${tool}" "${dir}/${tool##*/}"
        done
    done
    printf '%s\n' "${dir}"
}

# _run <title> <status> <conclusion> <id> <createdAt>
_run() {
    printf '%s\t%s\t%s\t%s\t%s\n' "$1" "$2" "$3" "$4" "$5" >>"${RUNS}"
}

_fr() {
    PATH="${BIN}:${NOJQ}" run "${SCRIPT}" --repo owner/repo --sha "${SHA}" "$@"
}

@test "verified jobs are judged without host jq (#1104)" {
    PATH="${BIN}:${NOJQ}" run command -v jq
    assert_failure
    _run "full-serial ${SHA}" completed success 11 2026-11-10T01:00:00Z
    _fr
    assert_success
    assert_output "full-run: ${SHA} completed success run=11"
}

# Closing and reopening the --jq quote around ${SHA} hides the program from
# the linter and breaks on any quote in it; the program stays one quoted
# heredoc and the values are substituted into it (#1104).
@test "the jq program is not spliced through shell quotes (#1104)" {
    local splice
    splice="$(printf '\042\047\042$%s' '{SHA}')"
    run grep -nF -e "${splice}" "${SCRIPT}"
    assert_failure
    assert_output ""
}

# The title prefix is defined once, in TITLE; the jq program receives it
# instead of repeating the literal, so the two cannot drift apart (#1104).
@test "the run title is defined once and not repeated in the jq program (#1104)" {
    run grep -cF '"full-serial "' "${SCRIPT}"
    assert_output 0
}

@test "the newest run of the sha completed with success is green (0)" {
    _run "full-serial ${SHA}" completed success 11 2026-11-10T01:00:00Z
    _fr
    assert_success
    assert_output "full-run: ${SHA} completed success run=11"
}

@test "a newer failure beats an older success (not green, 1)" {
    _run "full-serial ${SHA}" completed success 11 2026-11-10T01:00:00Z
    _run "full-serial ${SHA}" completed failure 12 2026-11-10T02:00:00Z
    _fr
    assert_failure 1
    assert_output "full-run: ${SHA} completed failure run=12"
}

@test "a green run of another sha never counts; no run of the sha is not green (1)" {
    _run "full-serial ${OTHER}" completed success 11 2026-11-10T01:00:00Z
    _fr
    assert_failure 1
    assert_output "full-run: ${SHA} none"
}

@test "a run still going is pending (3)" {
    _run "full-serial ${SHA}" in_progress "" 13 2026-11-10T03:00:00Z
    _fr
    assert_failure 3
    assert_output "full-run: ${SHA} in_progress run=13"
}

@test "a failed query is not green (1), never pending or green" {
    _run "full-serial ${SHA}" completed success 11 2026-11-10T01:00:00Z
    FAKE_GH_FAIL=1 _fr
    assert_failure 1
}

@test "--dispatch starts a run for the sha on main when none exists and reports pending (3)" {
    _fr --dispatch
    assert_failure 3
    run grep -x "workflow run nightly.yml -R owner/repo --ref main -f sha=${SHA}" "${GH_CALLS}"
    assert_success
}

@test "--dispatch starts a new run when the newest one failed, but never when one is green or going" {
    _run "full-serial ${SHA}" completed failure 12 2026-11-10T02:00:00Z
    _fr --dispatch
    assert_failure 3
    run grep -c '^workflow run ' "${GH_CALLS}"
    assert_output 1
    : >"${GH_CALLS}"; : >"${RUNS}"
    _run "full-serial ${SHA}" completed success 11 2026-11-10T01:00:00Z
    _fr --dispatch
    assert_success
    run grep -c '^workflow run ' "${GH_CALLS}"
    assert_output 0
    : >"${GH_CALLS}"; : >"${RUNS}"
    _run "full-serial ${SHA}" queued "" 14 2026-11-10T04:00:00Z
    _fr --dispatch
    assert_failure 3
    run grep -c '^workflow run ' "${GH_CALLS}"
    assert_output 0
}

@test "--wait discovers a newly dispatched run behind a missing or stale listing (#1247)" {
    local previous conclusion expected
    cat >"${BIN}/sleep" <<EOF
#!/usr/bin/env bash
cp -- "${BATS_TEST_TMPDIR}/done.tsv" "${RUNS}"
EOF
    chmod +x "${BIN}/sleep"
    for previous in none failure; do
        : >"${RUNS}"
        if [[ "${previous}" == failure ]]; then
            _run "full-serial ${SHA}" completed failure 12 2026-11-10T02:00:00Z
        fi
        _run "full-serial ${OTHER}" completed success 90 2026-11-10T09:00:00Z
        cp "${RUNS}" "${BATS_TEST_TMPDIR}/before.tsv"
        for conclusion in success failure; do
            expected=0
            if [[ "${conclusion}" == failure ]]; then expected=1; fi
            cp "${BATS_TEST_TMPDIR}/before.tsv" "${RUNS}"
            _fr --dispatch --wait 30
            assert_failure 3
            assert_output "full-run: ${SHA} dispatched"
            cp "${RUNS}" "${BATS_TEST_TMPDIR}/done.tsv"
            printf 'full-serial %s\tcompleted\t%s\t13\t2026-11-10T03:00:00Z\n' "${SHA}" "${conclusion}" >>"${BATS_TEST_TMPDIR}/done.tsv"
            _fr --wait 30
            assert_output "full-run: ${SHA} completed ${conclusion} run=13"
            assert_equal "${status}" "${expected}"
        done
    done
}

@test "--wait polls a pending run until it settles, bounded by its seconds" {
    _run "full-serial ${SHA}" in_progress "" 13 2026-11-10T03:00:00Z
    printf 'full-serial %s\tcompleted\tsuccess\t13\t2026-11-10T03:00:00Z\n' "${SHA}" >"${BATS_TEST_TMPDIR}/done.tsv"
    # The first poll flips the fixture to done.
    cat >"${BIN}/sleep" <<EOF
#!/usr/bin/env bash
cp -- "${BATS_TEST_TMPDIR}/done.tsv" "${RUNS}"
EOF
    chmod +x "${BIN}/sleep"
    WORKTOOL_FULL_RUN_POLL=1 _fr --wait 30
    assert_success
    assert_output --partial "full-run: ${SHA} completed success run=13"
}

@test "--wait ignores a pre-dispatch failure that appears after an empty listing (#1247)" {
    _fr --dispatch
    assert_failure 3
    cat >"${BIN}/sleep" <<EOF
#!/usr/bin/env bash
if [[ ! -s "${RUNS}" ]]; then
    printf 'full-serial %s\tcompleted\tfailure\t12\t2026-11-10T02:00:00Z\n' "${SHA}" >"${RUNS}"
else
    printf 'full-serial %s\tcompleted\tsuccess\t13\t2026-11-10T03:00:00Z\n' "${SHA}" >>"${RUNS}"
fi
EOF
    chmod +x "${BIN}/sleep"
    _fr --wait 5
    assert_success
    assert_output "full-run: ${SHA} completed success run=13"
}

@test "post-dispatch discovery returns none at its deadline and clamps the sleep (#1247)" {
    _run "full-serial ${SHA}" completed failure 12 2026-11-10T02:00:00Z
    _fr --dispatch
    assert_failure 3
    local real_sleep
    real_sleep="$(command -v sleep)"
    cat >"${BIN}/sleep" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$1" >>"${BATS_TEST_TMPDIR}/sleeps"
exec "${real_sleep}" "\$1"
EOF
    chmod +x "${BIN}/sleep"
    WORKTOOL_FULL_RUN_POLL=30 _fr --wait 1
    assert_failure 1
    assert_output "full-run: ${SHA} none"
    run cat "${BATS_TEST_TMPDIR}/sleeps"
    assert_output 1
}

@test "the dispatch run ID excludes an unseen older run created in the same second (#1247)" {
    FAKE_DISPATCH_URL=https://github.com/owner/repo/actions/runs/13 _fr --dispatch
    assert_failure 3
    _run "full-serial ${SHA}" completed failure 12 2026-11-10T02:30:00Z
    cat >"${BIN}/sleep" <<EOF
#!/usr/bin/env bash
printf 'full-serial %s\tcompleted\tsuccess\t13\t2026-11-10T02:30:00Z\n' "${SHA}" >>"${RUNS}"
printf 'full-serial %s\tcompleted\tfailure\t14\t2026-11-10T02:30:00Z\n' "${SHA}" >>"${RUNS}"
EOF
    chmod +x "${BIN}/sleep"
    _fr --wait 5
    assert_failure 1
    assert_output "full-run: ${SHA} completed failure run=14"
}

@test "timestamp-only discovery ignores runs from the ambiguous dispatch second (#1247)" {
    _fr --dispatch
    assert_failure 3
    _run "full-serial ${SHA}" completed failure 12 2026-11-10T02:30:00Z
    cat >"${BIN}/sleep" <<EOF
#!/usr/bin/env bash
printf 'full-serial %s\tcompleted\tsuccess\t13\t2026-11-10T02:30:01Z\n' "${SHA}" >>"${RUNS}"
EOF
    chmod +x "${BIN}/sleep"
    _fr --wait 5
    assert_success
    assert_output "full-run: ${SHA} completed success run=13"
}

@test "--wait without a prior dispatch reports none or settled failure immediately (#1247)" {
    cat >"${BIN}/sleep" <<'EOF'
#!/usr/bin/env bash
exit 99
EOF
    chmod +x "${BIN}/sleep"
    _fr --wait 30
    assert_failure 1
    assert_output "full-run: ${SHA} none"
    _run "full-serial ${SHA}" completed failure 12 2026-11-10T02:00:00Z
    _fr --wait 30
    assert_failure 1
    assert_output "full-run: ${SHA} completed failure run=12"
}

@test "--wait gives up at its deadline and still reports pending (3)" {
    _run "full-serial ${SHA}" in_progress "" 13 2026-11-10T03:00:00Z
    WORKTOOL_FULL_RUN_POLL=1 _fr --wait 2
    assert_failure 3
}

@test "arguments: --repo and a full 40-hex --sha are required; unknown options exit 2" {
    PATH="${BIN}:${PATH}" run "${SCRIPT}" --sha "${SHA}"
    assert_failure 2
    PATH="${BIN}:${PATH}" run "${SCRIPT}" --repo owner/repo --sha main
    assert_failure 2
    PATH="${BIN}:${PATH}" run "${SCRIPT}" --repo owner/repo --sha "${SHA}" --bogus
    assert_failure 2
    assert_output "full-run.sh: unknown option '--bogus' (see --help)"
    PATH="${BIN}:${PATH}" run "${SCRIPT}" --help
    assert_success
}

@test "full-run.sh runs under set -euo pipefail" {
    run grep -c '^set -euo pipefail$' "${SCRIPT}"
    assert_output 1
}

@test "--exclude-run ignores the named run, so a run can ask about its own sha (#851)" {
    _run "full-serial ${SHA}" completed success 11 2026-11-10T01:00:00Z
    _run "full-serial ${SHA}" in_progress "" 13 2026-11-10T03:00:00Z
    _fr --exclude-run 13
    assert_success
    assert_output "full-run: ${SHA} completed success run=11"
    _fr --exclude-run abc
    assert_failure 2
}

@test "the sha must be a commit of the repo: none exits 2 before any run is listed or dispatched, a failed check is not green (1) (#865)" {
    _run "full-serial ${SHA}" completed success 11 2026-11-10T01:00:00Z
    _fr
    assert_success
    run grep -x "api repos/owner/repo/commits/${SHA} --jq .sha" "${GH_CALLS}"
    assert_success
    for code in 422 404; do
        : >"${GH_CALLS}"
        FAKE_GH_NO_COMMIT="${code}" _fr --dispatch
        assert_failure 2
        assert_output --partial "full-run.sh: ${SHA} is not a commit of owner/repo (see --help)"
        run grep -c -e '^run list' -e '^workflow run' "${GH_CALLS}"
        assert_output 0
    done
    : >"${GH_CALLS}"
    FAKE_GH_API_DOWN=1 _fr --dispatch
    assert_failure 1
    run grep -c '^workflow run' "${GH_CALLS}"
    assert_output 0
}

@test "--help names every option the parser takes and every exit status (#876)" {
    local _opt
    PATH="${BIN}:${PATH}" run "${SCRIPT}" --help
    assert_success
    local _help="${output}"
    while IFS= read -r _opt; do
        assert [ -n "${_opt}" ]
        [[ "${_help}" == *"${_opt}"* ]] || fail "--help does not name ${_opt}"
    done < <(grep -oE '^ +--[a-z-]+(\|-h\|--help)?\)' "${SCRIPT}" | sed -E 's/^ +//; s/[|)].*//')
    for _opt in 'Exit 0' ' 1 ' ' 2 ' ' 3 '; do
        [[ "${_help}" == *"${_opt}"* ]] || fail "--help does not name '${_opt}'"
    done
}

@test "a latest skipped-success cannot hide an older actual failure" {
    _run "full-serial ${SHA}" completed failure 11 2026-11-10T01:00:00Z
    _run "full-serial ${SHA}" completed success 12 2026-11-10T02:00:00Z
    _mutate_view '.event = "schedule" | .jobs[].conclusion = "skipped"'
    _fr
    assert_failure 1
}

# Mutations act on Actions API-shaped evidence, never the gate implementation.
_mutate_view() {
    jq --arg sha "${SHA}" --arg other "${OTHER}" "$1" "${VIEW}" >"${VIEW}.tmp"
    mv "${VIEW}.tmp" "${VIEW}"
}

@test "all four required jobs and exact checkout proofs are mandatory, including both architectures" {
    local mutation
    cp "${VIEW}" "${VIEW}.good"
    _run "full-serial ${SHA}" completed success 11 2026-11-10T01:00:00Z
    for mutation in \
        '.jobs |= .[1:]' \
        '.jobs += [.jobs[0]]' \
        '.jobs[0].conclusion = "skipped"' \
        '.jobs[1].conclusion = "failure"' \
        '.jobs[2].status = "in_progress"' \
        '.jobs[3].steps = []' \
        ".jobs[0].steps[0].name = (\"Verify checkout \" + \$other)" \
        '.jobs[1].steps[0].conclusion = "skipped"' \
        '.jobs[2].steps += [.jobs[2].steps[0]]' \
        '.jobs[3].steps[0].status = "queued"' \
        ".headSha = \$other" \
        ".displayTitle = (\"full-serial \" + \$other)" \
        '.event = "pull_request"' \
        '.status = "in_progress"' \
        '.conclusion = "failure"'; do
        cp "${VIEW}.good" "${VIEW}"
        _mutate_view "${mutation}"
        _fr
        assert_failure 1
        assert_output --partial 'completed unverified run=11'
    done
}

@test "dispatch target is proven by actual checkout checks even when workflow head differs" {
    _run "full-serial ${SHA}" completed success 11 2026-11-10T01:00:00Z
    _mutate_view ".event = \"workflow_dispatch\" | .headSha = \$other"
    _fr
    assert_success
    _mutate_view ".jobs[0].steps[0].name = (\"Verify checkout \" + \$other)"
    _fr
    assert_failure 1
}

@test "failed job evidence query is not green and never dispatches on a query failure" {
    _run "full-serial ${SHA}" completed success 11 2026-11-10T01:00:00Z
    FAKE_GH_VIEW_FAIL=1 _fr --dispatch
    assert_failure 1
    assert_output --partial 'query-failed run=11'
    run grep -c '^workflow run ' "${GH_CALLS}"
    assert_output 0
}

@test "unverified success dispatches fresh evidence rather than falling back to an old green" {
    _run "full-serial ${SHA}" completed success 11 2026-11-10T01:00:00Z
    _mutate_view '.jobs = []'
    _fr --dispatch
    assert_failure 3
    assert_output "full-run: ${SHA} dispatched"
}

@test "malformed job evidence is a query failure and never dispatches" {
    _run "full-serial ${SHA}" completed success 11 2026-11-10T01:00:00Z
    printf 'not-json\n' >"${VIEW}"
    _fr --dispatch
    assert_failure 1
    assert_output --partial 'query-failed run=11'
}
