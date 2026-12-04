#!/usr/bin/env bats
load "${BATS_TEST_DIRNAME}/../helper/common"
load "${BATS_TEST_DIRNAME}/../helper/realbox_herdr_failure"
load "${BATS_TEST_DIRNAME}/../helper/interrupt_load"
bats_require_minimum_version 1.5.0

setup() {
    export HOME="${BATS_TEST_TMPDIR}/home" TMPDIR="${BATS_TEST_TMPDIR}/tmp"
    export MATRIX_STATE="${BATS_TEST_TMPDIR}/state"
    mkdir -p "${HOME}" "${TMPDIR}" "${MATRIX_STATE}/bin"
    : >"${MATRIX_STATE}/boxes"
    export FAKE_STATE_DIR="${MATRIX_STATE}"
    install -m 755 "${BATS_TEST_DIRNAME}/fixture/realbox_tool.sh" "${MATRIX_STATE}/bin/distrobox"
    install -m 755 "${BATS_TEST_DIRNAME}/fixture/realbox_tool.sh" "${MATRIX_STATE}/bin/docker"
    export DBX_CONTAINER_MANAGER=docker
    # The copied checkout is not a git work tree; the inner 5.1 asks for HEAD.
    install -m 755 "${BATS_TEST_DIRNAME}/fixture/realbox_tool.sh" "${MATRIX_STATE}/bin/git"
    install -m 755 "${BATS_TEST_DIRNAME}/fixture/realbox_matrix_just.sh" "${MATRIX_STATE}/bin/just"
    _matrix_record_gh
    _matrix_head_git
    export PATH="${MATRIX_STATE}/bin:${PATH}"
    unset XDG_CONFIG_HOME XDG_CACHE_HOME XDG_DATA_HOME
    _copy_matrix_repo
    if [[ "${WORKTOOL_STRESS:-}" == 1 ]]; then
        interrupt_load_start
        taskset -pc "${INTERRUPT_LOAD_CPU}" "${BASHPID}" >/dev/null
    fi
}

@test "#657: failed cell stop retries the surviving session and preserves failure evidence" {
    _matrix_child_stub
    # The supervisor exits, leaving a TERM-ignoring resident in its session.
    sed -i '/^sleep "${MATRIX_READY_DELAY/,$d' "${MATRIX_STATE}/child"
    cat >>"${MATRIX_STATE}/child" <<'STUB'
trap '' TERM
sleep 30 &
exit 130
STUB
    # Fail one stop at the process-group adapter, then use real signalling.
    sed -i 's/^verify_stop_group() {/_matrix_real_stop_group() {/' \
        "${MATRIX_STATE}/repo/lib/verify_run.sh"
    cat >>"${MATRIX_STATE}/repo/lib/verify_run.sh" <<'STUB'
verify_stop_group() {
    if [[ "$2" == TERM && ! -e "${MATRIX_STATE}/stop-failed" ]]; then
        touch "${MATRIX_STATE}/stop-failed"
        return 1
    fi
    _matrix_real_stop_group "$@"
}
STUB
    run "${REALBOX}" --allow-real-box 5.4
    assert_failure 1
    assert_line --partial 'failed to stop owned session (pid='
    assert_line --partial 'will retry during cleanup'
    assert_line 'interrupt-matrix: FAIL'
    local pid evidence
    read -r pid <"${MATRIX_STATE}/child.pid"
    # Observe the owned session before teardown can stop its resident.
    # shellcheck source=lib/verify_run.sh
    source "${LIB_DIR}/verify_run.sh"
    run verify_group_running "${pid}"
    assert_failure 1
    evidence=("${TMPDIR}"/wt-m3-54.*/assemble-INT/capture)
    [ -f "${evidence[0]}" ]
}

@test "#710: failed cell and failed session stops preserve manual recovery evidence" {
    _matrix_failed_cell_resident
    printf 'verify_stop_group() { return 1; }\n' \
        >>"${MATRIX_STATE}/repo/lib/verify_run.sh"
    local stderr="" pid evidence
    run --separate-stderr "${REALBOX}" --allow-real-box 5.4
    assert_failure 1
    assert_line 'interrupt-matrix: FAIL'
    refute_output --partial 'record=0 PASS'
    read -r pid <"${MATRIX_STATE}/child.pid"
    local -a records=("${TMPDIR}"/wt-m3-54.*/cleanup.pid)
    [ -f "${records[0]}" ]
    [ "$(cat "${records[0]}")" = "${pid}" ]
    evidence="${records[0]%/cleanup.pid}"
    [ -f "${evidence}/assemble-INT/capture" ]
    [[ "${stderr}" == *"[ERROR] interrupt cleanup: kept evidence=${evidence}; pid-record=${evidence}/cleanup.pid; pid=${pid}"* ]]
    [[ "${stderr}" == *"[ERROR] interrupt cleanup: surviving processes in owned session ${pid}:"* ]]
    [[ "${stderr}" == *'[ERROR] interrupt cleanup: surviving process: pid='* ]]
    [[ "${stderr}" == *'[ERROR] interrupt cleanup: manual recovery:'* ]]
}

@test "#710: unreadable negative capture check cannot pass a cell" {
    export MATRIX_REAL_GREP
    MATRIX_REAL_GREP="$(command -v grep)"
    cat >"${MATRIX_STATE}/bin/grep" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
if [[ "${1:-}" == -qE && "${2:-}" == '^cleanup-rc=[1-9]|^record=' ]]; then
    printf 'capture read failed\n' >&2
    exit 2
fi
exec "${MATRIX_REAL_GREP}" "$@"
STUB
    chmod +x "${MATRIX_STATE}/bin/grep"
    run "${REALBOX}" --allow-real-box 5.4
    assert_failure 1
    assert_line 'capture read failed'
    assert_line --partial 'interrupt assemble INT: FAIL ('
    assert_line 'interrupt-matrix: FAIL'
    refute_output --partial 'record=0 PASS'
}

@test "#710: EPERM while an owned group survives preserves recovery evidence" {
    _matrix_failed_cell_resident
    cat >>"${MATRIX_STATE}/repo/lib/realbox_interrupt.sh" <<'STUB'
kill() {
    if [[ "${1:-}" == -s && "${2:-}" == TERM ]]; then
        printf 'kill: Operation not permitted\n' >&2
        touch "${MATRIX_STATE}/kill-denied"
        return 1
    fi
    builtin kill "$@"
}
STUB
    local stderr="" pid evidence
    run --separate-stderr "${REALBOX}" --allow-real-box 5.4
    assert_failure 1
    assert_line 'interrupt-matrix: FAIL'
    [ -f "${MATRIX_STATE}/kill-denied" ]
    read -r pid <"${MATRIX_STATE}/child.pid"
    local -a records=("${TMPDIR}"/wt-m3-54.*/cleanup.pid)
    [ -f "${records[0]}" ]
    [ "$(cat "${records[0]}")" = "${pid}" ]
    evidence="${records[0]%/cleanup.pid}"
    [ -f "${evidence}/assemble-INT/capture" ]
    [[ "${stderr}" == *"[ERROR] interrupt cleanup: kept evidence=${evidence};"* ]]
    [[ "${stderr}" == *'[ERROR] interrupt cleanup: surviving process: pid='* ]]
    [[ "${stderr}" == *'[ERROR] interrupt cleanup: manual recovery:'* ]]
    refute_output --partial 'record=0 PASS'
}

@test "#710: unreadable survivor stat fails the stop and preserves manual recovery evidence" {
    _matrix_failed_cell_resident
    cat >>"${MATRIX_STATE}/repo/lib/realbox_interrupt.sh" <<'STUB'
read() {
    if [[ "$#" -eq 2 && "$1" == -r && "$2" == row ]]; then
        builtin read "$@" || return $?
        local hidden_status hidden_parent hidden_group hidden_session hidden_rest child_pid
        IFS=' ' builtin read -r hidden_status hidden_parent hidden_group hidden_session hidden_rest <<<"${row##*) }"
        if [[ -f "${MATRIX_STATE}/child.pid" ]]; then
            child_pid="$(<"${MATRIX_STATE}/child.pid")"
            if [[ "${hidden_session}" == "${child_pid}" ]]; then
                touch "${MATRIX_STATE}/stat-hidden"
                return 1
            fi
        fi
        return 0
    fi
    builtin read "$@"
}
STUB
    local stderr="" pid evidence
    run --separate-stderr "${REALBOX}" --allow-real-box 5.4
    assert_failure 1
    assert_line 'interrupt-matrix: FAIL'
    [ -f "${MATRIX_STATE}/stat-hidden" ]
    read -r pid <"${MATRIX_STATE}/child.pid"
    local -a records=("${TMPDIR}"/wt-m3-54.*/cleanup.pid)
    [ -f "${records[0]}" ]
    [ "$(cat "${records[0]}")" = "${pid}" ]
    evidence="${records[0]%/cleanup.pid}"
    [ -f "${evidence}/assemble-INT/capture" ]
    [[ "${stderr}" == *"[ERROR] interrupt cleanup: kept evidence=${evidence};"* ]]
    [[ "${stderr}" == *'[ERROR] interrupt cleanup: manual recovery:'* ]]
    refute_output --partial 'record=0 PASS'
}

