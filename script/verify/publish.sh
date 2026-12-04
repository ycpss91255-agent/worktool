#!/usr/bin/env bash
# publish.sh - publish a realbox record to the acceptance issue (#1102).
#
# Runs on the DEVELOPMENT machine, the only place with gh and a GitHub
# login. The real-machine items 5.1 / 5.3 / 5.4 (script/verify/realbox.sh)
# run on a throw-away test machine that must have neither: they write one
# self-contained record file each (lib/realbox_record.sh) and print its path.
# Copy that file here, then:
#
#   just test publish <record>
#   just test publish --comment-tag '[claude]' <record>
#
# Steps, each failing closed (exit 1, nothing reported as posted):
#   1. the record's own checksum and fields are verified (an edited or
#      truncated file is refused before gh is called);
#   2. the record is posted to --repo / --issue (default: the repo in
#      .agents/repo.env, issue #22) with `gh issue comment`; --comment-tag prefixes the first line
#      (a record already carrying a different tag is refused);
#   3. THAT comment is re-read by id with `gh api`, must sit on the issue,
#      and its body must equal the posted text ignoring trailing newlines
#      (GitHub stores a comment without them), so the head SHA, the run id
#      and every measured line are the ones in the record;
#   4. the re-read body is itself checked as a record.
#
# Output: `publish: posted=<0|1> comment=<id> item=<item> run=<run id> head=<SHA>`.
# Exit codes: 0 posted and verified, 1 a check or gh failed, 2 bad command
# line, 3 a required tool is unavailable.
# shellcheck source-path=.
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
REPO_ROOT="$(cd -- "${SCRIPT_DIR}/../.." && pwd -P)"
LIB_DIR="${REPO_ROOT}/lib"

# shellcheck source=lib/guard.sh
source "${LIB_DIR}/guard.sh"
# shellcheck source=lib/realbox_record.sh
source "${LIB_DIR}/realbox_record.sh"

# shellcheck source=.agents/repo.env
source "${WORKTOOL_REPO_FILE:-${REPO_ROOT}/.agents/repo.env}"
REPO="${WORKTOOL_REPO}"
ISSUE="22"
COMMENT_TAG=""
TIMEOUT_SHORT=180
_W=""

_usage_error() {
    printf 'publish.sh: %s (see --help)\n' "$1" >&2
}

_usage() {
    cat >&2 <<USAGE
Usage: publish.sh [options] <record>

Publish a record written by a realbox item (5.1 / 5.3 / 5.4) to the
acceptance issue, read the comment back by id and compare it with the record
ignoring trailing newlines. Run on the development machine (needs a logged-in gh); the
test machine only writes the record.

Options:
  --repo OWNER/NAME  GitHub repository (default: ${REPO}).
  --issue N          Issue to comment on (default: 22).
  --comment-tag TAG  Prefix the first line with TAG (e.g. '[claude]').
  -h, --help         Show this help and exit 0.

Exit: 0 posted and verified, 1 a check or gh failed, 2 bad command line,
3 a required tool is unavailable.
USAGE
}

_cleanup() {
    [[ -z "${_W}" ]] || rm -rf -- "${_W}"
}

_set_option() {
    case "$1" in
        --comment-tag)
            [[ "$2" =~ ^\[[a-z]+\]$ ]] || { _usage_error "invalid --comment-tag '$2'"; return 1; }
            COMMENT_TAG="$2"
            ;;
        --repo)
            [[ "$2" =~ ^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$ ]] || { _usage_error "invalid --repo '$2'"; return 1; }
            REPO="$2"
            ;;
        --issue)
            [[ "$2" =~ ^[0-9]+$ ]] || { _usage_error "invalid --issue '$2'"; return 1; }
            ISSUE="$2"
            ;;
    esac
}

# The text to post: the record, with the tag put in front of its first line.
_expected_body() {
    local _record="$1" _out="$2" _line _n=0
    : >"${_out}" || { guard_fail "cannot write ${_out}"; return 1; }
    while IFS= read -r _line || [[ -n "${_line}" ]]; do
        _n=$((_n + 1))
        if [[ "${_n}" -eq 1 ]]; then
            case "${_line}" in
                "${COMMENT_TAG} "*) ;;
                '['*) guard_fail "the record already carries a different comment tag than ${COMMENT_TAG}"; return 1 ;;
                *) _line="${COMMENT_TAG} ${_line}" ;;
            esac
        fi
        printf '%s\n' "${_line}" >>"${_out}" || { guard_fail "tagging the record failed"; return 1; }
    done <"${_record}"
}

