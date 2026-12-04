#!/usr/bin/env bash
# .agents/script/monitor/full-run.sh - is there a green full serial run of
# this exact commit? (issue #837; decision on #824 item 5)
#
# The Nightly workflow (.github/workflows/nightly.yml), dispatched with a
# `sha` input, runs the full serial suite on exactly that commit and titles
# the run `full-serial <sha>`. A milestone hand-over (.claude/workflows/
# milestone-handover.js) and a release tag require such a run to be green
# for their exact head. This script answers that question, fail closed:
# the NEWEST run with that title decides (a newer failure beats an older
# success), and only verified, complete successful jobs are green.
#
# Usage: full-run.sh --repo OWNER/REPO --sha SHA [--dispatch] [--wait SECONDS]
#                    [--exclude-run ID]
#   --exclude-run  ignore that run id (a run asking about its own sha, #851)
#   --dispatch  when no run of the sha exists or the newest one did not
#               succeed, start one (`gh workflow run nightly.yml --ref main
#               -f sha=SHA`) and report pending
#   --wait N    poll a pending run, or look for a recently dispatched run,
#               every WORKTOOL_FULL_RUN_POLL seconds (default 30) for at
#               most N seconds; discovery ends 540 seconds after dispatch
# Stdout: one line `full-run: <sha> <status> <conclusion> run=<id>`, or
#         `full-run: <sha> none` when no run of the sha exists.
# Exit: 0 green, 1 not green (failed, none, or a query failed),
#       2 bad arguments (including a sha that is no commit of the repo,
#       #865), 3 pending (queued / in progress, or just started).

set -euo pipefail

REPO=""
SHA=""
DISPATCH=0
WAIT=0
EXCLUDE=""
POLL="${WORKTOOL_FULL_RUN_POLL:-30}"
DISCOVERY_SECONDS=540

_usage() {
    cat <<'EOF'
Usage: full-run.sh --repo OWNER/REPO --sha SHA [--dispatch] [--wait SECONDS]
                   [--exclude-run ID]
       full-run.sh --help
Exit 0 when the newest Nightly run titled `full-serial SHA` completed with
success and both architectures passed full-serial, isolation and checkout SHA
verification; 1 when it did not (or none exists, or a query failed); 2 on bad
arguments, including a SHA that is no commit of the repo; 3 while it is
pending. --dispatch starts a run when none is green or pending. --wait N
polls a pending run or discovers a matching run after a recorded dispatch
for at most N seconds. Discovery ends 540 seconds after dispatch and
returns none (1) if no matching run appears. Other non-green results are
reported immediately. --exclude-run ID ignores a run asking about its own sha.
EOF
}

