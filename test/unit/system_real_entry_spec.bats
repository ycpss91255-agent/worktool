#!/usr/bin/env bats
# Cases of this file race wall-clock bounds (timeouts, elapsed-seconds
# checks), so they stay serial within the file under `bats --jobs` (#689).
export BATS_NO_PARALLELIZE_WITHIN_FILE=true
# test/unit/system_real_entry_spec.bats - script/test/system-real-entry.sh:
# every engine call in the dockerd wait loop and the cleanup trap is bounded
# (M2 review, codex non-blocking finding: a hung daemon could wedge a local
# run past the runner's own deadlines), the readiness deadline is
# authoritative on the SUCCESS path too, the timeouts are validated, and the
# cleanup's leftover count is honest (codex re-verification of PR #20).
#
# WHAT THIS PROVES
#   With a docker CLI that hangs (never answers), `_wait_dockerd` still gives
#   up at its own deadline - WORKTOOL_DOCKERD_READY_TIMEOUT is authoritative,
#   a hung probe cannot push the loop past it - and `_cleanup` still finishes
#   and stops the daemon, instead of blocking until an outer job timeout
#   kills the runner. With a responsive CLI the same functions behave
#   normally (ready / leftover box removed through distrobox rm + docker rm).
#   When the readiness probe answers but the engine-details query after it
#   hangs, the wait still ends within the SAME deadline (+ kill grace): the
#   details are bounded by what is left of the readiness budget and skipped
#   outright when it is spent. The two overridable timeouts are refused
#   before dockerd starts unless they are positive integers (`timeout 0`
#   would mean "no bound"). When the cleanup's `docker ps` hangs, the
#   leftover count says "unknown (query failed)" instead of a fake 0.
#
# HOW
#   test/unit/fixture/entry_driver.sh sources the entry script (its main()
#   is guarded), installs a background `sleep` as the stand-in dockerd
#   (DOCKERD_PID) and calls one function, with a FAKE `docker` / `distrobox`
#   first on PATH. Each run is wrapped in an OUTER `timeout` far above the
#   script's own bounds, so a hang shows up as exit 124 rather than as a
#   stuck test. No daemon, no privileges: pure bash. Environment for the
#   script and the fakes is passed as call-prefix assignments
#   (`FAKE_MODE=hang _with_entry ...`), which bash exports to the child.
#   FAKE_MODE selects WHAT hangs: `hang` (every call), `hang-format` (only
#   `info --format`, the post-readiness details query), `hang-ps` (only
#   `ps`, the cleanup queries); `flood-ps` makes `ps -a --format` name the
#   box first and then write far more than the pipe capacity, so the box
#   check must hold however much output follows the match (issue #409).

load "${BATS_TEST_DIRNAME}/../helper/common"

# Outer safety net (seconds): far above every bound the entry script applies
# in these scenarios, so 124 here means "the script hung".
OUTER_TIMEOUT=45

# Mirrors KILL_GRACE in the entry script: the SIGTERM -> SIGKILL escalation
# of `timeout -k`. The documented worst case of `_wait_dockerd` is
# WORKTOOL_DOCKERD_READY_TIMEOUT + KILL_GRACE + 1s on both paths.
KILL_GRACE=5

