#!/usr/bin/env bats
# test/unit/ci_yml_spec.bats - .github/workflows/ci.yml runs every gate on
# BOTH architectures (M3, issue #149: amd64 + arm64 runner matrix)
#
# WHAT THIS PROVES
#   The workflow has a runner dimension on every leg-carrying job:
#
#   - build-image, gate (lint / test-matrix / test-integration / test-system /
#     test-acceptance), unit-shard (the unit tier's weighted shards, issue
#     #831) and test-system-real each `runs-on` the matrix runner
#     and their `runner:` dimension is EXACTLY the set {ubuntu-latest
#     (amd64), ubuntu-24.04-arm (arm64)} - no job hardcodes one
#     architecture, and a third runner (in the flow list or smuggled in
#     through `include:`) turns this spec red (issue #164);
#   - the `gate:` dimension is EXACTLY the set {lint, test-matrix,
#     test-integration, test-system, test-acceptance}, and the `include:`
#     that maps each gate to its `just test` tier names exactly those five
#     - a sixth gate anywhere turns this spec red (issue #164);
#   - the matrix `include:` is EXACTLY five entries and each entry is
#     EXACTLY one `gate` plus one `tier`, the entry set being {lint=lint,
#     test-matrix=matrix, test-integration=integration, test-system=system,
#     test-acceptance=acceptance}: a swapped or wrong tier, an entry
#     without a tier or with two, an extra key inside an entry, or an
#     extra entry that names no gate at all (`- experimental: true`) turns
#     this spec red (codex rounds 1 and 2 on issue #164);
#   - the prebuilt test-image artifact is per-arch: the upload name in
#     build-image and the download name in gate are the SAME string and
#     carry the runner, so the two build legs cannot collide and every gate
#     loads its own arch's image;
#   - job names carry the runner so a check reads "lint (ubuntu-24.04-arm)";
#   - ci-passed `needs` every other job (so every matrix leg of each), under
#     `if: always()`, and requires success; verify-all is required only on
#     milestone-gate PRs. Its shell is executed against a result table;
#   - `--privileged` is mentioned by the test-system-real job only;
#   - the commit-email job (issue #234) checks out the full history,
#     sources lib/commit_email.sh, picks the range with commit_email_range
#     (event data plus the default branch ref; one revision per line, each
#     a separate git log argument), feeds `git log` records to
#     commit_email_evaluate, and ci-passed requires it like every other job.
#     Its check step gets the job token (contents: read) for the noreply ID
#     lookup (#515); the checkout persists no credentials.
#   - commit-attribution uses the same event range, checks commit messages
#     and pull request bodies through lib/commit_attribution.sh, and joins
#     ci-passed.
#   - pushes remain main-only; PR bases include main and milestone
#     acceptance branches such as m3/5-acceptance (issue #389).
#   - code path vs meta path (issue #688): one routing expression, verbatim
#     in run-name, concurrency and the route job; the code tiers run only
#     on the code path; on the meta path prior-run (lib/ci_prior_run.sh)
#     must prove the latest code run of the head sha passed every leg the
#     lib expects, and those legs are exactly the ones ci.yml runs; only
#     pull_request runs cancel in progress; ci-passed re-reads the live PR
#     body and its aggregator shell is executed for both paths.
#
#   This spec is a REQUIRED unit spec of test.sh, so it cannot be deleted
#   silently.
#
# HOW
#   Textual assertions on the checked-in ci.yml (the test image has no YAML
#   parser): a job block is the lines from `  <id>:` under `jobs:` up to
#   the next two-space-indented key, with comment lines dropped so a runner
#   name in a comment never satisfies an assertion. Flow lists
#   (`key: [a, b]`) are split into their items and compared as SORTED SETS
#   against the expected set (order-insensitive, but any extra or missing
#   item fails). Nothing runs and nothing is copied.

load "${BATS_TEST_DIRNAME}/../helper/common"

setup() {
    CI_YML="${REPO_ROOT}/.github/workflows/ci.yml"
    RUNNERS=(ubuntu-latest ubuntu-24.04-arm)
    LEG_JOBS=(build-image gate unit-shard test-system-real verify-all)
    GATES=(lint-system-acceptance test-matrix test-integration)
    # The unit tier runs as UNIT_SHARDS weighted shards (issue #831).
    UNIT_SHARDS=4
    # gate=tier: the `just test <tier>` each gate runs (the include map).
    # lint, system and acceptance share one leg per runner (issue #841).
    TIERS=("lint-system-acceptance=lint system acceptance" test-matrix=matrix
        test-integration=integration)
    # The literal GitHub expression as it appears in ci.yml.
    ARTIFACT="worktool-test-image-\${{ matrix.runner }}"
    # The one routing expression (issue #688): true = code path (every
    # tier runs), false = meta path (PR body / title / label edit). It is
    # repeated verbatim in run-name, concurrency and the route job.
    CODE_EXPR="(github.event_name != 'pull_request' || github.event.action == 'opened' || github.event.action == 'synchronize' || github.event.action == 'reopened' || (github.event.action == 'labeled' && github.event.label.name == 'milestone-gate') || (github.event.action == 'edited' && github.event.changes.base != null))"
}

_ci_gate_doc_contract() {
    local doc="$1" section
    section="$(sed -n '/^## CI$/,/^### /p' "${doc}")" || return 1
    [[ "${section}" == *'CI 的 2.1／2.3 等待並判讀同一次'* ]] || return 1
    [[ "${section}" == *'run、同一 PR head SHA 的必要 gate job'* ]] || return 1
    [[ "${section}" == *'2.3 另檢查 integration 與 system-real 日誌'* ]] || return 1
    [[ "${section}" == *"\`test-system-real\` 前置 job 以 \`--privileged\` 實跑"* ]] || return 1
    [[ "${section}" == *"CI 模式的 \`verify-all\` 對 2.1／2.3 只判讀"* ]] || return 1
    [[ "${section}" == *'這些 job 的結果與日誌，不重跑 2.1／2.3 的測試 tier'* ]] || return 1
    [[ "${section}" == *'缺少或不符的證據不通過'* ]] || return 1
    [[ "${section}" == *'不退回重跑；本機則完整執行這兩項'* ]] || return 1
    [[ "${section}" != *"間接使用 \`--privileged\`"* ]]
}

@test "CI reference docs describe verify-all conditional gating and same-run evidence" {
    run sed -n '/^## CI$/,/^### /p' "${REPO_ROOT}/doc/structure.md"
    assert_success
    assert_output --partial 'verify-all'
    assert_output --partial 'milestone-gate'
    assert_output --partial 'just test accept-all'
    assert_output --partial '普通 PR 與 main push'
    refute_output --partial "**唯一**使用 \`--privileged\`"
    run _ci_gate_doc_contract "${REPO_ROOT}/doc/structure.md"
    assert_success

    run grep 'ci.yml .*GitHub Actions' "${REPO_ROOT}/doc/structure.md"
    assert_success
    assert_output --partial 'verify-all'
    assert_output --partial 'milestone-gate'

    run sed -n '/^3\. CI(/,/^4\./p' "${REPO_ROOT}/doc/design.md"
    assert_success
    assert_output --partial 'verify-all'
    assert_output --partial 'just test accept-all'
    assert_output --partial 'milestone-gate'
    assert_output --partial 'ci-passed'
    assert_output --partial '普通 PR 與 main push'
}

