#!/usr/bin/env bash
# Event-driven supervisor for the real-machine 5.4 interrupt matrix.
_54_W=""
_54_PID=""
_54_REAP_RESULT=""
_54_POLL_FD=""
_54_KEEP_EVIDENCE=0
_54_HEAD=""
_54_RECORD_OK=1

_54_cleanup() {
    local rc=0 failed=0
    local _54_IN_CLEANUP=1
    if [[ -n "${_54_PID}" ]]; then
        if ! kill -TERM -- "-${_54_PID}" 2>/dev/null; then :; fi
        # Terminating the owned child normally yields a signal exit status.
        # Cleanup judges surviving processes, not the interrupted child's verdict.
        _54_reap cleanup || rc=$?
        [[ "${rc}" -ne 124 ]] || failed=1
        if [[ "${rc}" -ne 0 && "${rc}" -ne 124 ]]; then
            log_info "interrupt cleanup: stopped child rc=${rc} (expected after termination)"
        fi
        _54_stop_session "${_54_PID}" || failed=1
        if [[ "${failed}" -ne 0 ]]; then
            _54_keep_recovery
            return 1
        fi
        _54_PID=""
    fi
    if [[ -n "${_54_POLL_FD}" ]]; then exec {_54_POLL_FD}>&-; fi
    if [[ -n "${_54_W}" && "${_54_KEEP_EVIDENCE}" -eq 0 ]]; then
        rm -rf -- "${_54_W}" || failed=1
    fi
    return "${failed}"
}

# Keep recovery usable after the supervisor has exited, not just in its variables.
_54_keep_recovery() {
    local file row status parent group session rest pid
    local pid_record=missing recovery_files='capture files'
    if printf '%s\n' "${_54_PID}" >"${_54_W}/cleanup.pid"; then
        pid_record="${_54_W}/cleanup.pid"
        recovery_files='capture files and cleanup.pid'
    else
        log_error "interrupt cleanup: cannot write PID record (pid=${_54_PID})"
    fi
    log_error "interrupt cleanup: kept evidence=${_54_W}; pid-record=${pid_record}; pid=${_54_PID}"
    log_error "interrupt cleanup: surviving processes in owned session ${_54_PID}:"
    for file in /proc/[0-9]*/stat; do
        if ! IFS= read -r row 2>/dev/null <"${file}"; then continue; fi
        read -r status parent group session rest <<<"${row##*) }"
        [[ "${session}" == "${_54_PID}" && "${status}" != Z && "${status}" != X ]] || continue
        pid="${file#/proc/}"
        log_error "interrupt cleanup: surviving process: pid=${pid%/stat} ppid=${parent} pgid=${group} sid=${session} stat=${status}"
    done
    log_error "interrupt cleanup: manual recovery: inspect ${recovery_files} in ${_54_W}; verify process ownership and PID reuse before sending kill -TERM -- -<pgid> to each surviving owned group; confirm all have stopped before removing the evidence directory"
    if [[ -n "${_54_POLL_FD}" ]]; then exec {_54_POLL_FD}>&-; fi
}

# timeout gives commands their own groups within the child's private session.
# A forwarding regression must fail even if the outer shell cleaned its box.
_54_session_groups() {
    local file row status _parent group session rest
    for file in /proc/[0-9]*/stat; do
        if ! IFS= read -r row 2>/dev/null <"${file}"; then
            [[ ! -d "${file%/stat}" ]] || return 1
            continue
        fi
        read -r status _parent group session rest <<<"${row##*) }"
        if [[ "${session}" == "$1" && "${status}" != Z && "${status}" != X ]]; then
            printf '%s\n' "${group}"
        fi
    done
}

_54_session_clear() {
    local groups
    groups="$(_54_session_groups "$1")" || return 1
    [[ -z "${groups}" ]]
}

_54_stop_session() {
    local group rc=0
    # Avoid command substitution in EXIT cleanup after an interrupted read.
    _54_session_groups "$1" >"${_54_W}/groups" || return 1
    while IFS= read -r group; do
        [[ -n "${group}" && "${group}" != "$1" ]] || continue
        verify_stop_group "${group}" TERM || rc=1
    done <"${_54_W}/groups"
    verify_stop_group "$1" TERM || rc=1
    # A failed signal may report success upstream; confirm the owned session.
    _54_session_groups "$1" >"${_54_W}/groups" || return 1
    [[ ! -s "${_54_W}/groups" ]] || rc=1
    return "${rc}"
}