setup() {
    ENTRY="${REPO_ROOT}/script/test/system-real-entry.sh"
    DRIVER="${REPO_ROOT}/test/unit/fixture/entry_driver.sh"
    FAKEBIN="${BATS_TEST_TMPDIR}/bin"
    FAKE_LOG="${BATS_TEST_TMPDIR}/calls.log"
    PIDFILE="${BATS_TEST_TMPDIR}/dockerd.pid"
    mkdir -p "${FAKEBIN}"
    : >"${FAKE_LOG}"

    # Fake docker: records every call; FAKE_MODE=hang never returns,
    # hang-format hangs only `info --format ...` (the details query after a
    # successful readiness probe), hang-ps hangs only `ps` (the cleanup
    # queries); otherwise answers info / ps / rm like an idle engine
    # (FAKE_DEV=1 makes `ps` list a leftover box named dev).
    cat >"${FAKEBIN}/docker" <<'EOF'
#!/usr/bin/env bash
printf 'docker %s\n' "$*" >>"${FAKE_LOG}"
case "${FAKE_MODE:-}" in
    hang)        exec sleep 1000 ;;
    hang-format) [[ "${1:-}" == info && "$*" == *--format* ]] && exec sleep 1000 ;;
    hang-ps)     [[ "${1:-}" == ps ]] && exec sleep 1000 ;;
    # `ps -a --format` names the dev box first, then keeps writing ~1 MiB
    # of other names (far past the pipe capacity) with SIGPIPE left at its
    # default, so an early-exit reader kills this writer (issue #409).
    flood-ps)
        if [[ "${1:-}" == ps && "$*" == *--format* ]]; then
            printf 'dev\n%s\n' "$(yes other-box-name | head -n 60000)"
            exit 0
        fi ;;
    # First probe fails at once; every later probe ignores SIGTERM and
    # hangs, so `timeout` has to escalate to SIGKILL after its kill grace.
    fail-then-hang-ignore-term)
        if [[ "${1:-}" == info ]]; then
            if [[ ! -f "${FAKE_LOG}.failed-once" ]]; then
                : >"${FAKE_LOG}.failed-once"; exit 1
            fi
            # Record the ignored SIGTERM: the only way this process ends is
            # the SIGKILL `timeout -k` sends KILL_GRACE later.
            trap 'printf "fake: SIGTERM ignored\n" >>"${FAKE_LOG}"' TERM
            while :; do sleep 1; done
        fi ;;
esac
case "${1:-}" in
    info) exit 0 ;;
    ps)   [[ -n "${FAKE_DEV:-}" ]] && printf 'dev\n'; exit 0 ;;
    rm)   exit 0 ;;
    # The box image build (issue #843): the Dockerfile arrives on stdin.
    build) case " $* " in
               *" -f - "*) cat >"${FAKE_LOG}.dockerfile" ;;
           esac
           [[ -z "${FAKE_BUILD_FAIL:-}" ]]; exit ;;
    *)    exit 1 ;;
esac
EOF
    # Fake distrobox: records its arguments and succeeds.
    cat >"${FAKEBIN}/distrobox" <<'EOF'
#!/usr/bin/env bash
printf 'distrobox %s\n' "$*" >>"${FAKE_LOG}"
exit 0
EOF
    chmod +x "${FAKEBIN}/docker" "${FAKEBIN}/distrobox"
    PATH="${FAKEBIN}:${PATH}"

    # FAKE_LOG reaches the fakes through the environment; the daemon log is
    # kept under the test tmpdir rather than /var/log.
    export FAKE_LOG
    export WORKTOOL_DOCKERD_LOG="${BATS_TEST_TMPDIR}/dockerd.log"
    # The box image mirror and package dir are opt-in per case (#843, #847).
    unset WORKTOOL_APT_MIRROR WORKTOOL_APT_ARCHIVES
}

teardown() {
    # The stand-in dockerd survives a `_die` path; never leak it.
    if [[ -f "${PIDFILE}" ]]; then
        kill -KILL "$(cat "${PIDFILE}")" 2>/dev/null || true
    fi
}

# Run entry-script function $1 through the driver under the outer timeout.
# $2 = stand-in dockerd mode (live / dead / none, default live), $3 = the
# pending exit status `_cleanup` must read from `$?` (default 0); any
# further arguments are passed to the function.
_with_entry() {
    local _fn="$1" _stand_in="${2:-live}" _rc="${3:-0}"
    shift "$(( $# < 3 ? $# : 3 ))"
    run timeout "${OUTER_TIMEOUT}" \
        bash "${DRIVER}" "${ENTRY}" "${PIDFILE}" "${_stand_in}" "${_rc}" "${_fn}" "$@"
}