@test "CI gate documentation rejects missing or obsolete evidence claims" {
    local doc="${BATS_TEST_TMPDIR}/structure.md"
    cp "${REPO_ROOT}/doc/structure.md" "${doc}"
    sed -i 's/CI 的 2.1／2.3 等待並判讀同一次/CI 的 2.1／2.3 重新執行/' "${doc}"
    run _ci_gate_doc_contract "${doc}"
    assert_failure

    cp "${REPO_ROOT}/doc/structure.md" "${doc}"
    sed -i 's/這些 job 的結果與日誌，不重跑 2.1／2.3 的測試 tier/這些 job 的結果，並重跑 2.1／2.3 的測試 tier/' "${doc}"
    run _ci_gate_doc_contract "${doc}"
    assert_failure

    cp "${REPO_ROOT}/doc/structure.md" "${doc}"
    sed -i 's/缺少或不符的證據不通過/缺少或不符的證據也通過/' "${doc}"
    run _ci_gate_doc_contract "${doc}"
    assert_failure

    cp "${REPO_ROOT}/doc/structure.md" "${doc}"
    sed -i "/^## CI$/a verify-all 也間接使用 \`--privileged\`" "${doc}"
    run _ci_gate_doc_contract "${doc}"
    assert_failure
}

# Print the non-comment lines of job $1 (from `  <id>:` under `jobs:` up to
# the next job key).
_job_block() {
    awk -v id="$1" '
        /^jobs:$/ { injobs = 1; next }
        injobs && /^  [a-z-]+:$/ { inblock = ($0 == "  " id ":") }
        inblock && !/^ *#/ { print }
    ' "${CI_YML}"
}

# Print every job id declared under `jobs:`, one per line.
_job_ids() {
    awk '
        /^jobs:$/ { injobs = 1; next }
        injobs && /^  [a-z-]+:$/ { sub(/^  /, ""); sub(/:$/, ""); print }
    ' "${CI_YML}"
}

# Print every job id except the aggregator: the jobs that carry legs.
_needed_ids() {
    _job_ids | grep -v '^ci-passed$'
}

# Regex for a flow list line `<indent><key>: [...]` that contains item $3
# as a whole element. $1 = indent, $2 = key.
_flow_has() {
    printf '^%s%s: \\[(.*, )?%s(,|\\])' "$1" "$2" "$3"
}

# Print the items of the flow list line `<indent><key>: [a, b, ...]` of
# job $1, one per line, sorted. $2 = indent, $3 = key. Every matching line
# contributes, so a duplicated key shows up as extra items; no matching
# line prints nothing (which never equals a non-empty expected set).
_flow_items() {
    _job_block "$1" \
        | sed -nE "s/^$2$3: \\[(.*)\\]\$/\\1/p" \
        | tr ',' '\n' \
        | sed -E 's/^ +//; s/ +$//' \
        | sort
}

# Print every non-comment line INSIDE job $1 (indented deeper than the
# job id, so the `  gate:` id line itself never counts) that sets key $2,
# whether as a mapping key (`key:`) or as a sequence item (`- key:`).
_key_lines() {
    _job_block "$1" | grep -E "^ {4,}(- )?$2:"
}

# Print the value of every `- <key>:` sequence item of job $1 (the entries
# of the matrix `include:`), one per line, sorted. $2 = key.
_include_values() {
    _job_block "$1" \
        | sed -nE "s/^ +- $2: (.*)\$/\\1/p" \
        | sort
}

# Print one line per entry of the matrix `include:` of job $1, sorted: the
# entry's `key=value` pairs, sorted and joined by `,`. The include block is
# the lines indented deeper than `        include:` up to the first that
# is not (a `- key:` anywhere else in the job never counts); an entry is a
# `- key: value` line plus the deeper-indented `key: value` lines up to
# the next `- `. So the good entry `- gate: lint` / `tier: lint` prints
# `gate=lint,tier=lint`; one with no tier prints `gate=lint`, one with two
# `gate=lint,tier=a,tier=b`, one with a stray key
# `experimental=true,gate=lint,tier=lint`, and an extra entry naming no
# gate prints its own line (`experimental=true`) - none of which equals the
# expected entry set, and the line count IS the entry count.
_include_entries() {
    _job_block "$1" | awk '
        /^        include:$/ { inc = 1; next }
        inc && /^ *$/ { next }
        inc && !/^ {9}/ { inc = 0 }
        inc && /^ +- / { n++ }
        inc && n { sub(/^ +(- )?/, ""); sub(/: /, "="); print n "\t" $0 }
    ' \
        | sort -t "$(printf '\t')" -k1,1n -k2,2 \
        | awk -F '\t' '
            $1 != n { if (n) print out; n = $1; out = $2; next }
            { out = out "," $2 }
            END { if (n) print out }
        ' \
        | sort
}

# Print the expected set $@ one per line, sorted (the shape _flow_items,
# _include_values and _include_entries print, for assert_output).
_sorted_set() {
    printf '%s\n' "$@" | sort
}

# Print the pull_request trigger types, one per line, sorted.
_pull_request_types() {
    sed -nE '/^  pull_request:$/,/^  merge_group:$/ s/^    types: \[(.*)\]$/\1/p' "${CI_YML}" \
        | tr ',' '\n' \
        | sed -E 's/^ +//; s/ +$//' \
        | sort
}

# Print an event's branch filters as a sorted set, without YAML quotes.
_trigger_branches() {
    awk -v event="$1" '
        /^on:$/ { inon = 1; next }
        inon && /^[^ ]/ { exit }
        inon && /^  [a-z_]+:$/ { active = ($0 == "  " event ":") }
        active && /^    branches: / { print }
    ' "${CI_YML}" \
        | sed -nE 's/^    branches: \[(.*)\]$/\1/p' \
        | tr ',' '\n' \
        | tr -d "\"'" \
        | sed -E 's/^ +//; s/ +$//' \
        | sort
}

# --- required spec -----------------------------------------------------------

@test "this spec is a required unit spec of test.sh" {
    run bash -c 'source "$1" && _required_specs unit' _ "${REPO_ROOT}/script/test/test.sh"
    assert_success
    assert_line "unit/$(basename -- "${BATS_TEST_FILENAME}")"
}

@test "pull_request reruns CI when the PR body or labels change" {
    run _pull_request_types
    assert_output "$(_sorted_set opened synchronize reopened edited labeled unlabeled)"
}

@test "CI accepts milestone acceptance PR bases such as m3/5-acceptance and keeps pushes main-only" {
    run _trigger_branches push
    assert_success
    assert_output main

    run _trigger_branches pull_request
    assert_success
    assert_output "$(_sorted_set main 'm*/*-acceptance')"
    local _pattern _matches=0 _base=m3/5-acceptance
    for _pattern in "${lines[@]}"; do
        # These filters only use *, which excludes / in Actions patterns.
        _pattern="${_pattern//\*/[^\/]*}"
        if [[ "${_base}" =~ ^${_pattern}$ ]]; then
            _matches=$((_matches + 1))
        fi
    done
    assert_equal "${_matches}" 1
}

# --- merge_group event (issue #1145) -----------------------------------------

# Print the merge_group trigger types, one per line, sorted.
_merge_group_types() {
    sed -nE '/^  merge_group:$/,/^permissions:$/ s/^    types: \[(.*)\]$/\1/p' "${CI_YML}" \
        | tr ',' '\n' \
        | sed -E 's/^ +//; s/ +$//' \
        | sort
}

