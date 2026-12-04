#!/usr/bin/env bash
# lib/realbox_record.sh - the self-contained record a realbox item writes
# on the TEST machine (#1102).
#
# Sourced; sets no shell options. Needs lib/guard.sh (guard_fail) and
# sha256sum. The test machine has no gh and no GitHub credential, so an item
# never posts anything: it writes ONE machine-generated file and prints its
# path. The file is copied to the development machine, which publishes it to
# the acceptance issue (script/verify/publish.sh) and reads it back.
#
# The record is exactly the text of the comment that will be posted:
#
#   [<tag> ]<title> (<host>, run <run id>, head <full SHA>)
#
#   ```text
#   <raw measured lines / per-cell results>
#   ```
#
#   <!-- worktool-realbox-record v1
#   item: <5.1|5.3|5.4>
#   run: <run id>
#   head: <full 40-hex SHA>
#   tool: <name> <first line of --version>      (one per tool)
#   sha256: <checksum>
#   -->
#
# The checksum is the sha256 of every line after the first up to (not
# including) the `sha256:` line, so a comment tag, which only touches the
# first line, can be added at publish time. Run id and head SHA on the first
# line must equal the ones in the checksummed footer.
#
#   realbox_record_write <dir> <item> <title> <tag> <run id> <head> <host> <payload file> [tool ...]
#       write <dir>/<run id>.record and print its path; return 1 (reason on
#       stderr, nothing left behind) on a bad field, an empty payload, a tool
#       whose --version fails, or an existing record of that run id
#   realbox_record_check <file>
#       return 0 when the file is a well-formed record whose checksum and
#       fields agree; 1 with the reason on stderr otherwise
#   realbox_record_field <file> <item|run|head>
#       print a footer field of a record that passed realbox_record_check

_RBREC_FIRST_RE='^(\[[a-z]+\] )?(.+) \((.+), run (m3-5[134]-[0-9]{8}T[0-9]{6}Z-[0-9]+), head ([0-9a-f]{40})\)$'