# --- _wait_dockerd -----------------------------------------------------------

@test "_wait_dockerd gives up at WORKTOOL_DOCKERD_READY_TIMEOUT when docker info hangs" {
    local _t0="${SECONDS}"
    FAKE_MODE=hang WORKTOOL_DOCKERD_READY_TIMEOUT=3 WORKTOOL_DOCKER_CALL_TIMEOUT=2 \
        _with_entry _wait_dockerd
    # 124 would mean the outer timeout had to kill a wedged loop.
    assert_failure 1
    assert_output --partial "[system-real] ERROR: dockerd not ready after 3s"
    # The deadline is authoritative: 3s budget, at most one bounded probe
    # past it, never anywhere near the outer timeout.
    assert [ "$(( SECONDS - _t0 ))" -lt 15 ]
}

@test "_wait_dockerd returns 0 and reports readiness when docker info answers" {
    WORKTOOL_DOCKERD_READY_TIMEOUT=10 _with_entry _wait_dockerd
    assert_success
    assert_output --partial "[system-real] dockerd ready after"
    assert [ "$(grep -c '^docker info' "${FAKE_LOG}")" -ge 1 ]
    # The engine details query ran (and had budget to).
    run cat "${FAKE_LOG}"
    assert_line --regexp '^docker info --format '
}

@test "_wait_dockerd stays within deadline + kill grace when the probe answers but the details query hangs" {
    local _t0="${SECONDS}" _ready=3
    # Per-call budget (20s) deliberately LARGER than the readiness budget
    # (3s): if the details query were bounded by the per-call budget alone,
    # this run would take ~20s, well past deadline + grace.
    FAKE_MODE=hang-format WORKTOOL_DOCKERD_READY_TIMEOUT="${_ready}" \
        WORKTOOL_DOCKER_CALL_TIMEOUT=20 _with_entry _wait_dockerd
    local _elapsed=$(( SECONDS - _t0 ))
    # The readiness deadline is authoritative on the success path too.
    assert [ "${_elapsed}" -lt "$(( _ready + KILL_GRACE + 1 ))" ]
    # Readiness was decided by the probe: the hung details query is a
    # nicety and never turns a ready daemon into a failure.
    assert_success
    assert_output --partial "[system-real] dockerd ready after"
    assert_output --partial "[system-real] engine details unavailable"
}

@test "_wait_dockerd never sleeps past an exhausted deadline: a failed probe followed by a TERM-ignoring hang ends within deadline + kill grace + 1s" {
    local _ready=3
    # Timeline with per-call budget (20s) > readiness budget (3s):
    # t=0 probe fails fast -> sleep 1 -> t=1 probe gets the remaining 2s,
    # ignores SIGTERM at t=3, is SIGKILLed at t=3+KILL_GRACE=8. The loop must
    # stop right there: one more unconditional `sleep 1` would land past
    # the documented worst case (deadline + KILL_GRACE + 1s = 9s).
    local _t0="${EPOCHREALTIME}"
    FAKE_MODE=fail-then-hang-ignore-term WORKTOOL_DOCKERD_READY_TIMEOUT="${_ready}" \
        WORKTOOL_DOCKER_CALL_TIMEOUT=20 _with_entry _wait_dockerd
    local _elapsed_ms
    _elapsed_ms="$(awk -v a="${_t0}" -v b="${EPOCHREALTIME}" 'BEGIN { printf "%d", (b - a) * 1000 }')"
    assert_failure 1
    assert_output --partial "[system-real] ERROR: dockerd not ready after ${_ready}s"
    # Both probes ran: the fast failure and the one that had to be killed.
    assert [ "$(grep -c '^docker info' "${FAKE_LOG}")" -eq 2 ]
    # The second probe saw SIGTERM and ignored it, yet the run ended: only
    # the SIGKILL escalation explains that.
    assert [ "$(grep -c '^fake: SIGTERM ignored' "${FAKE_LOG}")" -ge 1 ]
    assert [ "${_elapsed_ms}" -le "$(( (_ready + KILL_GRACE + 1) * 1000 ))" ]
}