_arg_error() {
    printf 'full-run.sh: %s (see --help)\n' "$1" >&2
    exit 2
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --repo) [[ $# -ge 2 ]] || _arg_error "--repo requires OWNER/REPO"; REPO="$2"; shift ;;
        --sha) [[ $# -ge 2 ]] || _arg_error "--sha requires a commit"; SHA="$2"; shift ;;
        --dispatch) DISPATCH=1 ;;
        --exclude-run)
            [[ $# -ge 2 && "$2" =~ ^[0-9]+$ ]] || _arg_error "--exclude-run requires a run id"
            EXCLUDE="$2"; shift ;;
        --wait)
            [[ $# -ge 2 && "$2" =~ ^[0-9]+$ ]] || _arg_error "--wait requires a number of seconds"
            WAIT="$2"; shift ;;
        -h|--help) _usage; exit 0 ;;
        *) printf "full-run.sh: unknown option '%s' (see --help)\n" "$1" >&2; exit 2 ;;
    esac
    shift
done
[[ "${REPO}" =~ ^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$ ]] || _arg_error "--repo must be OWNER/REPO"
[[ "${SHA}" =~ ^[0-9a-f]{40}$ ]] || _arg_error "--sha must be a full 40-hex commit"
[[ "${POLL}" =~ ^[1-9][0-9]*$ ]] || _arg_error "WORKTOOL_FULL_RUN_POLL must be a positive integer"

# The sha must be a commit of the repo (#865): GitHub answering "no such
# commit" (HTTP 404 / 422) is a bad argument (2), before any run is listed
# or dispatched; a check that fails for any other reason is not green (1).
_commit_err=""
if ! _commit_err="$(gh api "repos/${REPO}/commits/${SHA}" --jq .sha 2>&1 >/dev/null)"; then
    if [[ "${_commit_err}" == *"(HTTP 404)"* || "${_commit_err}" == *"(HTTP 422)"* ]]; then
        _arg_error "${SHA} is not a commit of ${REPO}"
    fi
    printf 'full-run: %s query-failed\n' "${SHA}"
    printf 'full-run.sh: could not check that %s is a commit of %s: %s\n' "${SHA}" "${REPO}" "${_commit_err}" >&2
    exit 1
fi

TITLE="full-serial ${SHA}"
NONE="full-run: ${SHA} none"
STATE_DIR="${WORKTOOL_AGENT_STATE_DIR:-${BASH_SOURCE[0]%/*}/../../state}"
STATE="${STATE_DIR}/full-run-${REPO/\//:}-${SHA}"
NOT_BEFORE=""
PREVIOUS_ID=0
DISPATCH_ID=0
discovery_deadline=0

# Print the newest run titled TITLE as `status<TAB>conclusion<TAB>id`, or
# nothing when there is none. Returns 1 when the query fails.
_newest() {
    local _rows
    _rows="$(gh run list -R "${REPO}" --workflow nightly.yml -L 100 \
        --json displayTitle,status,conclusion,databaseId,createdAt \
        --jq '.[] | [.displayTitle, .status, .conclusion, (.databaseId | tostring), .createdAt] | @tsv')" \
        || return 1
    LC_ALL=C awk -F '\t' -v t="${TITLE}" -v x="${EXCLUDE}" \
        -v since="${NOT_BEFORE}" -v previous="${PREVIOUS_ID}" -v dispatched="${DISPATCH_ID}" \
        '$1 == t && $4 != x &&
         (since == "" || (dispatched ? $4 >= dispatched : $5 >= since && $4 > previous))' <<<"${_rows}" \
        | LC_ALL=C sort -t "$(printf '\t')" -k5,5 -k4,4n \
        | tail -n 1 \
        | awk -F '\t' '{ print $2 "\t" ($3 == "" ? "none" : $3) "\t" $4 }'
}

# A workflow success may contain only skipped jobs. Require each actual test
# job exactly once and its explicit checkout proof; dispatch headSha describes
# the workflow ref, so the successful proof step binds its tested input SHA.
# gh's built-in jq evaluates the rule, so the host needs no jq (#1104); SHA is
# validated 40-hex, so it is safe inside the expression; TITLE is the one
# definition of the run title, spliced in beside it.
_verified_jobs() {
    local _id="$1" _verdict _prog
    _prog="$(cat <<'JQ'
        "__SHA__" as $sha | "__TITLE__" as $title |
        .displayTitle == $title and .status == "completed" and .conclusion == "success" and
        ((.event == "workflow_dispatch") or
         ((.event == "push" or .event == "schedule") and .headSha == $sha)) and
        (["full-serial (ubuntu-latest)", "full-serial (ubuntu-24.04-arm)",
          "isolation (ubuntu-latest)", "isolation (ubuntu-24.04-arm)"] as $required |
         .jobs as $jobs |
         all($required[]; . as $name |
             [$jobs[] | select(.name == $name)] as $matching |
             ($matching | length) == 1 and
             all($matching[];
                 .status == "completed" and .conclusion == "success" and
                 ([.steps[] | select(.name == ("Verify checkout " + $sha))] as $proof |
                  ($proof | length) == 1 and
                  all($proof[]; .status == "completed" and .conclusion == "success")))))
JQ
)"
    _prog="${_prog//__SHA__/${SHA}}"
    _verdict="$(gh run view "${_id}" -R "${REPO}" \
        --json displayTitle,headSha,event,status,conclusion,jobs \
        --jq "${_prog//__TITLE__/${TITLE}}")" || return 2
    case "${_verdict}" in
        true) return 0 ;;
        false) return 1 ;;
        *) return 2 ;;
    esac
}

