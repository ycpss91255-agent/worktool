#!/usr/bin/env bash
# lib/commit_email.sh - noreply commit email check (issues #234, #515).
#
# The repo is public, so every commit the CI checks must carry a GitHub
# noreply author email (`<id>+<login>@users.noreply.github.com`). Rules:
#
#   - the author email must be a noreply address, always;
#   - the committer email must be a noreply address too, or exactly
#     `noreply@github.com` (what GitHub commits as for the merge button and
#     web edits). That address leaks nothing, but it is set locally just as
#     easily, so it never excuses the author email;
#   - an `<id>+<login>` address (author or committer) must carry the
#     GitHub ID of <login> (issue #515): commit_email_evaluate looks the
#     login up once per run (`gh api users/<login>`) and fails the commit
#     on a different ID, naming both IDs and the address to use. Any failed
#     lookup (gh error, unknown login, rate limit, empty or non-numeric
#     answer) fails closed; a local part with a `+` that is not
#     `<digits>+<login>` (login: letters, digits, `-`) fails without a
#     lookup. Legacy id-less `<login>@users.noreply.github.com` addresses
#     and noreply@github.com are not looked up. Known limit: this proves
#     the ID matches the login, not who wrote the commit; a renamed account
#     may mismatch on old commits, which stay out through the range;
#   - no date decides anything: a commit carries whatever date its maker
#     set (GIT_COMMITTER_DATE), so a date exemption would be a bypass. The
#     history made before the rule stays out of the check through the
#     revision range instead (PR base..head, push before..after, new ref
#     after ^default-branch). The range never guesses: a missing or
#     malformed input fails the check instead of shrinking the range.
#
# The format predicates are pure: they take plain data and make no GitHub
# API call (the only command they run is the local `git check-ref-format`).
# Only commit_email_lookup_id calls the GitHub API (`gh`, which needs
# GH_TOKEN in CI); commit_email_evaluate uses it for the ID check. The CI
# job (.github/workflows/ci.yml, job commit-email) collects the records
# with `git log` and feeds them in.
#
# Public API:
#   commit_email_log_format        -> prints the `git log --format` that
#       yields one record.
#   commit_email_is_noreply <email> -> 0 when <email> is a noreply address.
#   commit_email_commit_ok <author_email> <committer_email>
#       -> 0 when that one commit satisfies the rule, 1 otherwise.
#   commit_email_range <event> <pr_base> <pr_head> <push_before> <push_after>
#                      <default_ref>
#       -> prints the `git log` revisions to check, one per line (pass each
#       line as its own argument). Exactly six arguments. Only the inputs
#       the event uses are validated; the other event's two fields are
#       ignored whatever their value:
#         pull_request: uses <pr_base>, <pr_head>, <default_ref>; ignores
#           <push_before>, <push_after>. Prints <pr_base>..<pr_head>.
#         push: uses <push_before>, <push_after>, <default_ref>; ignores
#           <pr_base>, <pr_head>. A non-zero <push_before> prints
#           <push_before>..<push_after> (a force-push rewrite checks every
#           new commit); 40 zeros (a new ref, and only then) prints
#           <push_after> and ^<default_ref>: every commit reachable from
#           the pushed tip that is not on the default branch.
#         merge_group: like pull_request, with base_sha and head_sha of the
#           merge_group payload passed as <pr_base> and <pr_head>; prints
#           base..head. The queue's own merge commit (GitHub default title,
#           committer noreply@github.com) needs no extra rule (#1146).
#       A sha is exactly 40 lowercase hex (GitHub repositories are SHA-1);
#       base, head and after must not be 40 zeros. <default_ref> must pass
#       `git check-ref-format` (a full name such as
#       refs/remotes/origin/main). Any other event, a wrong argument count,
#       or a missing, empty or malformed used input fails closed: exit 1, a
#       message on stderr, nothing on stdout; no value falls back to a
#       default.
#   commit_email_lookup_id <login> -> prints the numeric GitHub ID of
#       <login>; exit 1 and nothing on stdout when the lookup fails or the
#       answer is not a plain number.
#   commit_email_evaluate          (records on stdin)
#       stdin: one record per line, `<sha>\t<author name>\t<author email>
#       \t<committer name>\t<committer email>` (the last newline may be
#       missing).
#       -> exit 0 = every commit passes (format and noreply ID), 1 = at
#       least one fails. Every
#       line it prints is a diagnostic (each offending commit, the counts,
#       the fix command, the success summary), so it all goes to stderr
#       through lib/log.sh; stdout stays empty.
#
# This is a library: it defines functions and must be sourced, not
# executed. It sets no shell options and prints nothing at source time.
# It sources lib/log.sh (same dir) so callers get consistent diagnostics.