# Equal apart from trailing newlines: GitHub stores a comment body without them.
_same_text() {
    [[ "$(<"$1")" == "$(<"$2")" ]]
}

_publish() {
    local _record="$1" _body="$1" _cid _url _text _on_issue=false _posted=0 _item _run _head
    local _comment _retry
    realbox_record_check "${_record}" || return 1
    _item="$(realbox_record_field "${_record}" item)" || { guard_fail "no item in ${_record}"; return 1; }
    _run="$(realbox_record_field "${_record}" run)" || { guard_fail "no run in ${_record}"; return 1; }
    _head="$(realbox_record_field "${_record}" head)" || { guard_fail "no head in ${_record}"; return 1; }
    _W="$(mktemp -d "${TMPDIR:-/tmp}/wt-publish.XXXXXXXX")" || { guard_fail "mktemp failed"; return 1; }
    # Without a tag the record itself is the text to post.
    if [[ -n "${COMMENT_TAG}" ]]; then
        _expected_body "${_record}" "${_W}/body.md" || return 1
        _body="${_W}/body.md"
    fi
    _comment="$(_comment_post_readback "${_body}" "${_W}/posted.txt" "${_run}")" || return 1
    _cid="${_comment%%$'\n'*}"
    _retry="check the published comment at ${_comment#*$'\n'} before retrying"
    # posted.txt is gh --jq output: the issue_url line, then the comment body.
    {
        IFS= read -r _url || { guard_fail "reading the issue of comment ${_cid} failed; ${_retry}"; return 1; }
        [[ "${_url}" == */issues/"${ISSUE}" ]] && _on_issue=true
        # gh --jq ends the body with one newline of its own; GitHub keeps none.
        _text="$(cat)" || { guard_fail "reading the body of comment ${_cid} failed; ${_retry}"; return 1; }
        printf '%s\n' "${_text}" >"${_W}/read.md" || { guard_fail "saving the body of comment ${_cid} failed; ${_retry}"; return 1; }
    } <"${_W}/posted.txt" || { guard_fail "opening the read-back of comment ${_cid} failed; ${_retry}"; return 1; }
    if [[ "${_on_issue}" == true ]] && _same_text "${_body}" "${_W}/read.md"; then
        _posted=1
    fi
    printf 'publish: posted=%s comment=%s item=%s run=%s head=%s\n' "${_posted}" "${_cid}" "${_item}" "${_run}" "${_head}"
    [[ "${_posted}" -eq 1 ]] \
        || { guard_fail "comment ${_cid} on ${REPO}#${ISSUE} is not the record of run ${_run} (head ${_head}), ignoring trailing newlines; ${_retry}"; return 1; }
    # The read-back is itself a valid record of the same run and head.
    realbox_record_check "${_W}/read.md" || { guard_fail "${_retry}"; return 1; }
    [[ "$(realbox_record_field "${_W}/read.md" run)" == "${_run}" && "$(realbox_record_field "${_W}/read.md" head)" == "${_head}" ]] \
        || { guard_fail "the read-back names a different run or head than the record; ${_retry}"; return 1; }
}

main() {
    local _help=0 _opt _record=""
    while [[ $# -gt 0 ]]; do
        case "$1" in
            -h | --help) _help=1 ;;
            --repo | --issue | --comment-tag)
                _opt="$1"
                shift
                [[ $# -gt 0 ]] || { _usage_error "${_opt} needs a value"; return 2; }
                _set_option "${_opt}" "$1" || return 2
                ;;
            --repo=* | --issue=* | --comment-tag=*)
                _set_option "${1%%=*}" "${1#*=}" || return 2
                ;;
            -*) _usage_error "unknown option '$1'"; return 2 ;;
            *)
                [[ -z "${_record}" ]] || { _usage_error "more than one record given"; return 2; }
                _record="$1"
                ;;
        esac
        shift
    done
    if [[ "${_help}" -eq 1 ]]; then
        _usage
        return 0
    fi
    [[ -n "${_record}" ]] || { _usage_error "a record file is required"; return 2; }
    guard_require gh sha256sum cmp mktemp timeout rm cat mkdir mv || return $?
    trap _cleanup EXIT
    _publish "${_record}"
}

main "$@"