_matrix_failed_cell_resident() {
    _matrix_child_stub
    sed -i '/^sleep "${MATRIX_READY_DELAY/,$d' "${MATRIX_STATE}/child"
    cat >>"${MATRIX_STATE}/child" <<'STUB'
trap '' TERM
sleep 30 &
exit 130
STUB
}

@test "5.4: every child writes into its own record directory and the tag goes into the matrix record" {
    _matrix_response_clock
    cat >"${MATRIX_STATE}/bin/setsid" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
printf '<%s>' "$@" >>"${MATRIX_STATE}/child-argv"
printf '\n' >>"${MATRIX_STATE}/child-argv"
exec /usr/bin/setsid "$@"
STUB
    chmod +x "${MATRIX_STATE}/bin/setsid"
    run "${REALBOX}" --allow-real-box --comment-tag '[codex]' 5.4
    assert_success
    run head -n 1 "$(_matrix_record_path "${lines[@]}")"
    assert_output --regexp '^\[codex\] M3 5\.4 interrupt matrix \('
    run cat "${MATRIX_STATE}/child-argv"
    assert_success
    [ "${#lines[@]}" -eq 6 ]
    local line
    for line in "${lines[@]}"; do
        [[ "${line}" == *'<--record-dir><'*'/records>'* ]]
        [[ "${line}" != *'<--comment-tag>'* ]]
    done
}

@test "5.4: every unsafe or unsuccessful herdr stop keeps the box and fails the cell" {
    _matrix_response_clock
    _herdr_failure_fixture "${REALBOX}" "${MATRIX_STATE}/bin"
    local failure
    for failure in identity exec timeout symlink regular; do
        printf "# herdr stop failure: %s\n" "${failure}" >&3
        HERDR_STOP_FAILURE="${failure}" run "${REALBOX}" --allow-real-box 5.4
        assert_failure 1
        assert_output --partial "cannot confirm the owned herdr server stopped"
        assert_line --partial "interrupt assemble INT: FAIL (rc=1; cleanup-rc=1;"
        assert_line "interrupt-matrix: FAIL"
        run grep -F 'distrobox rm' "${MATRIX_STATE}/calls.log"
        assert_failure 1
        assert_equal "$(cat "${MATRIX_STATE}/boxes")" dev
        : >"${MATRIX_STATE}/boxes"
    done
}

@test "5.4: signal-after-ms stays nonnegative when the wall clock goes backward" {
    _matrix_response_clock
    cat >>"${MATRIX_STATE}/repo/lib/realbox_interrupt.sh" <<'STUB'

_54_now_ms() {
    if [[ "${FUNCNAME[1]}" == _54_cell ]]; then
        printf '%s\n' 2000
    else
        printf '%s\n' 1000
    fi
}
STUB

    run "${REALBOX}" --allow-real-box 5.4
    assert_success
    assert_line --regexp '^interrupt assemble INT: signal-phase=assemble signal-after-ms=[0-9]+$'
}

@test "5.4: all six event-driven interrupts pass with nonzero interrupted assemble" {
    _matrix_response_clock
    export MATRIX_HERDR_SOCKET=1 DBX_CONTAINER_MANAGER=docker
    cat >"${MATRIX_STATE}/bin/docker" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
if [[ "$1" == info ]]; then printf '%s\n' name=seccomp; exit 0; fi
read -r home <"${MATRIX_STATE}/home"
socket="${home}/.config/herdr/herdr.sock"
[[ "$1" == exec && "$2" == --user && "$3" == "$(id -u):$(id -g)" && "$4" == 0000 ]]
[[ "${*:5}" == "env -u HERDR_SESSION -u HERDR_ENV HERDR_SOCKET_PATH=${socket} herdr server stop" ]]
[[ -S "${socket}" && -s "${MATRIX_STATE}/boxes" ]]
(
    cd "${socket%/*}"
    node -e 'require("net").connect("herdr.sock").resume()'
)
printf '%s\n' "${home}" >>"${MATRIX_STATE}/stopped-herdr"
STUB
    chmod +x "${MATRIX_STATE}/bin/docker"
    run --separate-stderr "${REALBOX}" --allow-real-box 5.4
    assert_success
    local phase signal code line actual='' expected=''
    [ ! -e "${HOME}/.config" ]
    for phase in assemble bench; do
        for signal in INT TERM HUP; do
            assert_line --regexp "^interrupt ${phase} ${signal}: signal-phase=${phase} signal-after-ms=[0-9]+$"
            case "${signal}" in INT) code=130 ;; TERM) code=143 ;; HUP) code=129 ;; esac
            expected+="interrupt ${phase} ${signal}: rc=${code} cleanup-rc=0 box-gone=1 home=0 herdr=0 host-new=0 record=0 PASS"$'\n'
        done
    done
    expected+='interrupt-matrix: PASS (6/6)'
    [ "${#lines[@]}" -eq 14 ]
    for line in "${lines[@]}"; do
        [[ "${line}" == *'signal-phase='* || "${line}" == 'interrupt-matrix-record: '* ]] \
            || actual+="${line}"$'\n'
    done
    assert_equal "${actual%$'\n'}" "${expected}"
    for phase in assemble bench; do
        for signal in INT TERM HUP; do
            run grep -Ec "/${phase}-${signal}/" "${MATRIX_STATE}/stopped-herdr"
            assert_success
            assert_output 1
        done
    done
    for signal in INT TERM HUP; do
        run awk -v cell="/bench-${signal}" 'index($1, cell) { print $2 }' "${MATRIX_STATE}/phases"
        assert_output $'first-start-begin\nfirst-start-end\nbench'
    done
    [ ! -s "${MATRIX_STATE}/boxes" ]
    [ ! -e "${MATRIX_STATE}/comments" ]
    run find "${TMPDIR}" -name 'wt-m3-54.*' -o -name 'tmp.*'
    assert_success
    assert_output ''
}

@test "#602: a busy-host bench cell is inconclusive and never passes the matrix" {
    _matrix_response_clock
    MATRIX_BENCH_EXIT_CELL=bench-INT MATRIX_BENCH_RC=3 \
        run "${REALBOX}" --allow-real-box 5.4
    printf '%s\n' "${output}"
    assert_failure 3
    assert_line --partial 'interrupt bench INT: INCONCLUSIVE (rc=3;'
    assert_line 'interrupt-matrix: INCONCLUSIVE (host too busy, re-run when idle)'
    refute_output --partial 'FAIL'
    refute_output --partial 'interrupt-matrix: PASS'
    assert_line --partial 'interrupt bench HUP: rc=129 cleanup-rc=0'
    [ ! -s "${MATRIX_STATE}/boxes" ]
    [ ! -e "${MATRIX_STATE}/comments" ]
    run find "${TMPDIR}" -name 'wt-m3-54.*' -o -name 'wt-m3-51.*'
    assert_success
    assert_output ''
}