@test "merge_group (checks_requested, main only) triggers CI so the queue gets a ci-passed check (#1145)" {
    run grep -cE '^  merge_group:$' "${CI_YML}"
    assert_output 1
    run _merge_group_types
    assert_success
    assert_output checks_requested
    run _trigger_branches merge_group
    assert_success
    assert_output main
}

@test "a merge_group event takes the code path: the routing expression is true for any non-pull_request event (#1145)" {
    [[ "${CODE_EXPR}" == "(github.event_name != 'pull_request' || "* ]]
    run _job_block route
    assert_line --partial "EVENT: \${{ github.event_name }}/\${{ github.event.action }}"
}

@test "merge_group never cancels in progress and every PR-payload use is pull_request-guarded (#1145)" {
    run _job_block verify-all
    assert_line --partial "github.event_name == 'pull_request' && contains(github.event.pull_request.labels"
    run _job_block ci-passed
    assert_line "        if: github.event_name == 'pull_request'"
    assert_line "          VERIFY_REQUIRED: \${{ github.event_name == 'pull_request' && contains(github.event.pull_request.labels.*.name, 'milestone-gate') }}"
    assert_line "          WEIGHTS_REQUIRED: \${{ github.event_name == 'push' }}"
    run _job_block prior-run
    assert_line "    if: needs.route.outputs.code == 'false'"
}

@test "on a merge_group run ci-passed skips PR-only checks but a missing required job still fails (#1145)" {
    local _gate
    # merge_group: code path, no verify-all, no weights/seed, prior-run skipped.
    run _run_aggregator false skipped CODE_PATH=true PRIOR_RESULT=skipped WEIGHTS_REQUIRED=false \
        WEIGHTS_RESULT=skipped SEED_RESULT=skipped
    assert_success
    for _gate in BUILD GATE UNIT_SHARD UNIT_VERDICT SYSTEM_REAL EMAIL ATTRIBUTION REFS REVIEW_LOG; do
        run _run_aggregator false skipped WEIGHTS_REQUIRED=false "${_gate}_RESULT=skipped"
        assert_failure
    done
}

# --- code path vs meta path (issue #688) -------------------------------------

@test "run-name, concurrency and the route job share one routing expression" {
    run grep -cF "${CODE_EXPR}" "${CI_YML}"
    assert_output 3
    run grep -F "${CODE_EXPR}" "${CI_YML}"
    assert_line "run-name: \"\${{ ${CODE_EXPR} && 'CI code run' || 'CI meta run' }} · \${{ github.event_name == 'pull_request' && format('PR #{0} · {1}', github.event.pull_request.number, github.event.pull_request.title || '(untitled)') || format('{0} · {1}', github.ref_name || '(unknown ref)', github.sha || '(unknown SHA)') }}\""
    assert_line "  group: ci-\${{ github.ref }}-\${{ ${CODE_EXPR} && 'code' || 'meta' }}"
    assert_line "          CODE_PATH: \${{ ${CODE_EXPR} && 'true' || 'false' }}"
    run _job_block route
    assert_line --partial "CODE_PATH: \${{ ${CODE_EXPR}"
    assert_line "      code: \${{ steps.path.outputs.code }}"
    assert_line --partial "echo \"code=\${CODE_PATH}\" >> \"\${GITHUB_OUTPUT}\""
}

@test "only pull_request runs cancel in progress, so a main push is never cancelled" {
    run sed -n '/^concurrency:$/,/^jobs:$/p' "${CI_YML}"
    assert_line "  cancel-in-progress: \${{ github.event_name == 'pull_request' }}"
    refute_line '  cancel-in-progress: true'
}

@test "the code tiers run only on the code path" {
    local _job
    for _job in build-image test-system-real; do
        run _job_block "${_job}"
        assert_line '    needs: route'
        assert_line "    if: needs.route.outputs.code == 'true'"
    done
    run _job_block gate
    assert_line '    needs: build-image'
    run _job_block verify-all
    assert_line '    needs: [route, build-image, gate, test-unit-verdict, test-system-real]'
}

@test "the meta path requires a green code run of the same head sha (fail closed)" {
    run _job_block prior-run
    assert_success
    assert_line '    name: prior-run'
    assert_line '    needs: route'
    assert_line "    if: needs.route.outputs.code == 'false'"
    assert_line '      actions: read'
    assert_line '      pull-requests: read'
    assert_line '          persist-credentials: false'
    assert_line --regexp '^ +source lib/ci_prior_run\.sh$'
    assert_line "          PR_HEAD: \${{ github.event.pull_request.head.sha }}"
    assert_line "          RUN_ID: \${{ github.run_id }}"
    assert_output --partial "actions/workflows/ci.yml/runs?head_sha=\${PR_HEAD}&event=pull_request"
    assert_output --partial '.display_title'
    assert_output --partial '.pull_requests[].number'
    # #872: a code run still going is waited for (380 x 30 s, past
    # verify-all's 180 min), then judged; the job's own bound is above it.
    assert_line --partial "id=\"\$(ci_prior_run_await 380 30 \"\${RUN_ID}\" \"\${PR_NUMBER}\" -- _runs)\" || exit 1"
    assert_line '    timeout-minutes: 200'
    assert_output --partial "actions/runs/\${id}/jobs?filter=latest"
    assert_line --regexp '^ +ci_prior_run_evaluate "\$\{verify\}" < "\$\{jobs\}"$'
    # verify-all is required from the LIVE labels, not the event payload.
    assert_output --partial "repos/\${REPO}/pulls/\${PR_NUMBER}"
    assert_output --partial 'milestone-gate'
    refute_output --partial 'github.event.pull_request.labels'
}

@test "the code run names its run exactly as ci_prior_run_select looks for it" {
    run bash -c 'source "$1" && printf "%s\n%s\n" "${CI_PRIOR_RUN_CODE_TITLE}" "${CI_PRIOR_RUN_META_TITLE}"' _ "${LIB_DIR}/ci_prior_run.sh"
    assert_success
    assert_equal "${lines[0]}" 'CI code run'
    assert_equal "${lines[1]}" 'CI meta run'
}

# Print the check name of every leg of job $1, expanded over its matrix.
_leg_names() {
    local _template _runner _gate _expanded
    _template="$(_job_block "$1" | sed -nE 's/^    name: (.*)$/\1/p')"
    while IFS= read -r _runner; do
        if [[ "$1" == gate ]]; then
            while IFS= read -r _gate; do
                _expanded="${_template//\$\{\{ matrix.gate \}\}/${_gate}}"
                printf '%s\n' "${_expanded//\$\{\{ matrix.runner \}\}/${_runner}}"
            done < <(_flow_items gate '        ' gate)
        elif [[ "$1" == unit-shard ]]; then
            local _shard _shards
            _shards="$(_flow_items unit-shard '        ' shards)"
            while IFS= read -r _shard; do
                _expanded="${_template//\$\{\{ matrix.shard \}\}/${_shard}}"
                _expanded="${_expanded//\$\{\{ matrix.shards \}\}/${_shards}}"
                printf '%s\n' "${_expanded//\$\{\{ matrix.runner \}\}/${_runner}}"
            done < <(_flow_items unit-shard '        ' shard)
        else
            printf '%s\n' "${_template//\$\{\{ matrix.runner \}\}/${_runner}}"
        fi
    done < <(_flow_items "$1" '        ' runner)
}