@test "_engine_details skips the query (and says so) when the readiness budget is already spent" {
    # Deadline 0 in SECONDS terms: nothing left of the readiness budget.
    _with_entry _engine_details none 0 0
    assert_success
    assert_output --partial "[system-real] engine details skipped (readiness budget spent)"
    run cat "${FAKE_LOG}"
    assert_output ""
}

# --- _check_timeouts ---------------------------------------------------------

@test "_check_timeouts refuses WORKTOOL_DOCKER_CALL_TIMEOUT=0 (timeout 0 would mean no bound)" {
    WORKTOOL_DOCKER_CALL_TIMEOUT=0 _with_entry _check_timeouts none
    assert_failure 1
    assert_output --partial "[system-real] ERROR: WORKTOOL_DOCKER_CALL_TIMEOUT must be a positive integer (seconds), got '0'"
}

@test "_check_timeouts refuses WORKTOOL_DOCKERD_READY_TIMEOUT=abc" {
    WORKTOOL_DOCKERD_READY_TIMEOUT=abc _with_entry _check_timeouts none
    assert_failure 1
    assert_output --partial "[system-real] ERROR: WORKTOOL_DOCKERD_READY_TIMEOUT must be a positive integer (seconds), got 'abc'"
}

@test "_check_timeouts refuses negative and zero readiness timeouts" {
    WORKTOOL_DOCKERD_READY_TIMEOUT=-5 _with_entry _check_timeouts none
    assert_failure 1
    assert_output --partial "WORKTOOL_DOCKERD_READY_TIMEOUT must be a positive integer (seconds), got '-5'"

    WORKTOOL_DOCKERD_READY_TIMEOUT=0 _with_entry _check_timeouts none
    assert_failure 1
    assert_output --partial "WORKTOOL_DOCKERD_READY_TIMEOUT must be a positive integer (seconds), got '0'"
}

@test "_check_timeouts accepts valid positive integers (and the defaults)" {
    WORKTOOL_DOCKERD_READY_TIMEOUT=30 WORKTOOL_DOCKER_CALL_TIMEOUT=7 \
        _with_entry _check_timeouts none
    assert_success
    assert_output ""

    _with_entry _check_timeouts none
    assert_success
    assert_output ""
}

@test "entry refuses an invalid timeout at start, before any preflight or dockerd" {
    # The real entry (main), not the driver: the check must be wired in
    # front of everything else. Any later step would fail differently here
    # (no --privileged, no dind helpers), so the message proves the order.
    WORKTOOL_DOCKER_CALL_TIMEOUT=0 run timeout "${OUTER_TIMEOUT}" bash "${ENTRY}"
    assert_failure 1
    assert_output --partial "[system-real] ERROR: WORKTOOL_DOCKER_CALL_TIMEOUT must be a positive integer (seconds), got '0'"
    refute_output --partial "starting nested dockerd"
    refute_output --partial "must run as root"
    refute_output --partial "CAP_SYS_ADMIN"
}

@test "_wait_dockerd fails at once when the daemon process is already gone" {
    local _t0="${SECONDS}"
    FAKE_MODE=hang WORKTOOL_DOCKERD_READY_TIMEOUT=10 _with_entry _wait_dockerd dead
    assert_failure 1
    assert_output --partial "[system-real] ERROR: dockerd exited before becoming ready"
    assert [ "$(( SECONDS - _t0 ))" -lt 10 ]
}

# --- box image apt mirror (issue #843) ---------------------------------------

@test "_prepare_box_image builds nothing and touches no engine when WORKTOOL_APT_MIRROR is unset" {
    _with_entry _prepare_box_image
    assert_success
    assert_output ""
    run cat "${FAKE_LOG}"
    assert_output ""
}