@test "#602: a real bench failure after an inconclusive cell still fails the matrix" {
    _matrix_response_clock
    sed -i "/elif \[\[ \"\${phase}\" == bench \]\]; then/a\\
    if [[ \"\${TMPDIR}/\" == */bench-TERM/* ]]; then exit 1; fi" "${MATRIX_STATE}/bin/just"
    MATRIX_BENCH_EXIT_CELL=bench-INT MATRIX_BENCH_RC=3 \
        run "${REALBOX}" --allow-real-box 5.4
    assert_failure 1
    assert_line --partial 'interrupt bench INT: INCONCLUSIVE (rc=3;'
    assert_line --partial 'interrupt bench TERM: FAIL (rc=1; cleanup-rc=0; evidence='
    assert_line 'interrupt-matrix: FAIL'
    refute_output --partial 'interrupt-matrix: INCONCLUSIVE'
    refute_output --partial 'interrupt-matrix: PASS'
    [ ! -s "${MATRIX_STATE}/boxes" ]
    [ ! -e "${MATRIX_STATE}/comments" ]
}

@test "#602: an inconclusive child cannot hide missing cleanup evidence" {
    _matrix_response_clock
    sed -i "/^_51_cleanup() {/a\\
    if [[ \"\${TMPDIR}/\" == */bench-INT/* ]]; then return 0; fi" "${REALBOX}"
    MATRIX_BENCH_EXIT_CELL=bench-INT MATRIX_BENCH_RC=3 \
        run "${REALBOX}" --allow-real-box 5.4
    assert_failure 1
    assert_line --partial 'interrupt bench INT: FAIL (rc=3; cleanup-rc=missing; evidence='
    assert_line 'interrupt-matrix: FAIL'
    refute_output --partial 'interrupt bench INT: INCONCLUSIVE'
    refute_output --partial 'interrupt-matrix: PASS'
    [ -s "${MATRIX_STATE}/boxes" ]
    [ ! -e "${MATRIX_STATE}/comments" ]
}

@test "#601: bench starting during the box query cannot pass as assemble" {
    export MATRIX_CAPTURE_ROOT="${TMPDIR}"
    # Publish the box during the observer's query, after any earlier snapshot.
    cat >"${MATRIX_STATE}/publication.sed" <<'STUB'
/^    printf 'dev\\n'/i\
    if [[ "${TMPDIR}/" == */assemble-INT/* ]]; then\
        touch "${MATRIX_STATE}/publication-ready"\
        deadline=$((SECONDS + 3))\
        while [[ ! -e "${MATRIX_STATE}/query-started" ]]; do\
            if ((SECONDS >= deadline)); then exit 1; fi\
            sleep 0.01\
        done\
    fi
STUB
    sed -i -f "${MATRIX_STATE}/publication.sed" "${MATRIX_STATE}/bin/just"
    mkdir -p "${MATRIX_STATE}/original"
    mv "${MATRIX_STATE}/bin/distrobox" "${MATRIX_STATE}/original/distrobox"
    cat >"${MATRIX_STATE}/bin/distrobox" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
if [[ "$1" == list && -e "${MATRIX_STATE}/publication-ready" && ! -e "${MATRIX_STATE}/query-started" ]]; then
    touch "${MATRIX_STATE}/query-started"
    deadline=$((SECONDS + 3))
    while [[ ! -s "${MATRIX_STATE}/boxes" ]]; do
        if ((SECONDS >= deadline)); then exit 1; fi
        sleep 0.01
    done
fi
if [[ "$1" == list ]]; then
    rc=0
    listing="$("${MATRIX_STATE}/original/distrobox" "$@")" || rc=$?
    # Inject from the returned snapshot, including a box published mid-query.
    if [[ "${rc}" -eq 0 && "${listing}" == *' | dev | '* ]]; then
        for capture in "${MATRIX_CAPTURE_ROOT}"/wt-m3-54.*/assemble-INT/capture; do
            printf 'phase=bench\n' >>"${capture}"
        done
    fi
    printf '%s\n' "${listing}"
    exit "${rc}"
fi
exec "${MATRIX_STATE}/original/distrobox" "$@"
STUB
    chmod +x "${MATRIX_STATE}/bin/distrobox"
    run "${REALBOX}" --allow-real-box 5.4
    [ -e "${MATRIX_STATE}/query-started" ]
    assert_failure 1
    assert_line --partial 'interrupt assemble INT: observable event missed'
    assert_line 'interrupt-matrix: FAIL'
    refute_output --partial 'signal-phase=assemble'
    refute_output --partial 'record=0 PASS'
    [ ! -s "${MATRIX_STATE}/boxes" ]
}

@test "#1241: a box query returning after the observation deadline cannot trigger the cell signal" {
    sed -i 's/^guard_box_exists() {/fixture_guard_box_exists() {/' "${MATRIX_STATE}/repo/lib/guard.sh"
    cat >>"${MATRIX_STATE}/repo/lib/realbox_interrupt.sh" <<'STUB'

guard_box_exists() {
    fixture_guard_box_exists "$@" || return $?
    if [[ -n "${_54_PID}" && ! -e "${MATRIX_STATE}/late-query" ]]; then
        touch "${MATRIX_STATE}/late-query"
        SECONDS=$((SECONDS + TIMEOUT_LONG + 1))
    fi
}

kill() {
    if [[ "${1:-}" == -s && "${2:-}" == INT ]]; then
        printf 'fixture: delivered cell INT\n' >&2
    fi
    builtin kill "$@"
}
STUB
    run "${REALBOX}" --allow-real-box 5.4
    [ -e "${MATRIX_STATE}/late-query" ]
    refute_output --partial 'fixture: delivered cell INT'
    assert_failure 1
    assert_line --partial 'interrupt assemble INT: observable event missed'
    assert_line 'interrupt-matrix: FAIL'
    [ ! -s "${MATRIX_STATE}/boxes" ]
}

_matrix_expire_before_signal() {
    export MATRIX_LATE_PHASE="$1"
    local lib="${MATRIX_STATE}/repo/lib/realbox_interrupt.sh"
    # Advance the supervisor clock after observation succeeds.
    sed -i "/^    signalled=/a\\
    if [[ \"\${phase}\" == \"\${MATRIX_LATE_PHASE}\" ]]; then\\
        SECONDS=\"\${deadline}\"\\
    fi" "${lib}"
    cat >>"${lib}" <<'STUB'

kill() {
    if [[ "${1:-}" == -s && "${2:-}" == INT && "${phase:-}" == "${MATRIX_LATE_PHASE}" ]]; then
        printf 'fixture: delivered %s cell INT\n' "${phase}" >&2
    fi
    builtin kill "$@"
}
STUB
    run "${REALBOX}" --allow-real-box 5.4
    refute_output --partial "fixture: delivered $1 cell INT"
    assert_failure 1
    assert_line --partial "interrupt $1 INT: observation deadline exceeded"
    assert_line 'interrupt-matrix: FAIL'
    [ ! -s "${MATRIX_STATE}/boxes" ]
}

@test "#1241: an assemble event expiring before delivery cannot trigger the cell signal" {
    _matrix_expire_before_signal assemble
}

@test "#1241: a bench event expiring before delivery cannot trigger the cell signal" {
    _matrix_expire_before_signal bench
}

@test "#601: bench observed immediately before signalling refuses the assemble signal" {
    _matrix_response_clock
    sed -i '/^_54_now_ms() {/a\
    if [[ -s "${MATRIX_STATE}/boxes" ]]; then\
        printf "phase=bench\\n" >>"${_54_W}/assemble-INT/capture"\
    fi' "${MATRIX_STATE}/repo/lib/realbox_interrupt.sh"
    run "${REALBOX}" --allow-real-box 5.4
    assert_failure 1
    assert_line --partial 'assemble phase no longer confirmed; rerun the matrix: just test realbox --allow-real-box 5.4'
    assert_line 'interrupt-matrix: FAIL'
    refute_output --partial 'signal-phase=assemble'
    refute_output --partial 'record=0 PASS'
    [ ! -s "${MATRIX_STATE}/boxes" ]
}

@test "#601: a bench transition at signal delivery fails with an unknown signal phase" {
    _matrix_response_clock
    cat >>"${MATRIX_STATE}/repo/lib/realbox_interrupt.sh" <<'STUB'

# Inject the transition at delivery, after the last observer check.
kill() {
    if [[ "${1:-}" == -s && "${2:-}" == INT ]]; then
        printf 'phase=bench\n' >>"${_54_W}/assemble-INT/capture"
    fi
    builtin kill "$@"
}
STUB
    run "${REALBOX}" --allow-real-box 5.4
    assert_failure 1
    assert_line --regexp '^interrupt assemble INT: signal-phase=unknown signal-after-ms=[0-9]+$'
    assert_line --partial 'phase crossed or became unreadable at signal delivery; rerun the matrix: just test realbox --allow-real-box 5.4'
    assert_line --partial 'interrupt assemble INT: FAIL (rc=130; cleanup-rc=0; evidence='
    assert_line 'interrupt-matrix: FAIL'
    refute_output --partial 'signal-phase=assemble'
    refute_output --partial 'record=0 PASS'
    [ ! -s "${MATRIX_STATE}/boxes" ]
}

@test "5.4: any cell cleanup failure fails the matrix" {
    _matrix_response_clock
    cat >"${MATRIX_STATE}/bin/distrobox" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
if [[ "$1" == rm && "${XDG_DATA_HOME}" == *"${MATRIX_FAIL_CELL}"* ]]; then
    exit 1
fi
exec "${MATRIX_STATE}/original/distrobox" "$@"
STUB
    # Preserve the basename used by the tool fixture to dispatch.
    mkdir -p "${MATRIX_STATE}/original"
    install -m 755 "${BATS_TEST_DIRNAME}/fixture/realbox_tool.sh" "${MATRIX_STATE}/original/distrobox"
    local phase signal
    for phase in assemble bench; do
        for signal in INT TERM HUP; do
            export MATRIX_FAIL_CELL="${phase}-${signal}"
            : >"${MATRIX_STATE}/boxes"
            run "${REALBOX}" --allow-real-box 5.4
            assert_failure 1
            assert_line --partial "interrupt ${phase} ${signal}: FAIL (rc=1; cleanup-rc=1; evidence="
            assert_line 'interrupt-matrix: FAIL'
            refute_output --partial 'interrupt-matrix: PASS'
            [ -s "${MATRIX_STATE}/boxes" ]
        done
    done
}

_copy_matrix_repo() {
    local repo="${MATRIX_STATE}/repo"
    mkdir -p "${repo}"
    cp -a "${REPO_ROOT}/script" "${REPO_ROOT}/lib" "${REPO_ROOT}/box" "${repo}/"
    REALBOX="${repo}/script/verify/realbox.sh"
    sed -i 's/TIMEOUT_LONG=1800/TIMEOUT_LONG=8/; s/TIMEOUT_SHORT=180/TIMEOUT_SHORT=3/' "${REALBOX}"
}

@test "5.4: a copy without signal forwarding turns the interrupt cell red" {
    _copy_matrix_repo
    _matrix_response_clock
    local stop_call="verify_stop_group \"\${monitor}\" \"\${signal}\" || rc=1"
    grep -qF -- "${stop_call}" "${MATRIX_STATE}/repo/lib/verify_run.sh"
    sed -i "s/verify_stop_group \"\${monitor}\" \"\${signal}\" || rc=1/if [[ \"\${TMPDIR}\" != *\"\${FORWARDING_DEGRADE_CELL}\"* ]]; then verify_stop_group \"\${monitor}\" \"\${signal}\" || rc=1; fi/" "${MATRIX_STATE}/repo/lib/verify_run.sh"
    run grep -qF -- "    ${stop_call}" "${MATRIX_STATE}/repo/lib/verify_run.sh"
    assert_failure 1
    # Stress mode slows every interrupted child's cleanup past the unit deadline.
    local delay=0
    if [[ "${WORKTOOL_STRESS:-}" == 1 ]]; then delay=3.5; fi
    export MATRIX_CLEANUP_DELAY="${delay}"
    sed -i "/^_51_cleanup() {/a\\    if [[ \"\${MATRIX_CLEANUP_DELAY}\" != 0 ]]; then sleep \"\${MATRIX_CLEANUP_DELAY}\"; fi" "${REALBOX}"
    printf '# 5.4 forwarding: injected cleanup delay=%s s per cell\n' "${MATRIX_CLEANUP_DELAY}" >&3
    local phase signal
    for phase in assemble bench; do
        for signal in INT TERM HUP; do
            export FORWARDING_DEGRADE_CELL="${phase}-${signal}"
            # An unconfirmed stop retains the cell's box for manual recovery.
            : >"${MATRIX_STATE}/boxes"
            run "${REALBOX}" --allow-real-box 5.4
            assert_failure 1
            assert_line --partial "interrupt ${phase} ${signal}: FAIL ("
            assert_line 'interrupt-matrix: FAIL'
            refute_output --partial 'interrupt-matrix: PASS'
            # The degraded cell is red for its unforwarded signal, not for time.
            assert_line --partial 'verify_run: group stop unconfirmed'
            refute_output --partial 'interrupt response deadline exceeded'
        done
    done
    # Healthy cleanup, however slow, never advances the response clock.
    assert_equal "$(cat "${MATRIX_STATE}/clock")" 0
}

# Replace Bash's clock only inside the copy's interrupt response wait
# (_54_wait). Observation and reap deadlines keep real time; the response
# clock moves only when a fixture ticks it, never during healthy cleanup.
_matrix_response_clock() {
    local lib="${MATRIX_STATE}/repo/lib/realbox_interrupt.sh" clock_expression
    printf '0\n' >"${MATRIX_STATE}/clock"
    clock_expression="\$(<\"\${MATRIX_STATE}/clock\")"
    sed -i "/^_54_wait() {/,/^}/ s|SECONDS|${clock_expression}|g" "${lib}"
    run grep -cF -- "${clock_expression}" "${lib}"
    assert_output 2
}

@test "5.4: a child outliving the interrupt response deadline fails its cell" {
    _matrix_response_clock
    # The first cell's cleanup advances logical time until it is stopped;
    # ticking continuously trips the deadline wherever the wait computed it.
    cat >"${MATRIX_STATE}/stall" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
fallback=$((SECONDS + 10))
while ((SECONDS < fallback)); do
    read -r now <"${MATRIX_STATE}/clock"
    printf '%s\n' "$((now + 1))" >"${MATRIX_STATE}/clock.next"
    mv -f -- "${MATRIX_STATE}/clock.next" "${MATRIX_STATE}/clock"
    sleep 0.05
done
printf 'matrix stall fallback deadline exceeded\n' >&2
exit 1
STUB
    sed -i "/^_51_cleanup() {/a\\    if [[ \"\${TMPDIR}\" == */assemble-INT* ]]; then bash \"\${MATRIX_STATE}/stall\"; fi" "${REALBOX}"
    run "${REALBOX}" --allow-real-box 5.4
    assert_failure 1
    assert_line --partial 'interrupt response deadline exceeded; stopping owned session'
    assert_line --partial 'interrupt assemble INT: FAIL (rc='
    assert_line 'interrupt-matrix: FAIL'
    refute_output --partial 'interrupt-matrix: PASS'
    refute_output --partial 'matrix stall fallback deadline exceeded'
    (( $(cat "${MATRIX_STATE}/clock") >= 3 ))
}

@test "5.4: a copy without cleanup turns every corresponding cell red" {
    _copy_matrix_repo
    _matrix_response_clock
    sed -i "/^_51_cleanup() {/a\\    if [[ \"\${TMPDIR}\" == *\"\${CLEANUP_DEGRADE_CELL}\"* ]]; then return 0; fi" "${REALBOX}"
    local phase signal code
    for phase in assemble bench; do
        for signal in INT TERM HUP; do
            export CLEANUP_DEGRADE_CELL="${phase}-${signal}"
            : >"${MATRIX_STATE}/boxes"
            case "${signal}" in INT) code=130 ;; TERM) code=143 ;; HUP) code=129 ;; esac
            run "${REALBOX}" --allow-real-box 5.4
            assert_failure 1
            assert_line --partial "interrupt ${phase} ${signal}: FAIL (rc=${code}; cleanup-rc=missing; evidence="
            assert_line 'interrupt-matrix: FAIL'
            refute_output --partial 'interrupt-matrix: PASS'
            [ -s "${MATRIX_STATE}/boxes" ]
            local box_home
            read -r box_home <"${MATRIX_STATE}/home"
            [ -d "${box_home}/.config/herdr" ]
        done
    done
}

@test "#782: a tool only the inner 5.1 needs is unavailable before any cell starts" {
    local tool absent
    for tool in sha256sum find; do
        _copy_matrix_repo
        absent="${tool}_absent_782"
        # Only the copy's 5.1 tool check names the missing tool, as if it
        # were absent from PATH; 5.4's own checks and the child share it.
        sed -i "/^_51_require_tools() {/,/^}/ s/ ${tool} / ${absent} /" "${REALBOX}"
        run grep -c -- "${absent}" "${REALBOX}"
        assert_output 1
        run "${REALBOX}" --allow-real-box 5.4
        assert_failure 3
        assert_line "[UNAVAILABLE] realbox.sh: ${absent} not found on PATH"
        refute_output --partial '[FAIL]'
        refute_output --partial 'interrupt '
        [ ! -e "${MATRIX_STATE}/calls.log" ]
        [ ! -s "${MATRIX_STATE}/boxes" ]
        run find "${TMPDIR}" -mindepth 1 -print
        assert_success
        assert_output ''
    done
}

@test "5.4: an unavailable capture fails before waiting for an interrupt event" {
    # Inject a filesystem failure at the external mkdir seam.
    cat >"${MATRIX_STATE}/bin/mkdir" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
/bin/mkdir "$@"
for dir in "$@"; do
    case "${dir}" in
        */wt-m3-54.*/*) /bin/mkdir "${dir}/capture" ;;
    esac
done
STUB
    chmod +x "${MATRIX_STATE}/bin/mkdir"

    run "${REALBOX}" --allow-real-box 5.4
    assert_failure 1
    assert_line --partial 'cannot create interrupt capture'
    assert_line 'interrupt assemble INT: FAIL (cannot create interrupt capture)'
    assert_line 'interrupt-matrix: FAIL'
    refute_output --partial 'observable event missed'
    refute_output --partial 'interrupt-matrix: PASS'
    [ ! -s "${MATRIX_STATE}/boxes" ]
    [ ! -e "${MATRIX_STATE}/home" ]
    [ ! -e "${MATRIX_STATE}/comments" ]
}

teardown() {
    interrupt_load_stop
    _matrix_stop_child
}

_matrix_stop_child() {
    local pid
    if [[ -f "${MATRIX_STATE}/child.pid" ]]; then
        read -r pid <"${MATRIX_STATE}/child.pid"
        # shellcheck source=lib/verify_run.sh
        source "${LIB_DIR}/verify_run.sh"
        verify_stop_group "${pid}" TERM
    fi
}

_matrix_child_stub() {
    export SIGNAL_STATE="${MATRIX_STATE}"
    cat >"${MATRIX_STATE}/child" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
# A killed supervisor cannot close inherited test descriptors for us.
exec </dev/null >/dev/null 2>&1
for path in /proc/$$/fd/*; do
    fd="${path##*/}"
    if ((fd > 2)); then exec {fd}>&-; fi
done
deadline=$((SECONDS + 10))
stop_sleep() {
    if [[ -n "${!:-}" ]] && ! kill "$!" 2>/dev/null; then
        : # The background sleep may already have exited.
    fi
}
trap 'stop_sleep; exit 143' TERM
printf '%s\n' "$$" >"${SIGNAL_STATE}/child.pid"
sleep "${MATRIX_READY_DELAY:-0}"
touch "${SIGNAL_STATE}/ready"
while ((SECONDS < deadline)); do sleep 0.1 & wait "$!"; done
printf 'matrix child lifetime wait deadline exceeded\n' >&2
exit 1
STUB
    cat >"${MATRIX_STATE}/bin/setsid" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
exec /usr/bin/setsid bash "${MATRIX_STATE}/child"
STUB
    chmod +x "${MATRIX_STATE}/bin/setsid"
}

@test "5.4: outer interruption records the stopped child's nonzero status" {
    _matrix_child_stub
    run node "${BATS_TEST_DIRNAME}/fixture/verify_signal.js" TERM bash \
        "${REALBOX}" --allow-real-box 5.4
    printf '%s\n' "${output}"
    assert_success
    assert_line 'rc=143'
    refute_output --partial 'No record of process'
    assert_line '[INFO] interrupt cleanup: stopped child rc=143 (expected after termination)'
    [ ! -s "${MATRIX_STATE}/boxes" ]
    [ ! -e "${MATRIX_STATE}/comments" ]
}

@test "5.4: outer interruption during a box query keeps cleanup in the owning shell" {
    _matrix_child_stub
    sed -i '/^touch /d' "${MATRIX_STATE}/child"
    # Force the fork window before Bash resets inherited EXIT/TERM handlers.
    # Keep the pipeline producer alive until the driver signals the whole group.
    sed -i '/^    local _st=/a\\    printf "exit-shell=%s subshell=%s child=%s\\n" "${BASHPID}" "${BASH_SUBSHELL}" "${_54_PID}" >>"${MATRIX_STATE}/exits"' "${REALBOX}"
    cat >>"${MATRIX_STATE}/repo/lib/guard.sh" <<'STUB'
_matrix_list() {
    if [[ -n "${_54_PID:-}" ]]; then
        trap _on_exit EXIT
        trap 'exit 143' TERM
        touch "${SIGNAL_STATE}/ready"
        sleep 0.5
    fi
    printf '%s\n' "$1"
}
STUB
    sed -i 's/printf.*"${_out}" | awk/_matrix_list "${_out}" | awk/' "${MATRIX_STATE}/repo/lib/guard.sh"
    run node "${BATS_TEST_DIRNAME}/fixture/verify_signal.js" TERM bash \
        "${REALBOX}" --allow-real-box 5.4
    printf '%s\n' "${output}"
    cat "${MATRIX_STATE}/exits"
    assert_success
    assert_line 'rc=143'
    assert_line '[INFO] interrupt cleanup: stopped child rc=143 (expected after termination)'
    refute_output --partial 'not a child of this shell'
    refute_output --partial 'No record of process'
    refute_output --partial 'No such file or directory'
}

@test "5.4: outer interruption after child exit reuses its recorded status" {
    _matrix_child_stub
    # Let the child finish before the driver interrupts the capture validation.
    sed -i 's/^touch .*/exit 143/' "${MATRIX_STATE}/child"
    sed -i "/^_54_assert() {/a\\    touch '${SIGNAL_STATE}/ready'; sleep 0.5" "${MATRIX_STATE}/repo/lib/realbox_interrupt.sh"
    cat >>"${MATRIX_STATE}/repo/lib/guard.sh" <<'STUB'
wait() {
    local rc=0
    builtin wait "$@" || rc=$?
    printf '%s\n' "${rc}" >>"${MATRIX_STATE}/waits"
    return "${rc}"
}
STUB
    run node "${BATS_TEST_DIRNAME}/fixture/verify_signal.js" TERM bash \
        "${REALBOX}" --allow-real-box 5.4
    assert_success
    assert_line 'rc=143'
    assert_line '[INFO] interrupt cleanup: stopped child rc=143 (expected after termination)'
    run cat "${MATRIX_STATE}/waits"
    assert_output '143'
}

@test "5.4: outer interruption during status collection records the child before cleanup" {
    _matrix_child_stub
    # Interrupt the wait handoff after the child has already exited.
    sed -i 's/^touch .*/exit 143/' "${MATRIX_STATE}/child"
    cat >>"${MATRIX_STATE}/repo/lib/guard.sh" <<'STUB'
wait() {
    local rc=0
    touch "${SIGNAL_STATE}/ready"
    sleep 0.5
    builtin wait "$@" || rc=$?
    printf '%s\n' "${rc}" >>"${MATRIX_STATE}/waits"
    return "${rc}"
}
STUB
    run node "${BATS_TEST_DIRNAME}/fixture/verify_signal.js" TERM bash \
        "${REALBOX}" --allow-real-box 5.4
    assert_success
    assert_line 'rc=143'
    assert_line '[INFO] interrupt cleanup: stopped child rc=143 (expected after termination)'
    run cat "${MATRIX_STATE}/waits"
    assert_output '143'
}

@test "5.4: killed supervisor leaves no child holding the test pipe" {
    export MATRIX_READY_DELAY=6
    _matrix_child_stub
    local started="${SECONDS}"
    run node "${BATS_TEST_DIRNAME}/fixture/verify_signal.js" TERM bash \
        "${REALBOX}" --allow-real-box 5.4
    assert_failure
    assert_output --partial 'timeout-phase=ready'
    assert_output --partial 'worker-status=unknown'
    local pid path target parent group session state rest row
    read -r pid <"${MATRIX_STATE}/child.pid"
    # Inspect before teardown can signal the orphan. Bash may keep its script fd.
    for path in /proc/"${pid}"/fd/*; do
        if ! target="$(readlink "${path}")"; then continue; fi
        [[ "${target}" != pipe:* ]]
    done
    # shellcheck source=lib/verify_run.sh
    source "${LIB_DIR}/verify_run.sh"
    while verify_group_running "${pid}" && ((SECONDS - started < 14)); do
        sleep 0.05
    done
    run verify_group_running "${pid}"
    assert_failure 1
    [ "$((SECONDS - started))" -lt 14 ]
    # Include descendants in other process groups within the child's session.
    for path in /proc/[0-9]*/stat; do
        if ! IFS= read -r row 2>/dev/null <"${path}"; then continue; fi
        read -r state parent group session rest <<<"${row##*) }"
        if [[ "${session}" == "${pid}" && "${parent}" == 1 ]]; then
            [[ "${state}" == Z || "${state}" == X ]]
        fi
    done
}

@test "5.4: a preexisting box reports the refused cell and remains untouched" {
    printf 'dev\n' >"${MATRIX_STATE}/boxes"
    run "${REALBOX}" --allow-real-box 5.4
    assert_failure 1
    assert_line 'interrupt assemble INT: FAIL (preexisting box refused or box query failed)'
    assert_line 'interrupt-matrix: FAIL'
    assert_equal "$(cat "${MATRIX_STATE}/boxes")" dev
    [ ! -e "${MATRIX_STATE}/home" ]
    [ ! -e "${MATRIX_STATE}/comments" ]
}

@test "5.4: a record file left by the interrupted 5.1 fails the cell even with successful cleanup" {
    _matrix_response_clock
    mkdir -p "${MATRIX_STATE}/original"
    install -m 755 "${BATS_TEST_DIRNAME}/fixture/realbox_matrix_just.sh" "${MATRIX_STATE}/original/just"
    cat >"${MATRIX_STATE}/bin/just" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
if [[ "${2:-}" == assemble ]]; then
    # TMPDIR here may sit inside the child's scratch; the cell directory is above it.
    cell="${TMPDIR%%/wt-m3-51.*}"
    mkdir -p "${cell}/records"
    : >"${cell}/records/m3-51-20261201T000000Z-1.record"
fi
exec "${MATRIX_STATE}/original/just" "$@"
STUB
    run "${REALBOX}" --allow-real-box 5.4
    assert_failure 1
    assert_line --partial 'interrupt assemble INT: FAIL (rc=130; cleanup-rc=0; evidence='
    assert_line 'interrupt-matrix: FAIL'
    refute_output --partial 'interrupt-matrix: PASS'
    [ ! -s "${MATRIX_STATE}/boxes" ]
}

@test "5.4: a record capture line fails the cell even without a record file" {
    _matrix_response_clock
    mkdir -p "${MATRIX_STATE}/original"
    install -m 755 "${BATS_TEST_DIRNAME}/fixture/realbox_matrix_just.sh" "${MATRIX_STATE}/original/just"
    cat >"${MATRIX_STATE}/bin/just" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
if [[ "${2:-}" == assemble ]]; then
    echo 'record=/nowhere run=x head=y' >&2
fi
exec "${MATRIX_STATE}/original/just" "$@"
STUB
    run "${REALBOX}" --allow-real-box 5.4
    assert_failure 1
    assert_line 'record=/nowhere run=x head=y'
    assert_line --partial 'interrupt assemble INT: FAIL (rc=130; cleanup-rc=0; evidence='
    assert_line 'interrupt-matrix: FAIL'
    refute_output --partial 'interrupt-matrix: PASS'
    [ ! -s "${MATRIX_STATE}/boxes" ]
    [ ! -e "${MATRIX_STATE}/comments" ]
}

@test "5.4: a missing observable event fails within the unit deadline" {
    _matrix_child_stub
    sed -i 's/SECONDS + 10/SECONDS + 30/' "${MATRIX_STATE}/child"
    local started="${SECONDS}"
    run timeout --kill-after=1 12 "${REALBOX}" --allow-real-box 5.4
    assert_failure 1
    assert_line --partial 'interrupt assemble INT: observable event missed'
    assert_line 'interrupt-matrix: FAIL'
    [ "$((SECONDS - started))" -lt 12 ]
}

@test "5.4: a failed observer cannot leave the cell waiting forever for its child" {
    _matrix_child_stub
    sed -i "s/^trap .* TERM$/trap '' TERM/" "${MATRIX_STATE}/child"
    # The ready marker follows the TERM trap; an immediate observer failure
    # could signal the child before it installs that trap and miss the test.
    cat >>"${MATRIX_STATE}/repo/lib/realbox_interrupt.sh" <<'STUB'
_54_poll() {
    local deadline=$((SECONDS + 2))
    while [[ ! -e "${MATRIX_STATE}/ready" ]]; do
        if ((SECONDS >= deadline)); then
            printf 'fixture: child did not become ready\n' >&2
            return 1
        fi
        sleep 0.05
    done
    printf 'fixture: TERM-ignoring child ready\n' >&2
    return 1
}
STUB
    run timeout --kill-after=1 8 "${REALBOX}" --allow-real-box 5.4
    assert_failure 1
    assert_line 'fixture: TERM-ignoring child ready'
    refute_output --partial 'fixture: child did not become ready'
    assert_line --partial 'interrupt assemble INT: child reap wait deadline exceeded'
    assert_line 'interrupt-matrix: FAIL'
    local pid
    read -r pid <"${MATRIX_STATE}/child.pid"
    # shellcheck source=lib/verify_run.sh
    source "${LIB_DIR}/verify_run.sh"
    run verify_group_running "${pid}"
    assert_failure 1
}

@test "5.4: outer cleanup bounds the wait for a TERM-ignoring child" {
    _matrix_child_stub
    sed -i "s/^trap .* TERM$/trap '' TERM/" "${MATRIX_STATE}/child"
    run node "${BATS_TEST_DIRNAME}/fixture/verify_signal.js" TERM bash \
        "${REALBOX}" --allow-real-box 5.4
    assert_success
    assert_line 'rc=1'
    assert_line --partial 'interrupt cleanup: child reap wait deadline exceeded'
}

@test "5.4: TERM at the EXIT handoff still completes bounded outer cleanup" {
    _matrix_child_stub
    sed -i "s/^trap .* TERM$/trap '' TERM/" "${MATRIX_STATE}/child"
    # Pin a second TERM to entry into EXIT cleanup, before its first command.
    sed -i "/^_on_exit() {/a\    builtin kill -TERM \"\${BASHPID}\"" "${REALBOX}"
    run node "${BATS_TEST_DIRNAME}/fixture/verify_signal.js" TERM bash \
        "${REALBOX}" --allow-real-box 5.4
    printf '%s\n' "${output}"
    assert_success
    assert_line 'rc=1'
    assert_line --partial 'interrupt cleanup: child reap wait deadline exceeded'
}

@test "5.4: outer cleanup accepts a child already reaped before status collection" {
    _matrix_child_stub
    # Consume the child's saved status in POSIX mode so the second wait sees
    # a real unknown PID. POSIX wait also sweeps notified dead jobs; retain
    # that stress on cleanup without fabricating a wait status.
    cat >>"${MATRIX_STATE}/repo/lib/guard.sh" <<'STUB'
wait() {
    local -
    local rc=0
    set -o posix
    builtin wait "$@" || rc=$?
    rc=0
    builtin wait "$@" || rc=$?
    printf '%s\n' "${rc}" >"${MATRIX_STATE}/reaped-wait"
    return "${rc}"
}
STUB
    run node "${BATS_TEST_DIRNAME}/fixture/verify_signal.js" TERM bash \
        "${REALBOX}" --allow-real-box 5.4
    printf '%s\n' "${output}"
    assert_success
    assert_line 'rc=143'
    refute_output --partial 'not a child of this shell'
    refute_output --partial 'No record of process'
    refute_output --partial 'stopped child rc=127'
    [ "$(cat "${MATRIX_STATE}/reaped-wait")" = 127 ]
    run find "${TMPDIR}" -name 'wt-m3-54.*'
    assert_success
    assert_output ''
}

@test "5.4: an unavailable wait record at EXIT entry cannot skip outer cleanup" {
    _matrix_child_stub
    sed -i "s/^trap .* TERM$/trap '' TERM/" "${MATRIX_STATE}/child"
    # Pin Bash's unknown-child status (127) to the EXIT entry. Consume a
    # real child's saved status first; do not manufacture its return code.
    cat >>"${MATRIX_STATE}/repo/lib/guard.sh" <<'STUB'
true &
REAPED_FOREGROUND_PID=$!
builtin wait "${REAPED_FOREGROUND_PID}"
builtin wait
STUB
    sed -i "/^_on_exit() {/a\    builtin wait \"\${REAPED_FOREGROUND_PID}\"" "${REALBOX}"
    run node "${BATS_TEST_DIRNAME}/fixture/verify_signal.js" TERM bash \
        "${REALBOX}" --allow-real-box 5.4
    printf '%s\n' "${output}"
    assert_success
    assert_line 'rc=1'
    assert_line --partial 'interrupt cleanup: child reap wait deadline exceeded'
}

@test "5.4: matrix fixture residents expire without supervisor signals" {
    local phase
    for phase in assemble bench; do
        mkdir -p "${TMPDIR}/assemble-INT/cell"
        run timeout --kill-after=1 5 env MATRIX_FIXTURE_TIMEOUT=1 \
            TMPDIR="${TMPDIR}/assemble-INT/cell" bash \
            "${BATS_TEST_DIRNAME}/fixture/realbox_matrix_just.sh" --yes "${phase}" "${HOME}/box"
        assert_failure 1
        assert_line --partial "matrix fixture ${phase}: resident wait deadline exceeded"
    done
}

@test "#1240: outer initialization failures report the matrix verdict and reason" {
    cat >>"${MATRIX_STATE}/repo/lib/realbox_interrupt.sh" <<'STUB'
mktemp() {
    local dir
    if [[ "${*: -1}" == */wt-m3-54.* ]]; then
        if [[ "${MATRIX_INIT_FAULT}" == directory ]]; then return 1; fi
        dir="$(command mktemp "$@")" || return 1
        if [[ "${MATRIX_INIT_FAULT}" == record ]]; then
            mkdir -- "${dir}/record.txt" || return 1
        fi
        printf '%s\n' "${dir}"
        return 0
    fi
    command mktemp "$@"
}

mkfifo() {
    if [[ "${MATRIX_INIT_FAULT}" == fifo && "$1" == */wt-m3-54.*/poll ]]; then
        return 1
    fi
    command mkfifo "$@"
}
STUB
    local fault reason stderr=""
    for fault in directory record fifo; do
        case "${fault}" in
            directory) reason='cannot create matrix evidence directory' ;;
            record) reason='cannot initialize matrix record' ;;
            fifo) reason='cannot create matrix polling FIFO' ;;
        esac
        MATRIX_INIT_FAULT="${fault}" run --separate-stderr "${REALBOX}" --allow-real-box 5.4
        assert_failure 1
        assert_output --regexp $'(^|\n)interrupt-matrix: FAIL(\n|$)'
        [[ "${stderr}" == *"${reason}"* ]]
        refute_output --partial 'interrupt assemble'
        refute_output --partial 'interrupt-matrix-record:'
        run find "${TMPDIR}" -name 'wt-m3-54.*'
        assert_success
        assert_output ''
    done
}

@test "#1221: outer cleanup failure preserves completed matrix results" {
    _matrix_response_clock
    cat >"${MATRIX_STATE}/bin/rm" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
target="${*: -1}"
if [[ "${target##*/}" == wt-m3-54.* ]]; then exit 1; fi
exec /bin/rm "$@"
STUB
    chmod +x "${MATRIX_STATE}/bin/rm"
    run "${REALBOX}" --allow-real-box 5.4
    assert_failure 1
    assert_line --partial 'interrupt bench HUP: rc=129 cleanup-rc=0'
    assert_line 'interrupt-matrix: FAIL'
    assert_output --partial 'cannot remove matrix evidence directory'
    refute_output --partial 'interrupt-matrix: PASS'
    _matrix_assert_recorded_cells 'interrupt bench HUP: rc=129 cleanup-rc=0' "${lines[@]}"
}

@test "#641: first-start transition at signal delivery never passes as assemble" {
    cat >>"${MATRIX_STATE}/repo/lib/realbox_interrupt.sh" <<'STUB'

kill() {
    if [[ "${1:-}" == -s && "${2:-}" == INT ]]; then
        printf 'phase=first-start\n' >>"${_54_W}/assemble-INT/capture"
    fi
    builtin kill "$@"
}
STUB
    run "${REALBOX}" --allow-real-box 5.4
    assert_failure 1
    assert_line --regexp '^interrupt assemble INT: signal-phase=unknown signal-after-ms=[0-9]+$'
    assert_line 'interrupt-matrix: FAIL'
    refute_output --partial 'signal-phase=assemble'
    [ ! -s "${MATRIX_STATE}/boxes" ]
}

# Exercise EXIT cleanup while the public supervisor still owns a live cell.
_matrix_cleanup_fault() {
    _matrix_child_stub
    sed -i "s/^trap .* TERM$/trap '' TERM/" "${MATRIX_STATE}/child"
    sed -i "/^touch /i\\    printf \"resident-ready\\\\n\" >>\"\${TMPDIR}/capture\"" "${MATRIX_STATE}/child"
    # Simulate undelivered signals at the adapter, with an independent result.
    printf 'verify_stop_group() { return %s; }\n' "$1" \
        >>"${MATRIX_STATE}/repo/lib/verify_run.sh"
}

_matrix_assert_recovery() {
    local pid evidence survivor diagnostics="$1"
    local -a records
    read -r pid <"${MATRIX_STATE}/child.pid"
    survivor="${pid}"
    if [[ -f "${MATRIX_STATE}/resident.pid" ]]; then
        read -r survivor <"${MATRIX_STATE}/resident.pid"
    fi
    records=("${TMPDIR}"/wt-m3-54.*/cleanup.pid)
    [ -f "${records[0]}" ]
    [ "$(cat "${records[0]}")" = "${pid}" ]
    evidence="${records[0]%/cleanup.pid}"
    [ "$(cat "${evidence}/assemble-INT/capture")" = resident-ready ]
    kill -0 "${survivor}"
    [[ "${diagnostics}" == *"kept evidence=${evidence};"* ]]
    [[ "${diagnostics}" == *"pid-record=${evidence}/cleanup.pid;"* ]]
    [[ "${diagnostics}" == *"surviving process: pid=${survivor} "* ]]
    [[ "${diagnostics}" == *"manual recovery:"* ]]
    assert_line 'exit-signal=none'
    assert_line 'rc=1'
}

@test "#696: interrupted supervisor preserves recovery evidence for a live timed-out child" {
    local stderr=""
    _matrix_cleanup_fault 0
    run --separate-stderr node "${BATS_TEST_DIRNAME}/fixture/verify_signal.js" TERM bash \
        "${REALBOX}" --allow-real-box 5.4
    assert_success
    _matrix_assert_recovery "${stderr}"
    [[ "${stderr}" == *'interrupt cleanup: child reap wait deadline exceeded'* ]]
}

@test "#696: interrupted supervisor reports a missing PID record when it cannot be written" {
    local stderr="" evidence
    local -a records
    _matrix_cleanup_fault 0
    # A directory blocks the record write even when the test runs as root.
    sed -i "/^touch /i\\mkdir \"\${TMPDIR}/../cleanup.pid\"" "${MATRIX_STATE}/child"
    run --separate-stderr node "${BATS_TEST_DIRNAME}/fixture/verify_signal.js" TERM bash \
        "${REALBOX}" --allow-real-box 5.4
    assert_success
    assert_line 'rc=1'
    assert_line 'exit-signal=none'
    records=("${TMPDIR}"/wt-m3-54.*/cleanup.pid)
    evidence="${records[0]%/cleanup.pid}"
    [ -d "${evidence}" ]
    [ -d "${records[0]}" ]
    [[ "${stderr}" == *'cannot write PID record'* ]]
    [[ "${stderr}" != *"pid-record=${evidence}/cleanup.pid"* ]]
    [[ "${stderr}" == *"kept evidence=${evidence}; pid-record=missing;"* ]]
    [[ "${stderr}" == *'surviving process: pid='* ]]
    [[ "${stderr}" == *'manual recovery:'* ]]
    [[ "${stderr}" != *'inspect capture files and cleanup.pid'* ]]
}

@test "#696: interrupted supervisor preserves recovery evidence when a resident cannot be stopped" {
    local stderr=""
    _matrix_cleanup_fault 1
    # The leader terminates normally; its TERM-ignoring resident survives.
    sed -i '/^sleep "${MATRIX_READY_DELAY/,$d' "${MATRIX_STATE}/child"
    cat >>"${MATRIX_STATE}/child" <<'STUB'
trap 'exit 143' TERM
bash -c 'trap "" TERM; touch "${MATRIX_STATE}/resident-ready"; exec sleep 10' &
printf '%s\n' "$!" >"${MATRIX_STATE}/resident.pid"
printf 'resident-ready\n' >>"${TMPDIR}/capture"
# Publish only once the resident has installed its ignored signal disposition.
deadline=$((SECONDS + 3))
while [[ ! -e "${MATRIX_STATE}/resident-ready" ]]; do
    ((SECONDS < deadline)) || exit 1
    sleep 0.01
done
touch "${SIGNAL_STATE}/ready"
wait "$!"
STUB
    run --separate-stderr node "${BATS_TEST_DIRNAME}/fixture/verify_signal.js" TERM bash \
        "${REALBOX}" --allow-real-box 5.4
    assert_success
    _matrix_assert_recovery "${stderr}"
    [[ "${stderr}" != *'child reap wait deadline exceeded'* ]]
}

# The test machine has no GitHub access: any gh call is recorded and refused.
_matrix_record_gh() {
    cat >"${MATRIX_STATE}/bin/gh" <<'STUB'
#!/usr/bin/env bash
echo posted >>"${MATRIX_STATE}/comments"
exit 1
STUB
    chmod +x "${MATRIX_STATE}/bin/gh"
}

# The copied tree is not a checkout; answer its HEAD lookup with a fixed SHA.
_matrix_head_git() {
    export MATRIX_HEAD_SHA=0123456789abcdef0123456789abcdef01234567
    cat >"${MATRIX_STATE}/bin/git" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$*" >>"${MATRIX_STATE}/git-calls"
case "$1 ${3:-}" in
    '--version ') printf 'git version matrix\n' ;;
    '-C rev-parse') printf '%s\n' "${MATRIX_HEAD_SHA}" ;;
    '-C status') ;;
    *) exit 1 ;;