# --- Dependencies ------------------------------------------------------------
# `source=` below resolves against this file's own dir (lib/).
# shellcheck source-path=SCRIPTDIR
_COMMIT_EMAIL_LIB_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck source=./log.sh
source "${_COMMIT_EMAIL_LIB_DIR}/log.sh"

commit_email_log_format() {
    printf '%s\n' '%H%x09%an%x09%ae%x09%cn%x09%ce'
}

commit_email_is_noreply() {
    local _email="$1" _suffix='@users.noreply.github.com'
    [[ "${_email}" == ?*"${_suffix}" ]] || return 1
    # Exactly one `@`: the local part is `<id>+<login>` or `<login>`.
    [[ "${_email%"${_suffix}"}" != *@* ]]
}

commit_email_commit_ok() {
    local _author="$1" _committer="$2"
    commit_email_is_noreply "${_author}" || return 1
    [[ "${_committer}" == 'noreply@github.com' ]] || commit_email_is_noreply "${_committer}"
}

# True when $1 is a full commit sha: exactly 40 lowercase hex (GitHub
# repositories are SHA-1; no other form is accepted).
_commit_email_is_sha() {
    [[ "$1" =~ ^[0-9a-f]{40}$ ]]
}

# True when $1 is 40 zeros: GitHub's `before` for a newly created ref.
_commit_email_is_zero() {
    [[ "$1" == '0000000000000000000000000000000000000000' ]]
}

# True when $1 names a real commit: a full sha that is not all zeros.
_commit_email_is_commit() {
    _commit_email_is_sha "$1" && ! _commit_email_is_zero "$1"
}

# True when $1 is a full ref name git accepts (`git check-ref-format`, no
# one-level names), e.g. refs/remotes/origin/main.
_commit_email_is_ref() {
    [[ -n "$1" ]] && git check-ref-format "$1" > /dev/null 2>&1
}

# Report one invalid range input on stderr (the caller then returns 1).
_commit_email_range_error() {
    log_error "commit_email_range: $1; refusing to guess a range (fail closed)."
}

commit_email_range() {
    if (($# != 6)); then
        _commit_email_range_error "expected 6 arguments (event, PR base, PR head, push before, push after, default ref), got $#"
        return 1
    fi
    local _event="$1" _base="$2" _head="$3" _before="$4" _after="$5" _default="$6"
    if ! _commit_email_is_ref "${_default}"; then
        _commit_email_range_error "default ref '${_default}' is not a full ref name (git check-ref-format)"
        return 1
    fi
    case "${_event}" in
        pull_request)
            if ! _commit_email_is_commit "${_base}"; then
                _commit_email_range_error "pull_request base '${_base}' is not a commit sha"
                return 1
            fi
            if ! _commit_email_is_commit "${_head}"; then
                _commit_email_range_error "pull_request head '${_head}' is not a commit sha"
                return 1
            fi
            printf '%s\n' "${_base}..${_head}"
            ;;
        merge_group)
            # Merge queue (#1146): the caller passes the payload's base_sha
            # and head_sha in the PR base and head slots.
            if ! _commit_email_is_commit "${_base}"; then
                _commit_email_range_error "merge_group base '${_base}' is not a commit sha"
                return 1
            fi
            if ! _commit_email_is_commit "${_head}"; then
                _commit_email_range_error "merge_group head '${_head}' is not a commit sha"
                return 1
            fi
            printf '%s\n' "${_base}..${_head}"
            ;;
        push)
            if ! _commit_email_is_commit "${_after}"; then
                _commit_email_range_error "push after '${_after}' is not a commit sha"
                return 1
            fi
            if ! _commit_email_is_sha "${_before}"; then
                _commit_email_range_error "push before '${_before}' is not a commit sha (only all zeros means a new ref)"
                return 1
            fi
            if _commit_email_is_zero "${_before}"; then
                # New ref: every commit reachable from after that is not on
                # the default branch, not just the tip.
                printf '%s\n' "${_after}" "^${_default}"
            else
                printf '%s\n' "${_before}..${_after}"
            fi
            ;;
        *)
            _commit_email_range_error "event '${_event}' is not pull_request, merge_group or push"
            return 1
            ;;
    esac
}