@test "_prepare_box_image rebuilds the manifest's image in place with only its apt sources pointed at the mirror" {
    WORKTOOL_APT_MIRROR=http://azure.archive.ubuntu.com/ubuntu/ _with_entry _prepare_box_image
    assert_success
    assert_output --partial "box image ubuntu:26.04: every apt source -> http://azure.archive.ubuntu.com/ubuntu/"
    run cat "${FAKE_LOG}"
    # Same tag as box/dev.ini's image=, so assemble uses it unchanged;
    # the build context is the directory holding apt-mirror.sh.
    assert_output --regexp "^docker build -t ubuntu:26\.04 -f - .*/script/test\$"
    run cat "${FAKE_LOG}.dockerfile"
    assert_line --index 0 "FROM ubuntu:26.04"
    assert_line --index 1 "RUN --mount=type=bind,source=apt-mirror.sh,target=/tmp/apt-mirror.sh bash /tmp/apt-mirror.sh 'http://azure.archive.ubuntu.com/ubuntu/'"
    assert_equal "${#lines[@]}" 2
}

@test "WORKTOOL_APT_ARCHIVES points the box's apt at that runner dir through /run/host, mirror or not; a bad path is refused before dockerd (#847)" {
    local _dir="${BATS_TEST_TMPDIR}/apt-box"
    WORKTOOL_APT_ARCHIVES="${_dir}" _with_entry _prepare_box_image
    assert_success
    assert [ -d "${_dir}/partial" ]
    run cat "${FAKE_LOG}.dockerfile"
    assert_line --index 0 "FROM ubuntu:26.04"
    assert_line --index 1 "RUN --mount=type=bind,source=apt-mirror.sh,target=/tmp/apt-mirror.sh bash /tmp/apt-mirror.sh --archives '/run/host${_dir}/' ''"
    WORKTOOL_APT_ARCHIVES="${_dir}/" WORKTOOL_APT_MIRROR=http://azure.archive.ubuntu.com/ubuntu/ _with_entry _prepare_box_image
    assert_success
    run cat "${FAKE_LOG}.dockerfile"
    assert_line --index 1 "RUN --mount=type=bind,source=apt-mirror.sh,target=/tmp/apt-mirror.sh bash /tmp/apt-mirror.sh --archives '/run/host${_dir}/' 'http://azure.archive.ubuntu.com/ubuntu/'"
    WORKTOOL_APT_ARCHIVES="relative/'x" run timeout "${OUTER_TIMEOUT}" bash "${ENTRY}"
    assert_failure 1
    assert_output --partial "[system-real] ERROR: WORKTOOL_APT_ARCHIVES is not a plain absolute path"
    refute_output --partial "starting nested dockerd"
}

@test "_prepare_box_image fails the run when the box image build fails" {
    FAKE_BUILD_FAIL=1 WORKTOOL_APT_MIRROR=http://azure.archive.ubuntu.com/ubuntu/ _with_entry _prepare_box_image
    assert_failure 1
    assert_output --partial "[system-real] ERROR: could not build the box image ubuntu:26.04 with apt mirror http://azure.archive.ubuntu.com/ubuntu/"
}

@test "entry refuses an invalid WORKTOOL_APT_MIRROR at start, before any preflight or dockerd" {
    WORKTOOL_APT_MIRROR="http://x/'y" run timeout "${OUTER_TIMEOUT}" bash "${ENTRY}"
    assert_failure 1
    assert_output --partial "[system-real] ERROR: WORKTOOL_APT_MIRROR is not a plain http(s) mirror URL"
    refute_output --partial "starting nested dockerd"
    refute_output --partial "must run as root"
}