esac
STUB
    chmod +x "${MATRIX_STATE}/bin/git"
}

# The record file the last 5.4 run wrote: its path is on the
# `interrupt-matrix-record:` line.
_matrix_record_path() {
    local line
    for line in "$@"; do
        [[ "${line}" =~ ^interrupt-matrix-record:\ record=([^\ ]+)\ run= ]] || continue
        printf '%s\n' "${BASH_REMATCH[1]}"
        return 0
    done
    return 1
}

@test "#1095 #1102: a passing matrix writes a record of every cell, its run id and the full head SHA" {
    _matrix_response_clock
    run --separate-stderr "${REALBOX}" --allow-real-box 5.4
    assert_success
    local record_re="^interrupt-matrix-record: record=(${HOME}/.local/state/worktool/realbox-records/(m3-54-[0-9]{8}T[0-9]{6}Z-[0-9]+)\\.record) run=(m3-54-[0-9]{8}T[0-9]{6}Z-[0-9]+) head=${MATRIX_HEAD_SHA}$"
    assert_line --regexp "${record_re}"
    assert_equal "${lines[-1]}" 'interrupt-matrix: PASS (6/6)'
    local line run_id='' body='' cells=0
    local -a out=("${lines[@]}")
    for line in "${out[@]}"; do
        if [[ "${line}" =~ ${record_re} ]]; then body="${BASH_REMATCH[1]}"; run_id="${BASH_REMATCH[3]}"; fi
    done
    [ -n "${run_id}" ]
    [ -f "${body}" ]
    run head -n 1 "${body}"
    assert_output --regexp "^M3 5\.4 interrupt matrix \(.+, run ${run_id}, head ${MATRIX_HEAD_SHA}\)$"
    grep -qFx 'item: 5.4' "${body}"
    grep -qFx "run: ${run_id}" "${body}"
    grep -qFx "head: ${MATRIX_HEAD_SHA}" "${body}"
    grep -qFx 'interrupt-matrix: PASS (6/6)' "${body}"
    grep -qFx 'exit-code=0' "${body}"
    grep -q '^tool: distrobox ' "${body}"
    run bash -c 'source "$1/lib/guard.sh"; source "$1/lib/realbox_record.sh"; realbox_record_check "$2"' _ "${REPO_ROOT}" "${body}"
    assert_success
    # One HEAD lookup for the matrix record, plus one per inner 5.1 (rev-parse
    # and the clean-tree status check).
    run grep -c ' rev-parse ' "${MATRIX_STATE}/git-calls"
    assert_output 7
    run grep -c ' status ' "${MATRIX_STATE}/git-calls"
    assert_output 6
    for line in "${out[@]}"; do
        [[ "${line}" == 'interrupt '[ab]*': '* ]] || continue
        grep -qFx -- "${line}" "${body}"
        cells=$((cells + 1))
    done
    [ "${cells}" -eq 12 ]
    # No GitHub access was needed or attempted.
    [ ! -e "${MATRIX_STATE}/comments" ]
}