_54_comments() {
    guard_timed "${TIMEOUT_SHORT}" gh issue view "${ISSUE}" --repo "${REPO}" \
        --json comments --jq '[.comments[].id] | sort' >"$1"
}

# A private FIFO provides a bounded observation wait without loading the CPU
# (bench itself waits for a quiet host). Only observed events select a signal.
_54_poll() {
    local line rc=0
    read -r -t 0.05 -u "${_54_POLL_FD}" line || rc=$?
    [[ "${rc}" -eq 0 || "${rc}" -gt 128 ]]
}

# A deadline limits observation; elapsed time alone never triggers a signal.
_54_event() {
    local phase="$1" capture="$2" deadline=$((SECONDS + TIMEOUT_LONG)) rc
    while ((SECONDS < deadline)); do
        kill -0 "${_54_PID}" 2>/dev/null || return 1
        if [[ "${phase}" == assemble ]]; then
            if grep -qE '^phase=(first-start|bench)$' "${capture}"; then return 1; fi
            rc=0
            guard_box_exists "${BOX}" "${TIMEOUT_SHORT}" || rc=$?
            [[ "${rc}" -ne 2 ]] || return 1
            # The box query can outlive assemble; first start is a separate phase.
            if grep -qE '^phase=(first-start|bench)$' "${capture}"; then return 1; fi
            [[ "${rc}" -ne 0 ]] || return 0
        else
            rc=0
            grep -qE '^\[INFO\] (psi before enter run |enter: .* done$)' "${capture}" || rc=$?
            [[ "${rc}" -le 1 ]] || return 1
            [[ "${rc}" -ne 0 ]] || return 0
        fi
        _54_poll || return 1
    done
    return 1
}

_54_assert() {
    local capture="$1" dir="$2" rc="$3" expected="$4" check gone=0 negative_rc=0
    [[ "${rc}" -eq "${expected}" ]] || return 1
    for check in 'cleanup-rc=0' 'box-state after-cleanup: home=0 tmux=0' \
        'host-state after-cleanup: new=0'; do
        grep -qFx "${check}" "${capture}" || return 1
    done
    # Do not accept a success line followed by a failed cleanup report.
    grep -qE '^cleanup-rc=[1-9]|^posted=' "${capture}" || negative_rc=$?
    [[ "${negative_rc}" -eq 1 ]] || return 1
    guard_box_exists "${BOX}" "${TIMEOUT_SHORT}" || gone=$?
    [[ "${gone}" -eq 1 ]] || return 1
    local -a homes=("${dir}"/wt-m3-51.*)
    for check in "${homes[@]}"; do
        [[ ! -e "${check}" && ! -L "${check}" ]] || return 1
    done
    _54_comments "${dir}/comments-after" || return 1
    cmp -s "${dir}/comments-before" "${dir}/comments-after"
}

_54_wait() {
    local deadline=$((SECONDS + TIMEOUT_SHORT))
    while kill -0 "${_54_PID}" 2>/dev/null; do
        if ((SECONDS >= deadline)); then
            guard_fail "interrupt response deadline exceeded; stopping owned session"
            _54_stop_session "${_54_PID}"
            return 1
        fi
        _54_poll || return 1
    done
}

# Print one cell result line and keep it verbatim for the matrix record.
_54_report() {
    printf '%s\n' "$1"
    printf '%s\n' "$1" >>"${_54_W}/record.txt" || _54_RECORD_OK=0
}

_54_failure_report() {
    local phase="$1" signal="$2" rc="$3" dir="$4" line cleanup=missing
    while IFS= read -r line; do
        case "${line}" in cleanup-rc=*) cleanup="${line#cleanup-rc=}" ;; esac
    done <"${dir}/capture"
    cat "${dir}/capture" >&2
    _54_report "interrupt ${phase} ${signal}: FAIL (rc=${rc}; cleanup-rc=${cleanup}; evidence=${dir})"
}