# Print the fix instructions for offending commits (stderr).
_commit_email_fix() {
    log_info 'Fix: set the noreply address, rewrite the PR branch, push it again:'
    log_info '  git config user.email "<id>+<login>@users.noreply.github.com"'
    log_info "  git rebase -r --exec 'git commit --amend --no-edit --reset-author' origin/main"
    log_info '  git push --force-with-lease'
    log_info 'A single last commit: git commit --amend --no-edit --reset-author'
}

# Print the GitHub account ID of login $1 (`gh api users/<login>`).
# Fails closed: a gh error (unknown login, rate limit, no network or
# token) or an answer that is not a plain number returns 1, prints nothing.
commit_email_lookup_id() {
    local _out
    _out="$(gh api "users/$1" --jq .id < /dev/null)" || return 1
    [[ "${_out}" =~ ^[0-9]+$ ]] || return 1
    printf '%s\n' "${_out}"
}

# Check that the ID of noreply email $2 (commit $1) is the GitHub ID of its
# login. A diagnostic goes to stderr on failure. Legacy id-less noreply
# addresses and noreply@github.com pass untouched; a local part with a `+`
# that is not `<digits>+<login>` fails. Uses and fills the caller's
# associative array _commit_email_ids (login -> ID, empty = lookup failed),
# so a login is looked up once per commit_email_evaluate run.
_commit_email_id_ok() {
    local _where="$1" _email="$2" _local _id _login _real
    [[ "${_email}" == *@users.noreply.github.com ]] || return 0
    _local="${_email%@users.noreply.github.com}"
    [[ "${_local}" == *+* ]] || return 0
    # A GitHub login is letters, digits and `-`; anything else would end up
    # in the API path, so it fails before any lookup.
    if [[ ! "${_local}" =~ ^([0-9]+)\+([A-Za-z0-9-]+)$ ]]; then
        log_error "${_where} <${_email}>: malformed <id>+<login> noreply address; failing closed."
        return 1
    fi
    _id="${BASH_REMATCH[1]}" _login="${BASH_REMATCH[2]}"
    if [[ -z "${_commit_email_ids[${_login}]+x}" ]]; then
        _real="$(commit_email_lookup_id "${_login}")" || _real=''
        _commit_email_ids[${_login}]="${_real}"
    fi
    _real="${_commit_email_ids[${_login}]}"
    if [[ -z "${_real}" ]]; then
        log_error "${_where} <${_email}>: could not look up the GitHub ID of ${_login} (GitHub API users/${_login}); failing closed."
        return 1
    fi
    [[ "${_id}" == "${_real}" ]] && return 0
    log_error "${_where} <${_email}>: ID ${_id} is not the GitHub ID of ${_login} (${_real}); use ${_real}+${_login}@users.noreply.github.com"
    return 1
}

# Check one record: $1 sha, $2 author name, $3 author email, $4 committer
# name, $5 committer email. Diagnostics go to stderr; 1 when it fails.
_commit_email_record_ok() {
    local _rc=0
    if ! commit_email_commit_ok "$3" "$5"; then
        log_error "$1 author $2 <$3> committer $4 <$5>"
        return 1
    fi
    _commit_email_id_ok "$1 author" "$3" || _rc=1
    _commit_email_id_ok "$1 committer" "$5" || _rc=1
    return "${_rc}"
}

commit_email_evaluate() {
    local _sha _an _ae _cn _ce _bad=0 _n=0
    local -A _commit_email_ids=()
    while IFS=$'\t' read -r _sha _an _ae _cn _ce || [[ -n "${_sha}" ]]; do
        _n=$((_n + 1))
        _commit_email_record_ok "${_sha}" "${_an}" "${_ae}" "${_cn}" "${_ce}" || _bad=$((_bad + 1))
        _sha=''
    done
    if ((_bad > 0)); then
        log_error "${_bad} of ${_n} commits need a @users.noreply.github.com author and committer email whose <id> is the GitHub ID of <login>."
        _commit_email_fix
        return 1
    fi
    log_info "${_n} commits checked: author and committer email ok."
}