# The record holds exactly the cell lines the run printed ($2...), in order,
# including the line matching $1.
_matrix_assert_recorded_cells() {
    local line printed='' expected="$1" body
    shift
    body="$(_matrix_record_path "$@")" || return 1
    for line in "$@"; do
        [[ "${line}" == 'interrupt '[ab]*': '* ]] && printed+="${line}"$'\n'
    done
    [[ "${printed}" == *"${expected}"* ]]
    run grep '^interrupt [ab]' "${body}"
    assert_output "${printed%$'\n'}"
}

@test "#1095 #1102: a matrix that does not pass still records the cells it ran" {
    _matrix_response_clock
    MATRIX_BENCH_EXIT_CELL=bench-INT MATRIX_BENCH_RC=3 \
        run "${REALBOX}" --allow-real-box 5.4
    assert_failure 3
    assert_line --regexp "^interrupt-matrix-record: record=[^ ]+ run=m3-54-[^ ]+ head=${MATRIX_HEAD_SHA}$"
    assert_line 'interrupt-matrix: INCONCLUSIVE (host too busy, re-run when idle)'
    local record
    record="$(_matrix_record_path "${lines[@]}")"
    grep -qFx 'interrupt-matrix: INCONCLUSIVE (host too busy, re-run when idle)' "${record}"
    grep -qFx 'exit-code=3' "${record}"
    _matrix_assert_recorded_cells 'interrupt bench INT: INCONCLUSIVE (rc=3;' "${lines[@]}"
    rm -rf -- "${HOME}/.local/state"
    sed -i "/elif \[\[ \"\${phase}\" == bench \]\]; then/a\\
    if [[ \"\${TMPDIR}/\" == */bench-TERM/* ]]; then exit 1; fi" "${MATRIX_STATE}/bin/just"
    MATRIX_BENCH_EXIT_CELL=bench-INT MATRIX_BENCH_RC=3 \
        run "${REALBOX}" --allow-real-box 5.4
    assert_failure 1
    assert_line --regexp "^interrupt-matrix-record: record=[^ ]+ run=m3-54-[^ ]+ head=${MATRIX_HEAD_SHA}$"
    assert_line 'interrupt-matrix: FAIL'
    refute_output --partial 'interrupt-matrix: PASS'
    _matrix_assert_recorded_cells 'interrupt bench TERM: FAIL (rc=1; cleanup-rc=0; evidence=' "${lines[@]}"
}

@test "#1102: an unwritable record directory fails the matrix instead of passing without a record" {
    _matrix_response_clock
    mkdir -p "${BATS_TEST_TMPDIR}/ro"
    : >"${BATS_TEST_TMPDIR}/ro/notadir"
    run "${REALBOX}" --allow-real-box --record-dir "${BATS_TEST_TMPDIR}/ro/notadir" 5.4
    assert_failure 1
    assert_line 'interrupt-matrix: FAIL'
    refute_output --partial 'interrupt-matrix: PASS'
    assert_output --partial "record: cannot create ${BATS_TEST_TMPDIR}/ro/notadir"
    refute_output --partial 'cannot snapshot issue comments'
}

_matrix_fail_shared_rmdir() {
    cat >"${MATRIX_STATE}/bin/rmdir" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
target="${*: -1}"
if [[ "${target}" == "${TMPDIR}"/wt-verify-guard.* && "${TMPDIR}" == "${BATS_TEST_TMPDIR}/tmp" ]]; then
    printf 'fixture: shared guard cleanup failed\n' >&2
    exit 1
fi
exec /bin/rmdir "$@"
STUB
    chmod +x "${MATRIX_STATE}/bin/rmdir"
}

@test "#1239: shared EXIT cleanup failure is the recorded final matrix result" {
    _matrix_response_clock
    _matrix_fail_shared_rmdir
    run "${REALBOX}" --allow-real-box 5.4
    assert_failure 1
    assert_line --partial 'interrupt bench HUP: rc=129 cleanup-rc=0'
    assert_line 'fixture: shared guard cleanup failed'
    assert_line 'interrupt-matrix: FAIL'
    refute_output --partial 'interrupt-matrix: PASS'

    local record
    record="$(_matrix_record_path "${lines[@]}")"
    grep -qFx 'interrupt-matrix: FAIL' "${record}"
    grep -qFx "exit-code=${status}" "${record}"
}

@test "#1239 fix: shared cleanup failure overrides an inconclusive matrix" {
    _matrix_response_clock
    _matrix_fail_shared_rmdir
    MATRIX_BENCH_EXIT_CELL=bench-INT MATRIX_BENCH_RC=3 \
        run "${REALBOX}" --allow-real-box 5.4
    assert_failure 1
    assert_line --partial 'interrupt bench INT: INCONCLUSIVE'
    assert_line 'fixture: shared guard cleanup failed'
    assert_line 'interrupt-matrix: FAIL'
    refute_output --partial 'interrupt-matrix: INCONCLUSIVE'
    refute_output --partial 'interrupt-matrix: PASS'
    local record
    record="$(_matrix_record_path "${lines[@]}")"
    grep -qFx 'interrupt-matrix: FAIL' "${record}"
    grep -qFx 'exit-code=1' "${record}"
}

@test "#1239 fix: two completed matrices keep all cells under one final verdict" {
    _matrix_response_clock
    run "${REALBOX}" --allow-real-box 5.4 5.4
    assert_success
    local record
    record="$(_matrix_record_path "${lines[@]}")"
    grep -qFx 'interrupt-matrix: PASS (6/6)' "${record}"
    grep -qFx 'exit-code=0' "${record}"
    run grep -cE '^interrupt (assemble|bench) ' "${record}"
    assert_output 24
}

# The first matrix checks tools during dispatch and again before starting.
_matrix_change_second_preflight() {
    export MATRIX_SECOND_PREFLIGHT="$1"
    local interrupt_lib="${MATRIX_STATE}/repo/lib/realbox_interrupt.sh"
    sed -i 's/^_54_require_tools() {/_matrix_require_tools() {/' "${interrupt_lib}"
    cat >>"${interrupt_lib}" <<'STUB'
_54_require_tools() {
    MATRIX_PREFLIGHT_CALLS=$((${MATRIX_PREFLIGHT_CALLS:-0} + 1))
    if [[ "${MATRIX_PREFLIGHT_CALLS}" -eq 3 ]]; then
        case "${MATRIX_SECOND_PREFLIGHT}" in
            missing) return 3 ;;
            head) export MATRIX_HEAD_SHA=abcdef0123456789abcdef0123456789abcdef01 ;;
        esac
    fi
    _matrix_require_tools
}
STUB
}