_54_prestart_failure() {
    _54_report "interrupt $1 $2: FAIL ($3)"
    return 1
}

_54_prepare() {
    local phase="$1" signal="$2" dir="$3" capture="$3/capture"
    mkdir -p -- "${dir}" || {
        _54_prestart_failure "${phase}" "${signal}" 'cannot create cell evidence directory'
        return 1
    }
    _refuse_preexisting_box 'Interrupt matrix will not touch an existing box.' || {
        _54_prestart_failure "${phase}" "${signal}" 'preexisting box refused or box query failed'
        return 1
    }
    _54_comments "${dir}/comments-before" || {
        _54_prestart_failure "${phase}" "${signal}" 'cannot snapshot issue comments'
        return 1
    }
    # Prepare evidence before forking so the observer always has a capture.
    : >"${capture}" || {
        guard_fail 'cannot create interrupt capture'
        _54_prestart_failure "${phase}" "${signal}" 'cannot create interrupt capture'
        return 1
    }
}

_54_now_ms() {
    local stamp="${EPOCHREALTIME/,/.}"
    printf '%s\n' "$((10#${stamp%.*} * 1000 + 10#${stamp#*.} / 1000))"
}

_54_record_wait() {
    local child_rc=0
    [[ -n "${_54_REAP_RESULT}" ]] || _54_REAP_RESULT=0
    # Bash returns 127 when another wait already consumed the child record.
    # That child is finished; it is not a failed or still-running cleanup.
    wait "${_54_PID}" 2>/dev/null || child_rc=$?
    [[ "${child_rc}" -ne 127 ]] || child_rc=0
    if [[ "${_54_REAP_RESULT}" -eq 124 ]]; then
        log_info "interrupt $1: killed child rc=${child_rc}"
    else
        _54_REAP_RESULT="${child_rc}"
    fi
}

# EXIT cleanup already ignores signals; keep its trap state untouched.
_54_collect_status() {
    if [[ "${_54_IN_CLEANUP:-0}" == 1 ]]; then
        _54_record_wait "$1"
        return
    fi
    local saved="" line interrupted=""
    trap -p INT TERM HUP >"${_54_W}/signals" || return 1
    while IFS= read -r line; do saved+="${line}"$'\n'; done <"${_54_W}/signals"
    trap 'interrupted=INT' INT
    trap 'interrupted=TERM' TERM
    trap 'interrupted=HUP' HUP
    # The child has exited. Defer signal exits until its wait is recorded.
    _54_record_wait "$1"
    eval "${saved}"
    if [[ -n "${interrupted}" ]]; then
        kill -s "${interrupted}" "${BASHPID}"
    fi
}

# Only reap after observing exit: wait itself has no timeout option.
_54_reap() {
    local context="$1" deadline=$((SECONDS + TIMEOUT_SHORT))
    [[ -z "${_54_REAP_RESULT}" ]] || return "${_54_REAP_RESULT}"
    while kill -0 "${_54_PID}" 2>/dev/null; do
        if ((SECONDS >= deadline)); then
            _54_REAP_RESULT=124
            guard_fail "interrupt ${context}: child reap wait deadline exceeded (pid=${_54_PID})"
            verify_stop_group "${_54_PID}" KILL || return 124
            if ! kill -0 "${_54_PID}" 2>/dev/null; then
                _54_collect_status "${context}" || return 124
            fi
            return 124
        fi
        sleep 0.05
    done
    _54_collect_status "${context}" || return 1
    return "${_54_REAP_RESULT}"
}

_54_signal() {
    local phase="$1" signal="$2" capture="$3" started="$4" signalled rc=0 observed="$1"
    signalled="$(_54_now_ms)" || return 1
    if [[ "${phase}" == assemble ]]; then
        grep -qE '^phase=(first-start|bench)$' "${capture}" || rc=$?
        if [[ "${rc}" -ne 1 ]]; then
            guard_fail "interrupt ${phase} ${signal}: assemble phase no longer confirmed; retry the cell"
            if ! kill -TERM -- "-${_54_PID}" 2>/dev/null; then :; fi
            return 1
        fi
    fi
    kill -s "${signal}" -- "-${_54_PID}" || return 1
    if [[ "${phase}" == assemble ]]; then
        rc=0
        grep -qE '^phase=(first-start|bench)$' "${capture}" || rc=$?
        if [[ "${rc}" -ne 1 ]]; then
            observed=unknown
            guard_fail "interrupt ${phase} ${signal}: phase crossed or became unreadable at signal delivery; retry the cell"
        fi
    fi
    _54_report "interrupt ${phase} ${signal}: signal-phase=${observed} signal-after-ms=$((signalled - started))"
    [[ "${observed}" == "${phase}" ]]
}