@test "main prepares the box image after dockerd is ready and before the gate runs" {
    run bash -c "source '${ENTRY}'; declare -f main"
    assert_success
    local _wait _prep _gate
    _wait="$(printf '%s\n' "${output}" | grep -n '_wait_dockerd' | cut -d: -f1)"
    _prep="$(printf '%s\n' "${output}" | grep -n '_prepare_box_image' | cut -d: -f1)"
    _gate="$(printf '%s\n' "${output}" | grep -n -- '--ci-system-real' | cut -d: -f1)"
    assert [ -n "${_prep}" ]
    assert [ "${_wait}" -lt "${_prep}" ]
    assert [ "${_prep}" -lt "${_gate}" ]
}

# --- box image herdr layer (issue #1126) --------------------------------------

@test "_bake_herdr_image layers herdr over the manifest's image in place, through the repo's Dockerfile.box" {
    _with_entry _bake_herdr_image
    assert_success
    assert_output --partial "box image ubuntu:26.04: herdr"
    run cat "${FAKE_LOG}"
    assert_output --regexp "^docker build --build-arg http_proxy --build-arg BASE_IMAGE=ubuntu:26\\.04 -t ubuntu:26\\.04 -f .*/dockerfile/Dockerfile\\.box .*\$"
}

@test "_bake_herdr_image fails the run when the herdr layer cannot be built" {
    FAKE_BUILD_FAIL=1 _with_entry _bake_herdr_image
    assert_failure 1
    assert_output --partial "[system-real] ERROR: could not build the herdr layer of the box image ubuntu:26.04"
}

@test "main bakes herdr after the apt-source rebuild and before the gate runs" {
    run bash -c "source '${ENTRY}'; declare -f main"
    assert_success
    local _prep _bake _gate
    _prep="$(printf '%s\n' "${output}" | grep -n '_prepare_box_image' | cut -d: -f1)"
    _bake="$(printf '%s\n' "${output}" | grep -n '_bake_herdr_image' | cut -d: -f1)"
    _gate="$(printf '%s\n' "${output}" | grep -n -- '--ci-system-real' | cut -d: -f1)"
    assert [ -n "${_bake}" ]
    assert [ "${_prep}" -lt "${_bake}" ]
    assert [ "${_bake}" -lt "${_gate}" ]
}

# --- _cleanup ------------------------------------------------------------------

@test "_cleanup finishes and stops the daemon when docker info hangs" {
    local _t0="${SECONDS}"
    FAKE_MODE=hang WORKTOOL_DOCKER_CALL_TIMEOUT=2 _with_entry _cleanup
    assert_success
    assert_output --partial "[system-real] stopping nested dockerd"
    assert [ "$(( SECONDS - _t0 ))" -lt 20 ]
    # The stand-in dockerd was actually stopped.
    run kill -0 "$(cat "${PIDFILE}")"
    assert_failure
}

@test "_cleanup removes a leftover dev box through bounded distrobox rm + docker rm and keeps the pending status" {
    FAKE_DEV=1 _with_entry _cleanup live 3
    assert_failure 3
    assert_output --partial "cleanup: box 'dev' still present - removing"
    # The fake `ps -aq` lists the one leftover: a real numeric count.
    assert_output --partial "cleanup: containers left in the nested daemon: 1"
    assert_output --partial "[system-real] stopping nested dockerd"
    run cat "${FAKE_LOG}"
    assert_line "distrobox rm -f dev"
    assert_line "docker rm -f dev"
    run kill -0 "$(cat "${PIDFILE}")"
    assert_failure
}

@test "_cleanup still removes the dev box when docker ps keeps writing past the pipe capacity after naming it, and keeps the pending status (#409)" {
    FAKE_MODE=flood-ps _with_entry _cleanup live 3
    assert_failure 3
    assert_output --partial "cleanup: box 'dev' still present - removing"
    run cat "${FAKE_LOG}"
    assert_line "distrobox rm -f dev"
    assert_line "docker rm -f dev"
    run kill -0 "$(cat "${PIDFILE}")"
    assert_failure
}