@test "the legs ci_prior_run_evaluate expects are exactly the legs ci.yml runs" {
    local _expected
    _expected="$({ for _job in build-image gate unit-shard test-system-real; do _leg_names "${_job}"; done
        echo test-unit-verdict; } | sort)"
    run bash -c 'source "$1" && ci_prior_run_expected_jobs false | sort' _ "${LIB_DIR}/ci_prior_run.sh"
    assert_success
    assert_output "${_expected}"
    _expected="$({ for _job in build-image gate unit-shard test-system-real verify-all; do _leg_names "${_job}"; done
        echo test-unit-verdict; } | sort)"
    run bash -c 'source "$1" && ci_prior_run_expected_jobs true | sort' _ "${LIB_DIR}/ci_prior_run.sh"
    assert_success
    assert_output "${_expected}"
}

@test "ci-passed re-checks the live PR body before aggregating" {
    run _job_block ci-passed
    assert_line '      pull-requests: read'
    assert_line '          persist-credentials: false'
    assert_line "        if: github.event_name == 'pull_request'"
    assert_output --partial "gh api \"repos/\${REPO}/pulls/\${PR_NUMBER}\" --jq '.body // \"\"'"
    assert_line --regexp '^ +commit_attribution_check_pr_body pull_request "\$\{body\}"$'
}

# --- every leg-carrying job runs on both runners -----------------------------

@test "ci.yml declares exactly the expected jobs" {
    run _job_ids
    assert_success
    assert_line "route"
    assert_line "prior-run"
    assert_line "build-image"
    assert_line "gate"
    assert_line "test-system-real"
    assert_line "commit-email"
    assert_line "commit-attribution"
    assert_line "commit-refs"
    assert_line "review-log"
    assert_line "verify-all"
    assert_line "shard-weights"
    assert_line "image-seed"
    assert_line "unit-shard"
    assert_line "test-unit-verdict"
    assert_line "ci-passed"
    assert_equal "${#lines[@]}" 15
}

@test "bats gates upload a junit report and a main push stores the merged shard weights (#827)" {
    run _job_block gate
    assert_success
    assert_line '          WORKTOOL_TEST_REPORT_DIR: .agents/state/test-report'
    assert_line "          name: test-report-\${{ matrix.gate }}-\${{ matrix.runner }}"
    assert_line '          path: .agents/state/test-report'
    assert_line '          if-no-files-found: error'
    assert_line "        if: always()"
    # Every tier of a leg runs as its own `just test <tier>`, in order, and
    # the leg fails at the first failing tier (issue #841).
    assert_line "          TIERS: \${{ matrix.tier }}"
    assert_line "        run: for tier in \${TIERS}; do just test \"\${tier}\" || exit 1; done"

    run _job_block shard-weights
    assert_success
    assert_line "    if: github.event_name == 'push' && needs.route.outputs.code == 'true'"
    assert_line --regexp "$(_flow_has '    ' needs gate)"
    assert_line --regexp "$(_flow_has '    ' needs unit-shard)"
    assert_line '          pattern: test-report-*'
    assert_line --partial "shard_weights_merge \"\${RUNNER_TEMP}/reports\" unit matrix > .agents/state/shard-weights.tsv || exit 1"
    assert_line '        uses: actions/cache/save@v4'
    assert_line "          key: shard-weights-\${{ github.run_id }}-\${{ github.run_attempt }}"
    run _job_block ci-passed
    assert_success
    assert_line "          WEIGHTS_REQUIRED: \${{ github.event_name == 'push' }}"
}

@test "the unit tier runs as weighted shards and a union verdict applies the whole-tier rules (#831)" {
    local _i _items=()
    for ((_i = 1; _i <= UNIT_SHARDS; _i++)); do _items+=("${_i}"); done
    # One shard count: the shard dimension, the shards value and the verdict.
    run _flow_items unit-shard '        ' shard
    assert_output "$(_sorted_set "${_items[@]}")"
    run _flow_items unit-shard '        ' shards
    assert_output "${UNIT_SHARDS}"
    run _job_block unit-shard
    assert_success
    assert_line "    name: test-unit \${{ matrix.shard }}/\${{ matrix.shards }} (\${{ matrix.runner }})"
    assert_line '    needs: build-image'
    assert_line "          name: ${ARTIFACT}"
    assert_line "        run: just test unit --shard \${{ matrix.shard }}/\${{ matrix.shards }}"
    assert_line '          WORKTOOL_SHARD_WEIGHTS: .agents/state/shard-weights.tsv'
    assert_line '          WORKTOOL_TEST_REPORT_DIR: .agents/state/test-report'
    assert_line "          name: test-report-unit-\${{ matrix.shard }}-\${{ matrix.runner }}"
    assert_line '          if-no-files-found: error'
    # The weights are read once per arch, in build-image, and travel with
    # the image artifact, so every shard of an arch uses the same file.
    run _job_block build-image
    assert_success
    assert_line '        uses: actions/cache/restore@v4'
    assert_line '          restore-keys: shard-weights-'
    assert_line '            /tmp/shard-weights.tsv'
    run _job_block test-unit-verdict
    assert_success
    assert_line --regexp "$(_flow_has '    ' needs unit-shard)"
    assert_line "      UNIT_SHARDS: ${UNIT_SHARDS}"
    # By name, waited for, not by pattern (#890): a pattern download takes
    # only what the listing holds at that moment.
    refute_line --partial 'pattern: test-report-unit-'
    refute_line --partial 'uses: actions/download-artifact'
    assert_line '      actions: read'
    assert_line --partial "test_shard_records_await 12 10 unit \"\${UNIT_SHARDS}\" ubuntu-latest ubuntu-24.04-arm -- listing"
    assert_line --partial "repos/\${REPO}/actions/artifacts/\${id}/zip"
    assert_line --partial "unzip -q -d \"\${RUNNER_TEMP}/shards/\${name}\""
    assert_line --partial "test_shard_verdict \"\${RUNNER_TEMP}/shards\" unit \"\${UNIT_SHARDS}\" \"\${list}\" \"\${required}\" ubuntu-latest ubuntu-24.04-arm"
    # Both are legs: ci-passed requires them on the code path.
    run _job_block ci-passed
    assert_line --regexp "$(_flow_has '    ' needs unit-shard)"
    assert_line --regexp "$(_flow_has '    ' needs test-unit-verdict)"
}

# ADR 0012 cites the next two case names verbatim as guards; keep them.
# LEG_JOBS also covers verify-all, so both cases guard it too.
@test "build-image, gate and test-system-real run on the matrix runner" {
    local _job
    for _job in "${LEG_JOBS[@]}"; do
        run _job_block "${_job}"
        assert_success
        assert_line --regexp '^    runs-on: \$\{\{ matrix\.runner \}\}$'
        refute_line --regexp '^    runs-on: ubuntu-'
    done
}

@test "build-image, gate and test-system-real name both runners in their runner dimension" {
    local _job _runner
    for _job in "${LEG_JOBS[@]}"; do
        run _job_block "${_job}"
        assert_success
        assert_line --regexp '^        runner: \['
        for _runner in "${RUNNERS[@]}"; do
            assert_line --regexp "$(_flow_has '        ' runner "${_runner}")"
        done
    done
}

@test "the runner dimension of every leg-carrying job is EXACTLY the two runners (a third turns red)" {
    local _job
    for _job in "${LEG_JOBS[@]}"; do
        # The flow list, as a sorted set: nothing extra, nothing missing.
        run _flow_items "${_job}" '        ' runner
        assert_output "$(_sorted_set "${RUNNERS[@]}")"
        # And that flow list is the ONLY place the job sets `runner`: no
        # second list and no `- runner:` include entry adding a leg.
        run _key_lines "${_job}" runner
        assert_success
        assert_equal "${#lines[@]}" 1
        assert_line --regexp '^        runner: \['
    done
}