_54_finish_cell() {
    local phase="$1" signal="$2" dir="$3" child_rc="$4" expected="$5" rc="$6" missed="$7"
    local inconclusive=0
    if [[ "${phase}" == bench && "${child_rc}" -eq 3 ]]; then
        expected=3
        inconclusive=1
    elif [[ "${missed}" -eq 1 ]]; then
        guard_fail "interrupt ${phase} ${signal}: observable event missed"
        rc=1
    fi
    _54_assert "${dir}/capture" "${dir}" "${child_rc}" "${expected}" || rc=1
    _54_session_clear "${_54_PID}" || rc=1
    if [[ "${rc}" -ne 0 ]]; then
        if _54_stop_session "${_54_PID}"; then
            _54_PID=""
        else
            log_error "interrupt ${phase} ${signal}: failed to stop owned session (pid=${_54_PID}); will retry during cleanup"
        fi
        _54_failure_report "${phase}" "${signal}" "${child_rc}" "${dir}"
        return 1
    fi
    _54_PID=""
    if [[ "${inconclusive}" -eq 1 ]]; then
        cat "${dir}/capture" >&2
        _54_report "interrupt ${phase} ${signal}: INCONCLUSIVE (rc=3; cleanup-rc=0; host too busy, re-run when idle)"
        return 3
    fi
    _54_report "interrupt ${phase} ${signal}: rc=${child_rc} cleanup-rc=0 box-gone=1 home=0 tmux=0 host-new=0 posted=0 PASS"
}

_54_cell() {
    local phase="$1" signal="$2" expected="$3" dir capture rc=0 missed=0
    dir="${_54_W}/${phase}-${signal}"
    capture="${dir}/capture"
    _54_prepare "${phase}" "${signal}" "${dir}" || return 1
    local -a comment_args=()
    [[ -z "${COMMENT_TAG}" ]] || comment_args=(--comment-tag "${COMMENT_TAG}")
    local started
    started="$(_54_now_ms)"
    _54_REAP_RESULT=""
    TMPDIR="${dir}" setsid env --default-signal=INT,TERM,HUP \
        bash "${SCRIPT_DIR}/realbox.sh" --allow-real-box --repo "${REPO}" \
        --issue "${ISSUE}" --box "${BOX}" "${comment_args[@]}" 5.1 >>"${capture}" 2>&1 &
    _54_PID=$!
    if _54_event "${phase}" "${capture}"; then
        _54_signal "${phase}" "${signal}" "${capture}" "${started}" || rc=1
    else
        missed=1
        if ! kill -TERM -- "-${_54_PID}" 2>/dev/null; then :; fi
    fi
    local child_rc=0
    _54_wait || rc=1
    _54_reap "${phase} ${signal}" || child_rc=$?
    [[ "${child_rc}" -ne 124 ]] || rc=1
    _54_finish_cell "${phase}" "${signal}" "${dir}" "${child_rc}" "${expected}" "${rc}" "${missed}"
}

# Every cell runs a whole 5.1 as a child, so 5.4 also requires 5.1's tools:
# one missing there is unavailable (exit 3) before any cell starts, not a
# failed cell (issue #782).
_54_require_tools() {
    _51_require_tools || return $?
    guard_require setsid env bash distrobox just gh jq git grep cmp mktemp mkdir rm mkfifo
}