realbox_record_write() {
    local _dir="$1" _item="$2" _title="$3" _tag="$4" _run="$5" _head="$6" _host="$7" _payload="$8"
    local _tool _ver _line _body="" _n=0 _sum _out _tmp _first
    shift 8
    [[ "${_item}" =~ ^5\.[134]$ ]] || { guard_fail "record: unknown item '${_item}'"; return 1; }
    [[ "${_run}" =~ ^m3-${_item//./}-[0-9]{8}T[0-9]{6}Z-[0-9]+$ ]] \
        || { guard_fail "record: run id '${_run}' does not belong to item ${_item}"; return 1; }
    [[ "${_head}" =~ ^[0-9a-f]{40}$ ]] \
        || { guard_fail "record: head '${_head}' is not a full commit SHA"; return 1; }
    [[ -z "${_tag}" || "${_tag}" =~ ^\[[a-z]+\]$ ]] \
        || { guard_fail "record: invalid comment tag '${_tag}'"; return 1; }
    [[ -r "${_payload}" ]] || { guard_fail "record: cannot read payload ${_payload}"; return 1; }
    _out="${_dir}/${_run}.record"
    [[ ! -e "${_out}" ]] || { guard_fail "record: ${_out} already exists"; return 1; }
    _first="${_title} (${_host}, run ${_run}, head ${_head})"
    [[ -z "${_tag}" ]] || _first="${_tag} ${_first}"
    _body=$'\n```text\n'
    while IFS= read -r _line || [[ -n "${_line}" ]]; do
        _n=$((_n + 1))
        _body+="${_line}"$'\n'
    done <"${_payload}"
    [[ "${_n}" -gt 0 ]] || { guard_fail "record: the payload of item ${_item} is empty"; return 1; }
    _body+=$'```\n\n<!-- worktool-realbox-record v1\n'
    _body+="item: ${_item}"$'\n'"run: ${_run}"$'\n'"head: ${_head}"$'\n'
    for _tool in "$@"; do
        _ver="$("${_tool}" --version 2>&1)" \
            || { guard_fail "record: '${_tool} --version' failed"; return 1; }
        _ver="${_ver%%$'\n'*}"
        [[ -n "${_ver}" ]] || _ver=unknown
        _body+="tool: ${_tool} ${_ver}"$'\n'
    done
    _sum="$(printf '%s' "${_body}" | sha256sum)" || { guard_fail "record: sha256sum failed"; return 1; }
    _sum="${_sum%% *}"
    [[ "${_sum}" =~ ^[0-9a-f]{64}$ ]] || { guard_fail "record: sha256sum printed '${_sum}'"; return 1; }
    mkdir -p -- "${_dir}" || { guard_fail "record: cannot create ${_dir}"; return 1; }
    _tmp="${_dir}/.${_run}.tmp.$$"
    if ! printf '%s\n%ssha256: %s\n-->\n' "${_first}" "${_body}" "${_sum}" >"${_tmp}"; then
        rm -f -- "${_tmp}"
        guard_fail "record: cannot write ${_tmp}"
        return 1
    fi
    if ! mv -- "${_tmp}" "${_out}"; then
        rm -f -- "${_tmp}"
        guard_fail "record: cannot publish ${_out}"
        return 1
    fi
    printf '%s\n' "${_out}"
}

realbox_record_check() {
    local _f="$1" _line _n=0 _first="" _pre="" _sum="" _state=body _tail=0
    local _item="" _run="" _head="" _ni=0 _nr=0 _nh=0 _got
    [[ -f "${_f}" && -r "${_f}" ]] || { guard_fail "record '${_f}' is not a readable file"; return 1; }
    while IFS= read -r _line || [[ -n "${_line}" ]]; do
        _n=$((_n + 1))
        if [[ "${_n}" -eq 1 ]]; then
            _first="${_line}"
            continue
        fi
        case "${_state}" in
            body)
                if [[ "${_line}" == 'sha256: '* ]]; then
                    _sum="${_line#sha256: }"
                    _state=end
                    continue
                fi
                [[ "${_line}" != '<!-- worktool-realbox-record v1' ]] || _state=footer
                _pre+="${_line}"$'\n'
                ;;
            footer)
                if [[ "${_line}" == 'sha256: '* ]]; then
                    _sum="${_line#sha256: }"
                    _state=end
                    continue
                fi
                _pre+="${_line}"$'\n'
                case "${_line}" in
                    'item: '*) _item="${_line#item: }"; _ni=$((_ni + 1)) ;;
                    'run: '*) _run="${_line#run: }"; _nr=$((_nr + 1)) ;;
                    'head: '*) _head="${_line#head: }"; _nh=$((_nh + 1)) ;;
                esac
                ;;
            end)
                _tail=$((_tail + 1))
                [[ "${_tail}" -eq 1 && "${_line}" == '-->' ]] \
                    || { guard_fail "record ${_f}: unexpected content after the checksum"; return 1; }
                ;;
        esac
    done <"${_f}"
    [[ "${_state}" == end && "${_tail}" -eq 1 ]] \
        || { guard_fail "record ${_f}: no footer with a checksum"; return 1; }
    [[ "${_ni}" -eq 1 && "${_nr}" -eq 1 && "${_nh}" -eq 1 ]] \
        || { guard_fail "record ${_f}: the footer must name item, run and head exactly once"; return 1; }
    [[ "${_item}" =~ ^5\.[134]$ ]] || { guard_fail "record ${_f}: unknown item '${_item}'"; return 1; }
    [[ "${_head}" =~ ^[0-9a-f]{40}$ ]] \
        || { guard_fail "record ${_f}: head '${_head}' is not a full commit SHA"; return 1; }
    _got="$(printf '%s' "${_pre}" | sha256sum)" || { guard_fail "record ${_f}: sha256sum failed"; return 1; }
    _got="${_got%% *}"
    [[ "${_got}" == "${_sum}" ]] \
        || { guard_fail "record ${_f}: checksum mismatch (recorded ${_sum}, content ${_got}); the file was altered"; return 1; }
    [[ "${_first}" =~ ${_RBREC_FIRST_RE} ]] \
        || { guard_fail "record ${_f}: the first line is not a record header"; return 1; }
    [[ "${BASH_REMATCH[4]}" == "${_run}" && "${BASH_REMATCH[5]}" == "${_head}" ]] \
        || { guard_fail "record ${_f}: the first line names a different run or head than the footer"; return 1; }
    [[ "${_run}" == m3-"${_item//./}"-* ]] \
        || { guard_fail "record ${_f}: run id ${_run} does not belong to item ${_item}"; return 1; }
}

realbox_record_field() {
    local _line
    while IFS= read -r _line || [[ -n "${_line}" ]]; do
        case "${_line}" in
            "$2: "*) printf '%s\n' "${_line#"$2: "}"; return 0 ;;
        esac
    done <"$1"
    return 1
}

# Post body file $1 to #ISSUE of REPO, then re-read THAT comment by id into
# $2 and print the id followed by its URL on separate lines. $2 receives gh's own `--jq` output: the comment's
# issue_url on the first line, then its body. Needs gh,
# guard_timed / guard_fail, and the globals ISSUE, REPO and TIMEOUT_SHORT.
# gh runs only on the development machine (script/verify/publish.sh).
_comment_post_readback() {
    local _body="$1" _json="$2" _run="$3" _url _cid
    _url="$(guard_timed "${TIMEOUT_SHORT}" gh issue comment "${ISSUE}" --repo "${REPO}" \
        --body-file "${_body}")" || { guard_fail "gh issue comment failed"; return 1; }
    _cid="${_url##*-}"
    case "${_cid}" in
        '' | *[!0-9]*)
            guard_fail "cannot parse a comment id out of '${_url}'; check for the published comment for run ${_run} on ${REPO}#${ISSUE} before retrying"
            return 1
            ;;
    esac
    guard_timed "${TIMEOUT_SHORT}" gh api "repos/${REPO}/issues/comments/${_cid}" \
        --jq '.issue_url, .body' >"${_json}" || {
        guard_fail "re-reading comment ${_cid} failed; check the published comment at ${_url} before retrying"
        return 1
    }
    printf '%s\n' "${_cid}" "${_url}"
}