# Judge the newest run once: print the line, return 0 / 1 / 3.
_judge() {
    local _row _status _concl _id _verified_rc
    if ! _row="$(_newest)"; then
        printf 'full-run: %s query-failed\n' "${SHA}"
        printf 'full-run.sh: could not list the Nightly runs of %s\n' "${REPO}" >&2
        return 1
    fi
    if [[ -z "${_row}" ]]; then
        printf '%s\n' "${NONE}"
        return 1
    fi
    IFS=$'\t' read -r _status _concl _id <<<"${_row}"
    if [[ "${_status}" != completed ]]; then
        printf 'full-run: %s %s run=%s\n' "${SHA}" "${_status}" "${_id}"
        return 3
    fi
    if [[ "${_concl}" == success ]]; then
        _verified_rc=0
        _verified_jobs "${_id}" || _verified_rc=$?
        if [[ "${_verified_rc}" == 2 ]]; then
            printf 'full-run: %s query-failed run=%s\n' "${SHA}" "${_id}"
            printf 'full-run.sh: could not query Nightly jobs for run %s\n' "${_id}" >&2
            return 1
        fi
        if [[ "${_verified_rc}" != 0 ]]; then
            printf 'full-run: %s completed unverified run=%s\n' "${SHA}" "${_id}"
            return 1
        fi
    fi
    printf 'full-run: %s completed %s run=%s\n' "${SHA}" "${_concl:-none}" "${_id}"
    [[ "${_concl}" == success ]] || return 1
    return 0
}

_dispatch() {
    local _clock _previous=0 _tmp _url _id=0
    mkdir -p -- "${STATE_DIR}" || return 1
    _tmp="$(mktemp "${STATE}.XXXXXX")" || return 1
    if [[ "${line}" == *' run='* ]]; then
        _previous="${line##*run=}"
    fi
    if _clock="$(date -u '+%s %Y-%m-%dT%H:%M:%SZ')" &&
        _url="$(gh workflow run nightly.yml -R "${REPO}" --ref main -f "sha=${SHA}")"; then
        # Newer gh prints the created run URL. Older gh leaves stdout empty.
        if [[ "${_url}" =~ ^https://[^/]+/[^/]+/[^/]+/actions/runs/([0-9]+)$ ]]; then
            _id="${BASH_REMATCH[1]}"
        fi
        if [[ -n "${_url}" ]]; then printf '%s\n' "${_url}" >&2; fi
        if printf '%s %s %s\n' "${_clock}" "${_previous}" "${_id}" >"${_tmp}" &&
            mv -f -- "${_tmp}" "${STATE}"; then
            return 0
        fi
    fi
    rm -f -- "${_tmp}"
    return 1
}

if (( ! DISPATCH && 10#${WAIT} > 0 )) && [[ -e "${STATE}" ]]; then
    now="$(date -u '+%s %Y-%m-%dT%H:%M:%SZ')"
    if ! read -r started cutoff previous dispatched <"${STATE}" ||
        [[ ! "${started}" =~ ^[0-9]+$ || ! "${cutoff}" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$ ||
           ! "${previous}" =~ ^[0-9]+$ || ! "${dispatched}" =~ ^[0-9]+$ ]]; then
        printf 'full-run: %s query-failed\n' "${SHA}"
        printf 'full-run.sh: could not read dispatch state for %s\n' "${SHA}" >&2
        exit 1
    fi
    discovery_left=$(( 10#${started} + DISCOVERY_SECONDS - ${now%% *} ))
    if (( discovery_left > 0 )); then
        discovery_deadline=$(( SECONDS + discovery_left ))
        NOT_BEFORE="${cutoff}"
        PREVIOUS_ID="${previous}"
        DISPATCH_ID="${dispatched}"
    fi
fi

rc=0
line="$(_judge)" || rc=$?
if [[ "${DISPATCH}" == 1 && "${rc}" -eq 1 && "${line}" != *query-failed* ]]; then
    if ! _dispatch; then
        printf '%s\n' "${line}"
        printf 'full-run.sh: could not dispatch Nightly or record dispatch state for %s\n' "${SHA}" >&2
        exit 1
    fi
    printf 'full-run: %s dispatched\n' "${SHA}"
    exit 3
fi
deadline=$(( SECONDS + 10#${WAIT} ))
while (( (remaining = deadline - SECONDS) > 0 )); do
    if [[ "${rc}" -ne 3 ]]; then
        [[ "${line}" == "${NONE}" ]] || break
        discovery_left=$(( discovery_deadline - SECONDS ))
        (( discovery_left > 0 )) || break
        if (( discovery_left < remaining )); then remaining="${discovery_left}"; fi
    fi
    sleep "$(( POLL < remaining ? POLL : remaining ))"
    rc=0
    line="$(_judge)" || rc=$?
done
printf '%s\n' "${line}"
exit "${rc}"