# Persist this run's matrix as one issue comment and re-read it by id
# through 5.1's helper, so the cells outlive the deleted evidence directory.
_54_publish() {
    local tag='M3 5.4 interrupt matrix' stamp host run_id cid fence='```'
    [[ "${_54_RECORD_OK}" -eq 1 ]] || { guard_fail 'a cell line is missing from the matrix record'; return 1; }
    stamp="$(date -u +%Y%m%dT%H%M%SZ)" || { guard_fail 'date failed'; return 1; }
    host="$(uname -sm)" || { guard_fail 'uname failed'; return 1; }
    run_id="m3-54-${stamp}-$$"
    [[ -z "${COMMENT_TAG}" ]] || tag="${COMMENT_TAG} ${tag}"
    {
        printf '%s (%s, run %s, head %s)\n\n%stext\nrun=%s\nhead=%s\n' "${tag}" "${host}" \
            "${run_id}" "${_54_HEAD}" "${fence}" "${run_id}" "${_54_HEAD}"
        cat -- "${_54_W}/record.txt"
        printf '%s' "${fence}"
    } >"${_54_W}/record.md" || { guard_fail 'writing the matrix record failed'; return 1; }
    cid="$(_comment_post_readback "${_54_W}/record.md" "${_54_W}/record.json")" || return 1
    _54_verify_record "${cid}" "${run_id}"
}

# The re-read comment must sit on #ISSUE and equal the posted body byte for
# byte; an unreadable answer is a mismatch, never a pass.
_54_verify_record() {
    local cid="$1" run_id="$2" on_issue posted=0
    on_issue="$(jq -r --arg iss "${ISSUE}" '.issue_url | endswith("/issues/" + $iss)' \
        "${_54_W}/record.json")" || { guard_fail "judging comment ${cid} failed"; return 1; }
    jq -j '.body' "${_54_W}/record.json" >"${_54_W}/record-read.md" \
        || { guard_fail "reading the body of comment ${cid} failed"; return 1; }
    if [[ "${on_issue}" == true ]] && cmp -s -- "${_54_W}/record.md" "${_54_W}/record-read.md"; then
        posted=1
    fi
    printf 'interrupt-matrix-record: posted=%s comment=%s run=%s head=%s\n' \
        "${posted}" "${cid}" "${run_id}" "${_54_HEAD}"
    [[ "${posted}" -eq 1 ]] \
        || { guard_fail "comment ${cid} on #${ISSUE} is not the record run ${run_id} posted, byte for byte"; return 1; }
}

item_54() {
    _54_KEEP_EVIDENCE=0
    _54_RECORD_OK=1
    _54_require_tools || return $?
    _54_HEAD="$(head_sha "${REPO_ROOT}")" \
        || { guard_fail "cannot read the full HEAD SHA of ${REPO_ROOT}"; return 1; }
    _54_W="$(mktemp -d "${TMPDIR:-/tmp}/wt-m3-54.XXXXXXXX")" || return 1
    _cleanup_push 54
    : >"${_54_W}/record.txt" || return 1
    mkfifo "${_54_W}/poll" || return 1
    exec {_54_POLL_FD}<>"${_54_W}/poll"
    local phase signal expected rc=0 cell_rc
    for phase in assemble bench; do
        for signal in INT TERM HUP; do
            case "${signal}" in INT) expected=130 ;; TERM) expected=143 ;; HUP) expected=129 ;; esac
            cell_rc=0
            _54_cell "${phase}" "${signal}" "${expected}" || cell_rc=$?
            case "${cell_rc}" in
                0) ;;
                3) rc=3 ;;
                *) rc=1; break 2 ;;
            esac
        done
    done
    # Every finished matrix is recorded; a failed record never passes.
    _54_publish || rc=1
    if [[ "${rc}" -ne 1 ]]; then
        _cleanup_pop_run || return 1
        if [[ "${rc}" -eq 0 ]]; then
            printf 'interrupt-matrix: PASS (6/6)\n'
        else
            printf 'interrupt-matrix: INCONCLUSIVE (host too busy, re-run when idle)\n'
        fi
    else
        # EXIT cleanup retries surviving sessions and records failed recovery.
        # Keep failed evidence even when the retry stops all owned processes.
        _54_KEEP_EVIDENCE=1
        if [[ -z "${_54_PID}" ]]; then
            _cleanup_drop
        fi
        printf 'interrupt-matrix: FAIL\n'
    fi
    return "${rc}"
}