@test "_cleanup reports the leftover count as unknown (never 0) when docker ps hangs, and still finishes" {
    local _t0="${SECONDS}"
    FAKE_MODE=hang-ps WORKTOOL_DOCKER_CALL_TIMEOUT=2 _with_entry _cleanup
    assert_success
    assert_output --partial "cleanup: containers left in the nested daemon: unknown (query failed)"
    refute_output --partial "containers left in the nested daemon: 0"
    assert_output --partial "[system-real] stopping nested dockerd"
    assert [ "$(( SECONDS - _t0 ))" -lt 20 ]
    run kill -0 "$(cat "${PIDFILE}")"
    assert_failure
}

@test "_cleanup touches neither the engine nor a daemon when none was started" {
    _with_entry _cleanup none
    assert_success
    refute_output --partial "cleanup:"
    refute_output --partial "stopping nested dockerd"
    run cat "${FAKE_LOG}"
    assert_output ""
}

# --- errexit (issue #195) ----------------------------------------------------

@test "system-real-entry.sh runs under set -euo pipefail (one set line, errexit included)" {
    run grep -E '^set -[a-z]+( pipefail)?$' "${ENTRY}"
    assert_success
    assert_output 'set -euo pipefail'
}

# The leftover removals are best effort, but a failed one is said, not
# swallowed with `|| true`; the pending status still wins.
@test "_cleanup says when the leftover removals fail and still keeps the pending status" {
    mv "${FAKEBIN}/docker" "${FAKEBIN}/docker.real"
    cat >"${FAKEBIN}/docker" <<'FAKE'
#!/usr/bin/env bash
if [[ "${1:-}" == rm ]]; then
    printf 'docker %s\n' "$*" >>"${FAKE_LOG}"
    exit 1
fi
exec "${0}.real" "$@"
FAKE
    printf '#!/usr/bin/env bash\nexit 1\n' >"${FAKEBIN}/distrobox"
    chmod +x "${FAKEBIN}/docker" "${FAKEBIN}/distrobox"
    FAKE_DEV=1 _with_entry _cleanup live 3
    assert_failure 3
    assert_output --partial "cleanup: distrobox rm -f dev failed or timed out"
    assert_output --partial "cleanup: docker rm -f dev failed or timed out"
    assert_output --partial "[system-real] stopping nested dockerd"
}

# The rewritten expected non-zero paths of the log tail and the daemon stop
# (codex round 1 on PR #214): each failure is said and handled, none ends
# the entry under errexit. `tail` is shadowed by a failing stand-in on PATH;
# the `kill` refusals come from the driver (DRIVER_REFUSE_SIGNALS).
@test "_tail_dockerd_log says when the daemon log cannot be read and still returns 0" {
    printf 'daemon line\n' >"${WORKTOOL_DOCKERD_LOG}"
    printf '#!/usr/bin/env bash\nexit 1\n' >"${FAKEBIN}/tail"
    chmod +x "${FAKEBIN}/tail"
    _with_entry _tail_dockerd_log none
    assert_success
    assert_output --partial "[system-real] (the dockerd log could not be read)"
    assert_output --partial "[system-real] --- end of dockerd log"
}

@test "_stop_dockerd says when SIGTERM is refused and still escalates to SIGKILL" {
    DRIVER_REFUSE_SIGNALS=TERM DRIVER_STOP_TIMEOUT=1 _with_entry _stop_dockerd live
    assert_success
    assert_output --partial "exited before SIGTERM"
    assert_output --partial "dockerd did not stop in 1s - killing"
    refute_output --partial "exited before SIGKILL"
}

@test "_stop_dockerd says when SIGKILL is refused too and still returns 0" {
    DRIVER_REFUSE_SIGNALS="TERM KILL" DRIVER_STOP_TIMEOUT=1 _with_entry _stop_dockerd live
    assert_success
    assert_output --partial "exited before SIGTERM"
    assert_output --partial "exited before SIGKILL"
}