@test "gate runs every one of the three gate legs on the runner dimension" {
    local _gate
    run _job_block gate
    assert_success
    assert_line --regexp '^        gate: \['
    for _gate in "${GATES[@]}"; do
        assert_line --regexp "$(_flow_has '        ' gate "${_gate}")"
    done
    assert_line --regexp '^    name: .*\$\{\{ matrix\.gate \}\}.*\$\{\{ matrix\.runner \}\}'
}

@test "the gate dimension is EXACTLY the three gate legs (a fourth turns red)" {
    # The flow list, as a sorted set: nothing extra, nothing missing.
    run _flow_items gate '        ' gate
    assert_output "$(_sorted_set "${GATES[@]}")"
    # `gate` is set by exactly the flow list plus one include entry per
    # gate: a second list or a stray include entry is one line too many.
    run _key_lines gate gate
    assert_success
    assert_equal "${#lines[@]}" $(( 1 + ${#GATES[@]} ))
}

@test "gate's matrix include maps EXACTLY the three gate legs to their tiers and adds no runner" {
    # One `- gate: <name>` include entry per gate, no more, no less.
    run _include_values gate gate
    assert_output "$(_sorted_set "${GATES[@]}")"
    # Every include entry carries its tier (the `just test <tier>` it runs),
    # and no include entry names a runner (that would add a third leg).
    run _job_block gate
    assert_success
    refute_line --regexp '^ +- runner:'
    run _key_lines gate tier
    assert_success
    assert_equal "${#lines[@]}" "${#GATES[@]}"
}

@test "the include is EXACTLY three entries, each EXACTLY one gate plus its tiers (an extra entry, key or tier turns red)" {
    local _pair _entries=()
    for _pair in "${TIERS[@]}"; do
        _entries+=("gate=${_pair%%=*},tier=${_pair#*=}")
    done
    # Every include entry, key by key, as a sorted set: the set-of-gates
    # and count-of-tiers checks above cannot tell `lint: unit` from
    # `lint: lint`, nor one entry missing its tier while another has two,
    # nor see an entry that names no gate at all (`- experimental: true`)
    # or a stray key riding along inside a gate's entry.
    run _include_entries gate
    assert_output "$(_sorted_set "${_entries[@]}")"
    assert_equal "${#lines[@]}" "${#GATES[@]}"
}

@test "job names carry the runner so a check reads '<gate> (<runner>)'" {
    local _job
    for _job in "${LEG_JOBS[@]}"; do
        run _job_block "${_job}"
        assert_success
        assert_line --regexp '^    name: .*\(\$\{\{ matrix\.runner \}\}\)$'
    done
}

# --- the prebuilt test image artifact is per-arch ----------------------------

@test "build-image uploads the test image under an arch-specific artifact name" {
    run _job_block build-image
    assert_success
    assert_line --partial 'uses: actions/upload-artifact@'
    assert_line "          name: ${ARTIFACT}"
}

@test "gate downloads the same arch-specific artifact it runs on" {
    run _job_block gate
    assert_success
    assert_line --partial 'uses: actions/download-artifact@'
    assert_line "          name: ${ARTIFACT}"
}

@test "every test-image artifact name carries the runner (no cross-arch collision)" {
    local _line
    run grep -E '^ +name: worktool-test-image' "${CI_YML}"
    assert_success
    assert_equal "${#lines[@]}" 4
    for _line in "${lines[@]}"; do
        assert_equal "${_line}" "          name: ${ARTIFACT}"
    done
}

# --- ci-passed depends on every leg ------------------------------------------

@test "ci-passed needs every other job and runs even when one failed" {
    local _job
    run _job_block ci-passed
    assert_success
    assert_line '    if: always()'
    while IFS= read -r _job; do
        assert_line --regexp "$(_flow_has '    ' needs "${_job}")"
    done < <(_needed_ids)
}

@test "ci-passed verifies every needed job's result is success" {
    local _job _n
    _n="$(_needed_ids | wc -l)"
    run _job_block ci-passed
    assert_success
    while IFS= read -r _job; do
        assert_line --regexp "needs\.${_job}\.result"
    done < <(_needed_ids)
    # One success check per dependency; the verify-all check is conditional.
    run grep -cE '^ +\[ "\$\{[A-Z_]+\}" = "success" \] \|\| exit 1$' "${CI_YML}"
    assert_output "${_n}"
}

@test "system-real and ghostty images come from a buildx gha cache that only a main push writes (#829)" {
    local _job _image
    for _job in test-system-real:system-real gate:ghostty; do
        _image="${_job#*:}"
        run _job_block "${_job%%:*}"
        assert_success
        assert_line '        uses: docker/setup-buildx-action@v3'
        assert_line '        uses: docker/build-push-action@v6'
        assert_line "          file: dockerfile/Dockerfile.${_image}"
        assert_line "          tags: worktool-${_image}:local"
        assert_line '          load: true'
        assert_line "          cache-from: type=gha,scope=${_image}-\${{ matrix.runner }}"
        assert_line "          cache-to: \${{ github.event_name == 'push' && format('type=gha,mode=max,scope=${_image}-{0}', matrix.runner) || '' }}"
    done
    run _job_block test-system-real
    assert_line '          SYSTEM_REAL_IMAGE_PREBUILT: "1"'
    run _job_block gate
    assert_line "        if: matrix.tier == 'integration'"
    assert_line "          GHOSTTY_IMAGE_PREBUILT: \${{ matrix.tier == 'integration' && '1' || '' }}"
}

# issue #843: on 2026-11-10 the amd64 runners got ~130 kB/s from
# archive.ubuntu.com (arm: 21 MB/s from ports.ubuntu.com), so the box's
# first launch hit its 900 s budget. The amd64 legs take every Ubuntu
# package from the Azure mirror GitHub's own ubuntu runners use; the arm
# legs are untouched (empty = no change).
@test "the amd64 legs take Ubuntu packages from the runner-local mirror, the arm legs keep the default (#843)" {
    local _job
    for _job in gate test-system-real image-seed; do
        run _job_block "${_job}"
        assert_success
        # Job level, so the image build and the gate step read one value.
        assert_line '    env:'
        assert_line "      WORKTOOL_APT_MIRROR: \${{ matrix.runner == 'ubuntu-latest' && 'http://azure.archive.ubuntu.com/ubuntu/' || '' }}"
        assert_line "            APT_MIRROR=\${{ env.WORKTOOL_APT_MIRROR }}"
    done
}

# issue #892: a cold apt RUN layer (a Dockerfile or apt-mirror.sh changed)
# took 21 min at ~100 kB/s on the amd64 mirror (run 42819549766). Every
# Ubuntu image build reaches the local package proxy through the predefined
# http_proxy build arg (outside the layer cache key, not in the image), and
# a main push refreshes the package set the proxy serves.
@test "every Ubuntu image build goes through the image package proxy, and a main push refreshes its packages (#892)" {
    local _job _n
    for _job in gate test-system-real image-seed; do
        run _job_block "${_job}"
        assert_success
        assert_line '          driver-opts: network=host'
        assert_line "          path: \${{ runner.temp }}/apt-image/*.deb"
        assert_line "          key: apt-image-\${{ matrix.runner }}-none"
        assert_line "          restore-keys: apt-image-\${{ matrix.runner }}-"
        assert_line --partial "script/test/apt-seed.sh start --seed \"\${RUNNER_TEMP}/apt-image\""
        assert_line "            http_proxy=\${{ steps.seed.outputs.url }}"
        assert_line --partial 'script/test/apt-seed.sh stop --log'
        # Exactly one proxy arg per build of the job.
        _n="$(grep -c '        uses: docker/build-push-action@v6' <<<"${output}")"
        run grep -c '            http_proxy=' <<<"${output}"
        assert_output "${_n}"
    done
    # The PR-path builds only read the package set.
    for _job in gate test-system-real; do
        run _job_block "${_job}"
        refute_output --partial '--record'
        refute_output --partial 'apt-image-new'
        refute_line --regexp 'key: apt-image-.*steps\.'
    done
    run _job_block image-seed
    assert_line "    if: github.event_name == 'push' && needs.route.outputs.code == 'true'"
    assert_line '    needs: route'
    assert_line "          file: dockerfile/Dockerfile.system-real"
    assert_line "          file: dockerfile/Dockerfile.ghostty"
    run grep -c '          no-cache: true' <<<"${output}"
    assert_output 2
    run _job_block image-seed
    refute_output --partial 'cache-to'
    refute_output --partial 'cache-from'
    refute_output --partial 'load: true'
    assert_line --partial "--record \"\${RUNNER_TEMP}/apt-image-new\""
    assert_line --partial "kc=\"\$(apt_cache_key \"\${RUNNER_TEMP}/apt-image\")\""
    assert_line "          key: apt-image-\${{ matrix.runner }}-\${{ steps.debs.outputs.key }}"
    # ci-passed requires it on a main push.
    run _job_block ci-passed
    assert_line --regexp "$(_flow_has '    ' needs image-seed)"
    assert_line "          SEED_RESULT: \${{ needs.image-seed.result }}"
}

@test "bats gates run 8 parallel jobs in CI, the measured knee on the 4-vCPU runners (#689)" {
    run _job_block gate
    assert_success
    assert_line '          WORKTOOL_TEST_JOBS: "8"'
    run _job_block unit-shard
    assert_success
    assert_line '          WORKTOOL_TEST_JOBS: "8"'
}

# --- --privileged stays with test-system-real --------------------------------

@test "--privileged is named by the test-system-real job only" {
    local _job
    for _job in route prior-run build-image gate verify-all commit-email commit-attribution commit-refs review-log ci-passed; do
        run _job_block "${_job}"
        refute_output --partial '--privileged'
    done
    run _job_block test-system-real
    assert_output --partial '--privileged'
}

# --- commit-email: author and committer email are noreply (#234) -------------

@test "commit-email checks out the full history without persisted credentials" {
    run _job_block commit-email
    assert_success
    assert_line '    name: commit-email'
    assert_line --partial 'uses: actions/checkout@'
    assert_line '          fetch-depth: 0'
    assert_line '          persist-credentials: false'
}

@test "commit-email delegates the rule to lib/commit_email.sh (not re-implemented in YAML)" {
    run _job_block commit-email
    assert_success
    assert_line --regexp '^ +source lib/commit_email\.sh$'
    assert_line --partial "commit_email_range \"\${EVENT}\" \"\${PR_BASE}\" \"\${PR_HEAD}\" \"\${PUSH_BEFORE}\" \"\${PUSH_AFTER}\" \"\${DEFAULT_REF}\")\" || exit 1"
    # One revision per line, each its own git log argument (a new ref is
    # `<after>` plus `^<default ref>`, not a single string).
    assert_line --regexp '^ +mapfile -t revs <<< "\$\{range\}"$'
    assert_line --partial "git log --format=\"\$(commit_email_log_format)\" \"\${revs[@]}\" -- "
    refute_output --partial "\"\${range}\" >"
    refute_output --partial '--date='
    refute_output --partial 'cutoff'
    assert_line --regexp '^ +commit_email_evaluate < '
    refute_output --partial 'users.noreply.github.com'
}

@test "commit-email feeds the PR and push event data to the range" {
    run _job_block commit-email
    assert_success
    assert_line "          EVENT: \${{ github.event_name }}"
    assert_line "          PR_BASE: \${{ github.event.pull_request.base.sha }}"
    assert_line "          PR_HEAD: \${{ github.event.pull_request.head.sha }}"
    assert_line "          PUSH_BEFORE: \${{ github.event.before }}"
    assert_line "          PUSH_AFTER: \${{ github.event.after }}"
    assert_line "          DEFAULT_REF: refs/remotes/origin/\${{ github.event.repository.default_branch }}"
}

@test "commit-email gives the check a read-only token for the noreply ID lookup (#515)" {
    run _job_block commit-email
    assert_success
    assert_line '    permissions:'
    assert_line '      contents: read'
    assert_line "          GH_TOKEN: \${{ github.token }}"
    assert_line '          persist-credentials: false'
    refute_output --partial 'write'
}

# --- commit-attribution: commit messages and PR body (#271) -----------------

@test "commit-attribution checks full history without persisted credentials" {
    run _job_block commit-attribution
    assert_success
    assert_line '    name: commit-attribution'
    assert_line --partial 'uses: actions/checkout@'
    assert_line '          fetch-depth: 0'
    assert_line '          persist-credentials: false'
}

@test "commit-attribution delegates range, commit, and PR body checks to its library" {
    run _job_block commit-attribution
    assert_success
    assert_line --regexp '^ +source lib/commit_attribution\.sh$'
    assert_line --partial "commit_attribution_range \"\${EVENT}\" \"\${PR_BASE}\" \"\${PR_HEAD}\" \"\${PUSH_BEFORE}\" \"\${PUSH_AFTER}\" \"\${DEFAULT_REF}\")\" || exit 1"
    assert_line --regexp '^ +mapfile -t revs <<< "\$\{range\}"$'
    assert_line --regexp '^ +commit_attribution_check_commits '
    assert_line "          PR_BODY: \${{ github.event.pull_request.body }}"
    assert_line --regexp '^ +commit_attribution_check_pr_body "\$\{EVENT\}" "\$\{PR_BODY\}"$'
    refute_output --partial 'Co-Authored-By:'
    refute_output --partial 'Claude-Session:'
}

@test "commit-refs checks new commits and is required by ci-passed (#312)" {
    run _job_block commit-refs
    assert_success
    assert_output --partial 'fetch-depth: 0'
    assert_output --partial 'persist-credentials: false'
    assert_output --partial 'source lib/commit_refs.sh'
    assert_output --partial "commit_refs_range \"\${EVENT}\" \"\${PR_BASE}\" \"\${PR_HEAD}\" \"\${PUSH_BEFORE}\" \"\${PUSH_AFTER}\" \"\${DEFAULT_REF}\""
    assert_output --partial "commit_refs_check_commits . \"\${revs[@]}\""
    assert_output --partial "EVENT: \${{ github.event_name }}"
    assert_output --partial "PR_BASE: \${{ github.event.pull_request.base.sha }}"
    assert_output --partial "PR_HEAD: \${{ github.event.pull_request.head.sha }}"
    assert_output --partial "PUSH_BEFORE: \${{ github.event.before }}"
    assert_output --partial "PUSH_AFTER: \${{ github.event.after }}"
    assert_output --partial "DEFAULT_REF: refs/remotes/origin/\${{ github.event.repository.default_branch }}"
    run _job_block ci-passed
    assert_output --partial 'commit-refs,'
    assert_output --partial "REFS_RESULT: \${{ needs.commit-refs.result }}"
    assert_output --partial "[ \"\${REFS_RESULT}\" = \"success\" ] || exit 1"
}

@test "milestone-gate PRs require native acceptance with read-only evidence access" {
    run _job_block verify-all
    assert_success
    assert_line "    if: needs.route.outputs.code == 'true' && github.event_name == 'pull_request' && contains(github.event.pull_request.labels.*.name, 'milestone-gate')"
    assert_line '    needs: [route, build-image, gate, test-unit-verdict, test-system-real]'
    assert_line --partial 'uses: actions/checkout@'
    assert_line --partial 'uses: actions/download-artifact@'
    assert_line "          name: ${ARTIFACT}"
    assert_line '        run: docker load -i /tmp/worktool-test.tar'
    assert_line '          TEST_IMAGE_PREBUILT: "1"'
    assert_line "          GH_TOKEN: \${{ github.token }}"
    assert_line '      pull-requests: read'
    assert_line '      checks: read'
    assert_line '      issues: read'
    assert_line '      actions: read'
    refute_output --partial '--allow-real-box'
}

@test "verify-all passes its run, PR head and repository into the acceptance container" {
    run _job_block verify-all
    assert_success
    assert_line '          fetch-depth: 0'
    assert_line "          WORKTOOL_VERIFY_GATE_RUN: \${{ github.run_id }}"
    assert_line "          WORKTOOL_VERIFY_GATE_SHA: \${{ github.event.pull_request.head.sha }}"
    assert_line "          WORKTOOL_VERIFY_GATE_REPO: \${{ github.repository }}"
    # The container command is the repo entry local runs use too (#1097);
    # verify_all_entry_spec.bats locks what it forwards.
    assert_line '        run: just test verify-all'
    refute_output --partial 'docker run'
}

# Execute the checked-in aggregator shell with resolved Actions inputs.
# Only the "Verify every leg succeeded" step (the last step of the job);
# a code-path run by default. $1 = VERIFY_REQUIRED, $2 = VERIFY_RESULT,
# the rest are VAR=value overrides.
_run_aggregator() {
    local _script _required="$1" _result="$2"
    shift 2
    _script="$(_job_block ci-passed | awk '
        /^      - name: / { script = 0; step = ($0 == "      - name: Verify every leg succeeded") }
        step && /^        run: \|$/ { script = 1; next }
        script { print substr($0, 11) }
    ')"
    [[ -n "${_script}" ]] || return 99
    env ROUTE_RESULT=success CODE_PATH=true PRIOR_RESULT=skipped \
        BUILD_RESULT=success GATE_RESULT=success SYSTEM_REAL_RESULT=success \
        UNIT_SHARD_RESULT=success UNIT_VERDICT_RESULT=success \
        EMAIL_RESULT=success ATTRIBUTION_RESULT=success REFS_RESULT=success REVIEW_LOG_RESULT=success \
        "VERIFY_REQUIRED=${_required}" "VERIFY_RESULT=${_result}" "$@" \
        bash -eo pipefail -c "${_script}"
}

@test "on the meta path ci-passed needs the prior-run proof instead of the skipped code tiers" {
    local _result _gate
    # Meta path: code tiers skipped, a green prior code run stands in.
    run _run_aggregator true skipped CODE_PATH=false PRIOR_RESULT=success \
        BUILD_RESULT=skipped GATE_RESULT=skipped SYSTEM_REAL_RESULT=skipped
    assert_success
    for _result in failure skipped cancelled ''; do
        run _run_aggregator false skipped CODE_PATH=false "PRIOR_RESULT=${_result}" \
            BUILD_RESULT=skipped GATE_RESULT=skipped SYSTEM_REAL_RESULT=skipped
        assert_failure
    done
    # Policy jobs are never waived on the meta path.
    for _gate in EMAIL ATTRIBUTION REFS REVIEW_LOG; do
        run _run_aggregator false skipped CODE_PATH=false PRIOR_RESULT=success \
            BUILD_RESULT=skipped GATE_RESULT=skipped SYSTEM_REAL_RESULT=skipped "${_gate}_RESULT=failure"
        assert_failure
    done
    # Code path: a green prior-run never replaces a skipped code tier.
    for _gate in BUILD GATE SYSTEM_REAL UNIT_SHARD UNIT_VERDICT; do
        run _run_aggregator false skipped PRIOR_RESULT=success "${_gate}_RESULT=skipped"
        assert_failure
    done
    # The route job itself, and an unknown path, fail closed.
    for _result in failure skipped cancelled; do
        run _run_aggregator false skipped "ROUTE_RESULT=${_result}"
        assert_failure
    done
    for _result in '' maybe TRUE; do
        run _run_aggregator false skipped "CODE_PATH=${_result}" PRIOR_RESULT=success
        assert_failure
    done
    run _job_block ci-passed
    assert_line "          CODE_PATH: \${{ needs.route.outputs.code }}"
    assert_line "          PRIOR_RESULT: \${{ needs.prior-run.result }}"
}

@test "ci-passed requires verify success only for milestone-gate PRs and never waives other gates" {
    local _required _result _gate
    run _run_aggregator false skipped
    assert_success
    for _required in true false; do
        for _result in success failure skipped cancelled ''; do
            run _run_aggregator "${_required}" "${_result}"
            if [[ "${_required}" == true && "${_result}" != success ]]; then
                assert_failure
            else
                assert_success
            fi
        done
    done
    for _gate in ROUTE BUILD GATE UNIT_SHARD UNIT_VERDICT SYSTEM_REAL EMAIL ATTRIBUTION REFS REVIEW_LOG; do
        run _run_aggregator false skipped "${_gate}_RESULT=failure"
        assert_failure
    done
    run _job_block ci-passed
    assert_line "          VERIFY_REQUIRED: \${{ github.event_name == 'pull_request' && contains(github.event.pull_request.labels.*.name, 'milestone-gate') }}"
    assert_line "          VERIFY_RESULT: \${{ needs.verify-all.result }}"
}

@test "verify-all checks the real acceptance environment before handing off acceptance" {
    run _job_block verify-all
    assert_success
    assert_output --partial 'run: just test verify-env'
    assert_output --partial 'uses: extractions/setup-just@'
}

@test "review-log CI rejects new review files and blocks ci-passed (#675)" {
    local repo="$BATS_TEST_TMPDIR/review-repo" base head script
    run _job_block review-log
    assert_success
    assert_output --partial 'fetch-depth: 0'
    assert_output --partial 'persist-credentials: false'
    assert_output --partial "EVENT: \${{ github.event_name }}"
    assert_output --partial "PR_BASE: \${{ github.event.pull_request.base.sha }}"
    assert_output --partial "PR_HEAD: \${{ github.event.pull_request.head.sha }}"
    assert_output --partial "PUSH_BEFORE: \${{ github.event.before }}"
    assert_output --partial "PUSH_AFTER: \${{ github.event.after }}"
    assert_output --partial "DEFAULT_REF: refs/remotes/origin/\${{ github.event.repository.default_branch }}"
    script="$(_job_block review-log | awk '
        /^        run: \|$/ { script = 1; next }
        script { print substr($0, 11) }
    ')"
    mkdir -p "$repo/lib" "$repo/doc/evidence"
    cp "$LIB_DIR"/{log,commit_email,review_log}.sh "$repo/lib/"
    git init -q "$repo"
    git -C "$repo" config user.name 'Test User'
    git -C "$repo" config user.email '12345+test@users.noreply.github.com'
    git -C "$repo" add .
    git -C "$repo" commit -q -m base
    base="$(git -C "$repo" rev-parse HEAD)"
    printf 'notes\n' > "$repo/doc/evidence/675-review-round-1.md"
    git -C "$repo" add .
    git -C "$repo" commit -q -m review
    head="$(git -C "$repo" rev-parse HEAD)"
    cd "$repo"
    run env EVENT=pull_request PR_BASE="$base" PR_HEAD="$head" PUSH_BEFORE='' \
        PUSH_AFTER='' DEFAULT_REF=refs/remotes/origin/main bash -euo pipefail -c "$script"
    assert_failure 1
    assert_output --partial '675-review-round-1.md'
    assert_output --partial 'PR comment'
    run _job_block ci-passed
    assert_output --partial 'needs.review-log.result'
    run _run_aggregator false skipped REVIEW_LOG_RESULT=failure
    assert_failure
    run _run_aggregator false skipped REVIEW_LOG_RESULT=skipped
    assert_failure
}

# --- the box's downloaded packages persist between runs (issue #847) ---------

@test "test-system-real restores the box's packages, mounts them for the gate, and only a main push prunes and saves them (#847)" {
    run _job_block test-system-real
    assert_success
    assert_line '      - name: Restore box packages'
    assert_line '        uses: actions/cache/restore@v4'
    assert_line "          key: apt-box-\${{ matrix.runner }}-none"
    assert_line "          restore-keys: apt-box-\${{ matrix.runner }}-"
    assert_line "          WORKTOOL_APT_CACHE_DIR: \${{ runner.temp }}/apt-box"
    assert_line '      - name: Prune and key box packages'
    assert_line "        if: github.event_name == 'push' && !cancelled()"
    assert_line --partial "apt_cache_prune \"\${RUNNER_TEMP}/apt-box\""
    assert_line '        uses: actions/cache/save@v4'
    assert_line "          key: apt-box-\${{ matrix.runner }}-\${{ steps.debs.outputs.key }}"
    # Restore and save name the same path, or the save is a new cache version.
    run grep -c "          path: \${{ runner.temp }}/apt-box/\*\.deb\$" <<<"$(_job_block test-system-real)"
    assert_output 2
    # Order: restore -> gate -> prune/key -> save.
    local _r _g _p _s
    _r="$(_job_block test-system-real | grep -n 'name: Restore box packages' | cut -d: -f1)"
    _g="$(_job_block test-system-real | grep -n 'run: just test system-real' | cut -d: -f1)"
    _p="$(_job_block test-system-real | grep -n 'name: Prune and key box packages' | cut -d: -f1)"
    _s="$(_job_block test-system-real | grep -n 'uses: actions/cache/save@v4' | cut -d: -f1)"
    assert [ "${_r}" -lt "${_g}" ]
    assert [ "${_g}" -lt "${_p}" ]
    assert [ "${_p}" -lt "${_s}" ]
}

# --- milestone approval gate inside ci-passed (issue #1148) -------------------

# Print the lines of the named step of ci-passed (comment lines dropped).
_ci_passed_step() {
    _job_block ci-passed | awk -v n="      - name: $1" '
        /^      - name: / { on = ($0 == n) }
        on { print }
    '
}

@test "ci-passed has a milestone approval gate step on every event (#1148)" {
    run _ci_passed_step 'Milestone approval gate'
    assert_success
    assert_output --partial 'approval_gate_run'
    # Not guarded by `if:`: the step decides per event itself (PR, merge_group, other).
    refute_line --regexp '^        if:'
}

@test "the gate rule comes from a trusted default-branch checkout, never the PR's lib (#1148)" {
    run _ci_passed_step 'Checkout the default branch (trusted approval rule)'
    assert_success
    assert_line --partial "ref: \${{ github.event.repository.default_branch }}"
    assert_line --partial 'persist-credentials: false'
    assert_line --partial 'path: .trusted'
    run _ci_passed_step 'Milestone approval gate'
    assert_line --partial 'gate_lib=.trusted/lib'
    assert_line --partial "source \"\${gate_lib}/approval_gate.sh\""
    refute_line --partial 'source lib/approval_gate.sh'
}

# Run the gate step's script in a scratch checkout whose gate libs are stubs
# that print where they came from. $1 = "trusted" puts a complete lib in
# .trusted too; "old-trusted" puts one without the merge_group parser;
# anything else leaves .trusted empty (the default branch predates the gate).
_run_gate_step() {
    local _w="${BATS_TEST_TMPDIR}/gate" _stub
    mkdir -p "${_w}/lib" "${_w}/.trusted/lib"
    _stub() {
        printf '%s\n' "approval_gate_run() { echo \"gate from $2\"; }" > "$1/approval_gate.sh"
        if [[ "$3" == full ]]; then
            printf '%s\n' 'approval_pr_from_merge_group_ref() { :; }' > "$1/approval.sh"
        else
            : > "$1/approval.sh"
        fi
    }
    _stub "${_w}/lib" pr full
    case "$1" in
        trusted) _stub "${_w}/.trusted/lib" trusted full ;;
        old-trusted) _stub "${_w}/.trusted/lib" trusted old ;;
    esac
    _ci_passed_step 'Milestone approval gate' | awk '/^        run: \|/ {on=1; next} on' \
        | sed 's/^          //' > "${_w}/step.sh"
    cd "${_w}" && run env EVENT=push PR_NUMBER= MERGE_GROUP_REF= MERGE_GROUP_BASE= MERGE_GROUP_HEAD= REPO=r bash "${_w}/step.sh"
}

@test "the gate step uses the trusted lib when the default branch has it (#1148)" {
    _run_gate_step trusted
    assert_success
    assert_output --partial 'gate from trusted'
}

@test "bootstrap: the gate step falls back to the PR's lib while the default branch lacks the gate (#1148)" {
    _run_gate_step none
    assert_success
    assert_output --partial 'gate from pr'
    _run_gate_step old-trusted
    assert_success
    assert_output --partial 'gate from pr'
}

@test "the gate step reads the merge_group ref and the live PR, with fail-closed inputs (#1148)" {
    run _ci_passed_step 'Milestone approval gate'
    assert_line --partial 'github.event.merge_group.head_ref'
    # A queue group holds up to 5 PRs: the whole base..head range is listed.
    assert_line --partial 'github.event.merge_group.base_sha'
    assert_line --partial 'github.event.merge_group.head_sha'
    assert_line --partial 'github.event.pull_request.number'
    assert_line --partial 'github.event_name'
    # Event text reaches the script only through env, never inline.
    refute_line --regexp 'run: .*\$\{\{'
}

@test "ci-passed may read issues and pull requests for the gate (#1148)" {
    run _job_block ci-passed
    assert_line '      issues: read'
    assert_line '      pull-requests: read'
}

@test "the gate step runs before the leg verdict so a failing gate is always reported (#1148)" {
    run _job_block ci-passed
    local _gate _verdict
    _gate="$(grep -n 'name: Milestone approval gate' <<<"${output}" | head -1 | cut -d: -f1)"
    _verdict="$(grep -n 'name: Verify every leg succeeded' <<<"${output}" | head -1 | cut -d: -f1)"
    [[ -n "${_gate}" && -n "${_verdict}" ]]
    (( _gate < _verdict ))
}