@test "#1239 fix: an unavailable second matrix cannot reuse the first verdict" {
    _matrix_response_clock
    _matrix_change_second_preflight missing
    run "${REALBOX}" --allow-real-box 5.4 5.4
    assert_failure 3
    assert_line --partial 'interrupt bench HUP: rc=129 cleanup-rc=0'
    refute_output --partial 'interrupt-matrix:'
    refute_output --partial 'interrupt-matrix-record:'
}

@test "#1239 fix: matrices across different checkout heads cannot share a record" {
    _matrix_response_clock
    _matrix_change_second_preflight head
    run "${REALBOX}" --allow-real-box 5.4 5.4
    assert_failure 1
    assert_output --partial 'HEAD changed between interrupt matrices'
    refute_output --partial 'interrupt-matrix-record:'
}

@test "#1239 fix: a supervisor signal after a completed matrix prevents publication" {
    _matrix_response_clock
    local interrupt_lib="${MATRIX_STATE}/repo/lib/realbox_interrupt.sh"
    sed -i 's/^_54_keep_record() {/_matrix_keep_record() {/' "${interrupt_lib}"
    cat >>"${interrupt_lib}" <<'STUB'
_54_keep_record() {
    _matrix_keep_record
    kill -TERM "${BASHPID}"
}
STUB
    run "${REALBOX}" --allow-real-box 5.4
    assert_failure 143
    assert_line --partial 'interrupt bench HUP: rc=129 cleanup-rc=0'
    refute_output --partial 'interrupt-matrix:'
    refute_output --partial 'interrupt-matrix-record:'
}

@test "#1239 fix: publication needs no temporary payload file to remove" {
    _matrix_response_clock
    cat >"${MATRIX_STATE}/bin/rm" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
target="${*: -1}"
if [[ "${target##*/}" == wt-record-payload.* ]]; then
    printf 'fixture: temporary record payload removal refused\n' >&2
    exit 1
fi
exec /bin/rm "$@"
STUB
    chmod +x "${MATRIX_STATE}/bin/rm"
    run "${REALBOX}" --allow-real-box 5.4
    assert_success
    refute_output --partial 'fixture: temporary record payload removal refused'
    local record
    record="$(_matrix_record_path "${lines[@]}")"
    grep -qFx 'exit-code=0' "${record}"
}
