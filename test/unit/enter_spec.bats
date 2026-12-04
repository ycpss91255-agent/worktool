#!/usr/bin/env bats
# Cases of this file race wall-clock bounds (timeouts, elapsed-seconds
# checks), so they stay serial within the file under `bats --jobs` (#689).
export BATS_NO_PARALLELIZE_WITHIN_FILE=true
# test/unit/enter_spec.bats - script/box/enter.sh: the in-box entry wrapper
# with observable first-launch progress (M3, issue #180)
#
# Written test-first (RED) before the script exists, then the script is
# implemented to pass (GREEN).
#
# Contract under test (issue #180 '## 決定'):
#   - First initialisation is detected with `docker inspect` State.StartedAt
#     at its zero value (0001-01-01...). Any other answer - a started box,
#     no such box, no docker at all - hands over to `<distrobox> enter <box>
#     [-- cmd...]` at once, with no notice and no extra engine call.
#   - On a first launch, stderr first says that the first start installs
#     packages and can take several minutes, gives `docker logs -f <box>`
#     and the host log path ${XDG_CACHE_HOME:-~/.cache}/worktool/<box>-init.log;
#     then one progress line per interval (10 s by default): stage +
#     elapsed time + the latest init output line. The log file holds the
#     full init output.
#   - A timeout (15 min by default; --timeout / WORKTOOL_INIT_TIMEOUT), an
#     `Error:` line from distrobox-init, a container that stops, or a
#     failing `docker start` print the reason, the log path, the last 20
#     log lines and the recovery command (`distrobox rm -f <box>`, then a
#     new terminal), and exit 1 - the box is never stopped or removed.
#   - The background log follower is gone after success, failure, timeout
#     and an interrupt (trap).
#   - On success it prints that initialisation is complete and hands over
#     to `<distrobox> enter <box> [-- cmd...]`.
#   - The script owns its CLI: --help exit 0 (after parsing the whole
#     command line), `enter.sh: unknown option '<x>' (see --help)` exit 2.
#
# The engine and distrobox are fakes (test/helper/enter_fake.bash); every
# case runs under a throwaway HOME. The progress interval is shortened with
# WORKTOOL_INIT_INTERVAL so a "long" initialisation takes seconds.

load "${BATS_TEST_DIRNAME}/../helper/common"
load "${BATS_TEST_DIRNAME}/../helper/enter_fake"

bats_require_minimum_version 1.5.0

setup() {
    ENTER="${REPO_ROOT}/script/box/enter.sh"
    HOME="${BATS_TEST_TMPDIR}/home"
    export HOME
    unset XDG_CONFIG_HOME XDG_CACHE_HOME WORKTOOL_INIT_TIMEOUT WORKTOOL_INIT_INTERVAL
    mkdir -p "${HOME}"
    FAKE_BIN="${BATS_TEST_TMPDIR}/bin"
    enter_fake_install "${FAKE_BIN}"
    DISTROBOX="${FAKE_BIN}/distrobox"
    export FAKE_DOCKER_CALLS="${BATS_TEST_TMPDIR}/docker.calls"
    export FAKE_DISTROBOX_CALLS="${BATS_TEST_TMPDIR}/distrobox.calls"
    export FAKE_LOGS_PIDFILE="${BATS_TEST_TMPDIR}/logs.pid"
    export FAKE_LOGS_SCRIPT="${BATS_TEST_TMPDIR}/logs.script"
    export FAKE_STARTED_AT="${FAKE_ZERO_STARTED_AT}"
    PATH="${FAKE_BIN}:${PATH}"
    export PATH
    INIT_LOG="${HOME}/.cache/worktool/dev-init.log"
}

# A leaked follower would also hold bats' fd 3 open; never leave one behind.
teardown() {
    if enter_fake_logs_alive; then
        kill "$(cat "${FAKE_LOGS_PIDFILE}")" 2>/dev/null || true
    fi
}

# A healthy first init: a stage, a few package lines a second apart, done.
_long_init_script() {
    enter_fake_logs \
        '0|+ set -o errexit' \
        '0|distrobox: Installing basic packages...' \
        '1|Unpacking pkg-1' \
        '1|Unpacking pkg-2' \
        '1|Unpacking pkg-3' \
        '1|Setting up pkg-4' \
        '1|distrobox: Setting up read-only mounts...' \
        '0|container_setup_done'
}

# Run the wrapper with a 1 s progress interval.
_enter() {
    WORKTOOL_INIT_INTERVAL=1 run "${ENTER}" "$@"
}

# Exercise exactly the shell command Ghostty receives from the public setup.
_managed_enter() {
    run just box setup --terminal ghostty --box dev --distrobox "${DISTROBOX}"
    assert_success
    local _cmd
    _cmd="$(sed -n 's/^command = //p' "${HOME}/.config/ghostty/config")"
    WORKTOOL_INIT_INTERVAL=1 run timeout -k 2 15 /bin/sh -c "${_cmd}"
}

@test "Ghostty managed command keeps reporting cold-init stages and elapsed time before entering the box" {
    _long_init_script
    _managed_enter
    assert_success
    assert_output --partial "full init log: ${INIT_LOG}"
    local _n
    _n="$(grep -c 'first launch: Installing basic packages.*elapsed' <<<"${output}")"
    assert [ "${_n}" -ge 3 ]
    assert_line --partial "elapsed - Unpacking pkg-"
    assert_line --partial "initialisation complete after"
    assert_line "FAKE-DISTROBOX enter dev"
    run cat "${FAKE_DISTROBOX_CALLS}"
    assert_output "enter dev"
}

@test "this spec is a required unit spec of test.sh" {
    run bash -c 'source "$1" && _required_specs unit' _ "${REPO_ROOT}/script/test/test.sh"
    assert_success
    assert_line "unit/$(basename -- "${BATS_TEST_FILENAME}")"
}

# --- CLI -----------------------------------------------------------------------

@test "--help and -h print the usage and exit 0 without touching the engine" {
    run "${ENTER}" --help
    assert_success
    assert_line --partial "Usage: enter.sh"
    assert_output --partial "--timeout"
    run "${ENTER}" -h
    assert_success
    assert [ ! -e "${FAKE_DOCKER_CALLS}" ]
}

@test "an unknown option is refused by the script (exit 2), even after --help" {
    run "${ENTER}" --bogus
    assert_failure 2
    assert_output "enter.sh: unknown option '--bogus' (see --help)"
    run "${ENTER}" --help --bogus
    assert_failure 2
    assert_output "enter.sh: unknown option '--bogus' (see --help)"
    assert [ ! -e "${FAKE_DOCKER_CALLS}" ]
}

@test "invalid values are refused with exit 2 before anything runs" {
    run "${ENTER}" --timeout 0
    assert_failure 2
    assert_output --partial "enter.sh: invalid value '0' for --timeout"
    run "${ENTER}" --timeout abc
    assert_failure 2
    run "${ENTER}" --box
    assert_failure 2
    assert_output "enter.sh: --box requires a value (see --help)"
    run "${ENTER}" --box -x
    assert_failure 2
    run "${ENTER}" --distrobox relative/distrobox
    assert_failure 2
    assert_output --partial "invalid value 'relative/distrobox' for --distrobox"
    WORKTOOL_INIT_TIMEOUT=soon run "${ENTER}" --distrobox "${DISTROBOX}"
    assert_failure 2
    assert_output --partial "invalid value 'soon' for WORKTOOL_INIT_TIMEOUT"
    WORKTOOL_INIT_INTERVAL=0 run "${ENTER}" --distrobox "${DISTROBOX}"
    assert_failure 2
    assert [ ! -e "${FAKE_DOCKER_CALLS}" ]
}

@test "--box follows the container name rule [A-Za-z0-9][A-Za-z0-9_.-]*; anything else is exit 2" {
    local _name
    for _name in 'my box' $'dev\nwork' '.dev' '_dev' 'dev/work' 'dev;id' 'dév' ''; do
        run "${ENTER}" --distrobox "${DISTROBOX}" --box "${_name}"
        assert_failure 2
        assert_output --partial "enter.sh: invalid value '${_name}' for --box (expected a container name: [A-Za-z0-9][A-Za-z0-9_.-]*) (see --help)"
        run "${ENTER}" --distrobox "${DISTROBOX}" "--box=${_name}"
        assert_failure 2
    done
    assert [ ! -e "${FAKE_DOCKER_CALLS}" ]
    FAKE_STARTED_AT='2026-01-01T00:00:00Z' run "${ENTER}" --distrobox "${DISTROBOX}" --box 'W0rk_1.b-x'
    assert_success
    assert_output "FAKE-DISTROBOX enter W0rk_1.b-x"
}

@test "no distrobox on PATH and no --distrobox: exit 1 with a readable error" {
    rm -f "${DISTROBOX}"
    PATH="${FAKE_BIN}:/usr/bin:/bin" run "${ENTER}"
    assert_failure 1
    assert_output --partial "[ERROR] distrobox: not found on PATH"
}

# --- not a first launch: straight hand-over ----------------------------------------

@test "an already started box hands over to distrobox enter at once, with no notice and no docker start" {
    export FAKE_STARTED_AT="2026-09-29T09:13:42.123456789Z"
    _enter --distrobox "${DISTROBOX}" -- fish --no-config --command pwd --private
    assert_success
    assert_line "FAKE-DISTROBOX enter dev -- fish --no-config --command pwd --private"
    refute_output --partial "first launch"
    run grep -c . "${FAKE_DOCKER_CALLS}"
    assert_output "1"
    run grep -F 'start' "${FAKE_DOCKER_CALLS}"
    assert_failure
}

@test "no such box (inspect fails) or no docker at all: hand over to distrobox, which reports it" {
    FAKE_INSPECT_RC=1 _enter --distrobox "${DISTROBOX}" --box work
    assert_success
    assert_line "FAKE-DISTROBOX enter work"
    refute_output --partial "first launch"
    rm -f "${FAKE_BIN}/docker"
    PATH="${FAKE_BIN}:/usr/bin:/bin" run "${ENTER}" --distrobox "${DISTROBOX}"
    assert_success
    assert_line "FAKE-DISTROBOX enter dev"
}

# ADR 0005 (invariant 2, single source): the default box name is not a
# second copy in enter.sh. It comes from `enter_default box` in lib/enter.sh,
# the source setup.sh uses too, so a fixture repo whose lib says `work` makes
# both the hand-over and --help follow it.
@test "the default box comes from lib/enter.sh enter_default, not a second copy in enter.sh (ADR 0005)" {
    local _fixture="${BATS_TEST_TMPDIR}/repo"
    mkdir -p "${_fixture}/script/box"
    cp -R "${REPO_ROOT}/lib" "${_fixture}/lib"
    cp "${ENTER}" "${_fixture}/script/box/enter.sh"
    sed -i "s|box)        printf 'dev\\\\n' ;;|box)        printf 'work\\\\n' ;;|" \
        "${_fixture}/lib/enter.sh"
    run bash -c 'source "$1" && enter_default box' _ "${_fixture}/lib/enter.sh"
    assert_output "work"
    FAKE_STARTED_AT="2026-09-29T09:13:42.123456789Z" WORKTOOL_INIT_INTERVAL=1 \
        run "${_fixture}/script/box/enter.sh" --distrobox "${DISTROBOX}"
    assert_success
    assert_line "FAKE-DISTROBOX enter work"
    run "${_fixture}/script/box/enter.sh" --help
    assert_success
    assert_output --partial "(default: work)"
    # No other copy anywhere in the help: not the word `dev` at all.
    refute_output --regexp '(^|[^[:alnum:]_])dev([^[:alnum:]_]|$)'
}

# --- first launch: notice, progress, log, hand-over -----------------------------

@test "#1272: a Podman-only host initialises a never-started box before entering" {
    mv "${FAKE_BIN}/docker" "${FAKE_BIN}/podman"
    local _tool
    for _tool in bash dirname grep mkdir sleep; do
        ln -s "$(command -v "${_tool}")" "${FAKE_BIN}/${_tool}"
    done
    enter_fake_logs '1|container_setup_done'

    PATH="${FAKE_BIN}" DBX_CONTAINER_MANAGER=podman _enter --distrobox "${DISTROBOX}"
    assert_success
    assert_output --partial "first launch of box 'dev'"
    assert_output --partial "podman logs -f dev"
    assert_output --partial "full init log: ${INIT_LOG}"
    assert_output --partial "initialisation complete after"
    assert_line "FAKE-DISTROBOX enter dev"
    run cat "${INIT_LOG}"
    assert_line "container_setup_done"
}

@test "#1272: first launch uses the engine configured by the specified distrobox installation" {
    local _install="${BATS_TEST_TMPDIR}/other-distrobox"
    mkdir -p "${_install}/bin" "${_install}/share/distrobox" "${FAKE_BIN}/../share/distrobox"
    cp "${DISTROBOX}" "${_install}/bin/distrobox"
    cp "${FAKE_BIN}/docker" "${FAKE_BIN}/podman"
    printf 'container_manager=docker\n' >"${FAKE_BIN}/../share/distrobox/distrobox.conf"
    printf 'container_manager=podman\n' >"${_install}/share/distrobox/distrobox.conf"
    enter_fake_logs '0|container_setup_done'

    DBX_CONTAINER_MANAGER='' _enter --distrobox "${_install}/bin/distrobox"
    assert_success
    assert_output --partial "podman logs -f dev"
    assert_line "FAKE-DISTROBOX enter dev"
}

@test "#1272: Podman's zero StartedAt timestamp triggers first-launch progress" {
    mv "${FAKE_BIN}/docker" "${FAKE_BIN}/podman"
    enter_fake_logs '0|distrobox: Installing basic packages...' \
        '0|Unpacking pkg-1' '3|container_setup_done'

    DBX_CONTAINER_MANAGER=podman FAKE_STARTED_AT='0001-01-01 00:00:00 +0000 UTC' \
        _enter --distrobox "${DISTROBOX}"
    assert_success
    assert_output --partial "first launch of box 'dev'"
    assert_output --partial "full init log: ${INIT_LOG}"
    assert_line --regexp 'first launch: Installing basic packages\.\.\. - [0-9]+s elapsed - Unpacking pkg-1'
    assert_output --partial "initialisation complete after"
    assert_line "FAKE-DISTROBOX enter dev"
}

@test "first launch: a long initialisation keeps printing progress lines (stage + elapsed + latest line), then enters" {
    _long_init_script
    _enter --distrobox "${DISTROBOX}" -- fish --no-config --command pwd --private
    assert_success
    local _out="${output}" _n
    assert_line --partial "first launch of box 'dev'"
    assert_output --partial "can take several minutes"
    assert_output --partial "docker logs -f dev"
    assert_output --partial "${INIT_LOG}"
    # Not two static lines: one progress line per interval, and they change.
    _n="$(grep -c 'first launch: Installing basic packages\.\.\. - [0-9]*s elapsed - ' <<<"${_out}")"
    [[ "${_n}" -ge 3 ]] || fail "expected >= 3 progress lines, got ${_n}: ${_out}"
    _n="$(grep 's elapsed - ' <<<"${_out}" | sort -u | wc -l)"
    [[ "${_n}" -ge 3 ]] || fail "progress lines do not change: ${_out}"
    assert_line --regexp 'elapsed - Unpacking pkg-[0-9]$'
    # xtrace lines (`+ ...`) are not "output"; distrobox-enter drops them too.
    refute_line --partial 'elapsed - + set'
    assert_line --regexp 'first launch: initialisation complete after [0-9]+s'
    run cat "${FAKE_DISTROBOX_CALLS}"
    assert_output "enter dev -- fish --no-config --command pwd --private"
}

@test "first launch: the full init output is saved to the host log, under XDG_CACHE_HOME when set" {
    _long_init_script
    export XDG_CACHE_HOME="${BATS_TEST_TMPDIR}/xdg-cache"
    _enter --distrobox "${DISTROBOX}"
    assert_success
    local _log="${XDG_CACHE_HOME}/worktool/dev-init.log"
    assert_output --partial "${_log}"
    run cat "${_log}"
    assert_line "distrobox: Installing basic packages..."
    assert_line "Unpacking pkg-2"
    assert_line "container_setup_done"
    assert [ ! -e "${INIT_LOG}" ]
}

@test "first launch: docker start is issued once and the box is never stopped or removed" {
    _long_init_script
    _enter --distrobox "${DISTROBOX}"
    assert_success
    run grep -cx 'docker start dev' "${FAKE_DOCKER_CALLS}"
    assert_output "1"
    run grep -E '^docker (stop|rm|kill)' "${FAKE_DOCKER_CALLS}"
    assert_failure
}

# --- first launch: timeout and failures ---------------------------------------

@test "timeout: ends within its deadline, exit 1, with the reason, log path, last lines and recovery - never stuck" {
    enter_fake_logs '0|distrobox: Installing basic packages...' '0|Unpacking stuck-pkg'
    local _t0="${SECONDS}"
    _enter --distrobox "${DISTROBOX}" --timeout 3
    local _took=$((SECONDS - _t0))
    assert_failure 1
    [[ "${_took}" -lt 10 ]] || fail "took ${_took}s for a 3s timeout"
    assert_output --partial "[ERROR] first launch of box 'dev' failed: timed out after 3s"
    assert_line "[ERROR] init log: ${INIT_LOG}"
    assert_line "  | Unpacking stuck-pkg"
    assert_output --partial "distrobox rm -f dev"
    assert_output --partial "open a new terminal"
    assert_line --regexp 'first launch: Installing basic packages\.\.\. - [0-9]+s elapsed - Unpacking stuck-pkg'
    refute_output --partial "FAKE-DISTROBOX"
    run grep -E '^docker (stop|rm|kill)' "${FAKE_DOCKER_CALLS}"
    assert_failure
    run enter_fake_logs_alive
    assert_failure
}

@test "timeout: WORKTOOL_INIT_TIMEOUT overrides the default" {
    enter_fake_logs '0|distrobox: Installing basic packages...'
    WORKTOOL_INIT_TIMEOUT=2 _enter --distrobox "${DISTROBOX}"
    assert_failure 1
    assert_output --partial "timed out after 2s"
}

@test "failure: an Error: line from distrobox-init fails at once with the last 20 log lines" {
    local _i _lines=()
    for _i in $(seq -w 1 30); do _lines+=("0|line-${_i}"); done
    enter_fake_logs "${_lines[@]}" '0|Error: An error occurred'
    _enter --distrobox "${DISTROBOX}" --timeout 30
    assert_failure 1
    assert_output --partial "failed: distrobox-init reported: Error: An error occurred"
    assert_line "[ERROR] last 20 lines of the init log:"
    assert_line "  | line-12"
    assert_line "  | line-30"
    assert_line "  | Error: An error occurred"
    refute_line "  | line-11"
    assert_output --partial "distrobox rm -f dev"
    run enter_fake_logs_alive
    assert_failure
}

@test "failure: a container that stops during initialisation fails with exit 1" {
    enter_fake_logs '0|distrobox: Installing basic packages...'
    FAKE_RUNNING=false _enter --distrobox "${DISTROBOX}" --timeout 30
    assert_failure 1
    assert_output --partial "failed: the container stopped during initialisation"
    assert_output --partial "${INIT_LOG}"
    run enter_fake_logs_alive
    assert_failure
}

@test "failure: a log follower that dies early fails at once with its status, not a false timeout" {
    enter_fake_logs '0|distrobox: Installing basic packages...' \
        '0|permission denied while trying to connect to the Docker daemon socket'
    FAKE_LOGS_RC=1 _enter --distrobox "${DISTROBOX}" --timeout 30
    assert_failure 1
    assert_output --partial "failed: the log follower (docker logs -f dev) exited with status 1 before container_setup_done"
    assert_output --partial "  | permission denied while trying to connect"
    assert_output --partial "distrobox rm -f dev"
    refute_output --partial "timed out"
    refute_output --partial "FAKE-DISTROBOX"
}

@test "a follower that ends right after container_setup_done is still a success" {
    _long_init_script
    FAKE_LOGS_RC=0 _enter --distrobox "${DISTROBOX}"
    assert_success
    assert_output --partial "initialisation complete"
    assert_line "FAKE-DISTROBOX enter dev"
}

@test "failure: docker start failing is reported with the recovery, exit 1" {
    FAKE_START_RC=1 _enter --distrobox "${DISTROBOX}" --timeout 30
    assert_failure 1
    assert_output --partial "failed: docker start dev failed"
    assert_output --partial "distrobox rm -f dev"
    refute_output --partial "FAKE-DISTROBOX"
}

# --- cleanup of the background follower -------------------------------------------

@test "cleanup: after a successful first launch no log follower is left behind" {
    _long_init_script
    _enter --distrobox "${DISTROBOX}"
    assert_success
    assert [ -s "${FAKE_LOGS_PIDFILE}" ]
    run enter_fake_logs_alive
    assert_failure
}

@test "cleanup: Ctrl-C (SIGINT) mid-initialisation removes the follower, keeps the box and says so" {
    enter_fake_logs '0|distrobox: Installing basic packages...'
    local _err="${BATS_TEST_TMPDIR}/err" _pid _rc=0 _i
    # Job control on, so the background job does not start with SIGINT
    # ignored (a non-interactive shell ignores it for `&` jobs otherwise).
    set -m
    WORKTOOL_INIT_INTERVAL=1 "${ENTER}" --distrobox "${DISTROBOX}" --timeout 60 2>"${_err}" &
    _pid=$!
    set +m
    for _i in $(seq 1 50); do
        [[ -s "${FAKE_LOGS_PIDFILE}" ]] && grep -q 'elapsed' "${_err}" && break
        sleep 0.2
    done
    kill -INT "${_pid}"
    wait "${_pid}" || _rc=$?
    assert_equal "${_rc}" "130"
    run cat "${_err}"
    assert_output --partial "interrupted"
    assert_output --partial "docker logs -f dev"
    run enter_fake_logs_alive
    assert_failure
    run grep -E '^docker (stop|rm|kill)' "${FAKE_DOCKER_CALLS}"
    assert_failure
}

@test "cleanup: SIGTERM mid-initialisation removes the follower too (exit 143)" {
    enter_fake_logs '0|distrobox: Installing basic packages...'
    local _pid _rc=0 _i
    WORKTOOL_INIT_INTERVAL=1 "${ENTER}" --distrobox "${DISTROBOX}" --timeout 60 2>/dev/null &
    _pid=$!
    for _i in $(seq 1 50); do
        [[ -s "${FAKE_LOGS_PIDFILE}" ]] && break
        sleep 0.2
    done
    kill -TERM "${_pid}"
    wait "${_pid}" || _rc=$?
    assert_equal "${_rc}" "143"
    run enter_fake_logs_alive
    assert_failure
}

# --- progress rendering ------------------------------------------------------------

@test "progress on a TTY overwrites one line in place; otherwise one line per update" {
    run bash -c 'source "$1"; _progress_emit 1 "tick"; _progress_emit 1 "tock"; _progress_end' \
        _ "${ENTER}"
    assert_success
    assert_output "$(printf '\r\033[Ktick\r\033[Ktock\n')"
    run bash -c 'source "$1"; _progress_emit 0 "tick"; _progress_emit 0 "tock"; _progress_end' \
        _ "${ENTER}"
    assert_success
    assert_output "$(printf 'tick\ntock')"
}

@test "elapsed time is shown as seconds, then minutes and seconds" {
    run bash -c 'source "$1"; _fmt_duration 9; _fmt_duration 60; _fmt_duration 212' _ "${ENTER}"
    assert_success
    assert_output "$(printf '9s\n1m00s\n3m32s')"
}

@test "Ghostty managed command reports init failure with cause log and recovery instead of entering" {
    enter_fake_logs '0|distrobox: Installing basic packages...' '1|Error: package installation failed'
    _managed_enter
    assert_failure 1
    assert_output --partial "failed: distrobox-init reported: Error: package installation failed"
    assert_line "[ERROR] init log: ${INIT_LOG}"
    assert_line "  | Error: package installation failed"
    assert_output --partial "distrobox rm -f dev, then open a new terminal"
    assert [ ! -e "${FAKE_DISTROBOX_CALLS}" ]
    run enter_fake_logs_alive
    assert_failure
}

# A PTY models the desktop terminal; release Enter only after diagnostics
# are visible and record whether the setup-written command is still alive.
_managed_enter_tty() {
    run just box setup --terminal ghostty --box dev --distrobox "${DISTROBOX}"
    assert_success
    local _cmd _transcript="${BATS_TEST_TMPDIR}/terminal.output"
    _cmd="$(sed -n 's/^command = //p' "${HOME}/.config/ghostty/config")"
    export MANAGED_COMMAND="${_cmd}" TERMINAL_RESULT="${BATS_TEST_TMPDIR}/terminal.result"
    export TERMINAL_HELD="${BATS_TEST_TMPDIR}/terminal.held"
    WORKTOOL_INIT_INTERVAL=1 run bash -c '
        {
            for ((i=0; i<100; i++)); do
                if grep -q "then open a new terminal" "$1"; then
                    sleep 1
                    if [[ ! -e "${TERMINAL_RESULT}" ]]; then
                        printf held >"${TERMINAL_HELD}"
                    fi
                    break
                fi
                sleep 0.1
            done
            printf "\n"
        } | timeout 15 script -q -c '\''/bin/sh -c "$MANAGED_COMMAND"; rc=$?; printf "%s" "$rc" >"$TERMINAL_RESULT"'\'' /dev/null >"$1" 2>&1
        cat "$1"
    ' _ "${_transcript}"
    assert_success
    assert_output --partial "init log: ${INIT_LOG}"
    assert_output --partial "distrobox rm -f dev, then open a new terminal"
    assert_output --partial "Press Enter to close this terminal"
    assert [ -f "${TERMINAL_HELD}" ]
    assert_equal "$(cat "${TERMINAL_RESULT}")" 1
    assert [ ! -e "${FAKE_DISTROBOX_CALLS}" ]
    if enter_fake_logs_alive; then
        fail "the log follower survived the terminal failure"
    fi
}

@test "Ghostty setup-written command keeps init failure diagnostics visible until Enter on a terminal" {
    enter_fake_logs '0|distrobox: Installing basic packages...' '1|Error: package installation failed'
    _managed_enter_tty
    assert_output --partial "failed: distrobox-init reported: Error: package installation failed"
}

@test "Ghostty setup-written command keeps timeout diagnostics visible until Enter on a terminal" {
    enter_fake_logs '0|distrobox: Installing basic packages...' '0|Unpacking stuck-pkg'
    WORKTOOL_INIT_TIMEOUT=3 _managed_enter_tty
    assert_output --partial "failed: timed out after 3s without container_setup_done"
}

# Freeze Bash's clock only in the setup-written entry command. Each polling
# sleep advances one virtual second; CPU scheduling cannot skip an interval.
# Wait for the asynchronous follower's fixture before advancing the clock.
_managed_timeout_clock() {
    export FAKE_CLOCK_ENTER="${ENTER}"
    cat >"${BATS_TEST_TMPDIR}/clock.bash" <<'EOF'
if [[ "$0" == "${FAKE_CLOCK_ENTER}" ]]; then
    unset SECONDS
    SECONDS=0
    sleep() {
        if ! timeout 30 bash -c '
            until grep -q "Unpacking stuck-pkg" "$1"; do
                /bin/sleep 0.01
            done
        ' _ "${INIT_LOG}"; then
            printf 'clock: init log fixture was not delivered\n' >&2
            exit 1
        fi
        SECONDS=$((SECONDS + $1))
    }
fi
EOF
}

@test "Ghostty managed command times out with ongoing progress log and recovery" {
    enter_fake_logs '0|distrobox: Installing basic packages...' '0|Unpacking stuck-pkg'
    _managed_timeout_clock
    BASH_ENV="${BATS_TEST_TMPDIR}/clock.bash" WORKTOOL_INIT_TIMEOUT=3 _managed_enter
    assert_failure 1
    assert_output --partial "failed: timed out after 3s without container_setup_done"
    assert_line "[ERROR] init log: ${INIT_LOG}"
    assert_line "  | Unpacking stuck-pkg"
    assert_output --partial "distrobox rm -f dev, then open a new terminal"
    local _n
    _n="$(grep -c 'first launch: Installing basic packages.*elapsed' <<<"${output}")"
    assert [ "${_n}" -ge 2 ]
    assert_line "[INFO] first launch: Installing basic packages... - 1s elapsed - Unpacking stuck-pkg"
    assert_line "[INFO] first launch: Installing basic packages... - 2s elapsed - Unpacking stuck-pkg"
    assert [ ! -e "${FAKE_DISTROBOX_CALLS}" ]
    run enter_fake_logs_alive
    assert_failure
}

_has_nonzero_init_progress() {
    grep -Eq 'first launch: .+ - [1-9][0-9]*s elapsed - '
}

@test "Ghostty managed command times out a stalled non-terminal launch in real time and reaps the follower" {
    enter_fake_logs '0|distrobox: Installing basic packages...' '0|Unpacking stuck-pkg'
    local _repo="${BATS_TEST_TMPDIR}/timed-repo" _cmd _finished _elapsed_ms
    mkdir -p "${_repo}/script/box"
    cp -R "${REPO_ROOT}/lib" "${_repo}/lib"
    cp "${REPO_ROOT}/script/box/"{setup.sh,enter.sh,justfile.box} "${_repo}/script/box/"
    export WAIT_STARTED="${BATS_TEST_TMPDIR}/wait-started"
    # Mark the actual wait entry, excluding setup and process startup time.
    sed -i "/^_wait_for_setup() {/a\\    date +%s%N >\"\${WAIT_STARTED}\"" "${_repo}/script/box/enter.sh"
    run just --justfile "${_repo}/script/box/justfile.box" setup --terminal ghostty --box dev --distrobox "${DISTROBOX}"
    assert_success
    _cmd="$(sed -n 's/^command = //p' "${HOME}/.config/ghostty/config")"
    WORKTOOL_INIT_INTERVAL=1 WORKTOOL_INIT_TIMEOUT=3 run timeout -k 2 15 /bin/sh -c "${_cmd}"
    _finished="$(date +%s%N)"
    assert_failure 1
    assert [ -s "${WAIT_STARTED}" ]
    _elapsed_ms=$(((_finished - $(cat "${WAIT_STARTED}")) / 1000000))
    [[ "${_elapsed_ms}" -ge 0 && "${_elapsed_ms}" -lt 10000 ]] \
        || fail "3s timeout returned ${_elapsed_ms}ms after wait entry"
    assert_output --partial "failed: timed out after 3s without container_setup_done"
    assert_line "[ERROR] init log: ${INIT_LOG}"
    assert_line "  | Unpacking stuck-pkg"
    assert_output --partial "distrobox rm -f dev, then open a new terminal"
    if ! _has_nonzero_init_progress <<<"${output}"; then
        fail 'managed timeout reported no nonzero init progress'
    fi
    refute_output --partial "Press Enter to close this terminal"
    assert [ ! -e "${FAKE_DISTROBOX_CALLS}" ]
    assert [ -s "${FAKE_LOGS_PIDFILE}" ]
    if enter_fake_logs_alive; then
        fail "the log follower survived the non-terminal timeout"
    fi
    # An immediate timeout mutant reaches the same entry marker and fails,
    # but must not satisfy the nonzero-progress requirement above.
    sed -i '/date +%s%N/a\    _fail "timed out after 3s without container_setup_done"; return 1' "${_repo}/script/box/enter.sh"
    rm "${WAIT_STARTED}"
    WORKTOOL_INIT_INTERVAL=1 WORKTOOL_INIT_TIMEOUT=3 run timeout -k 2 15 /bin/sh -c "${_cmd}"
    assert_failure 1
    assert [ -s "${WAIT_STARTED}" ]
    assert_output --partial 'failed: timed out after 3s without container_setup_done'
    if _has_nonzero_init_progress <<<"${output}"; then
        fail 'immediate timeout mutant unexpectedly passed the progress predicate'
    fi
}

@test "Ghostty managed command safely quotes repo and distrobox paths and enters a warm named box with one inspect" {
    local _repo="${BATS_TEST_TMPDIR}/repo ' \" \$(touch injected)" _cmd
    local _bin="${BATS_TEST_TMPDIR}/bin ' \" \$(touch injected)"
    mkdir -p "${_repo}/script/box"
    cp -R "${REPO_ROOT}/lib" "${_repo}/lib"
    cp "${REPO_ROOT}/script/box/"{setup.sh,enter.sh,justfile.box} "${_repo}/script/box/"
    enter_fake_install "${_bin}"
    run just --justfile "${_repo}/script/box/justfile.box" setup --terminal ghostty --box work --distrobox "${_bin}/distrobox"
    assert_success
    _cmd="$(sed -n 's/^command = //p' "${HOME}/.config/ghostty/config")"
    run env FAKE_STARTED_AT=2026-10-02T00:00:00Z /bin/sh -c "${_cmd}"
    assert_success
    assert_output "FAKE-DISTROBOX enter work"
    run cat "${FAKE_DOCKER_CALLS}"
    assert_output "docker inspect --type container -f {{.State.StartedAt}} work"
    assert [ ! -e "${HOME}/.cache/worktool/work-init.log" ]
    assert [ ! -e injected ]
}

@test "cold helper rejects a corrupted setup-written command and cleans up its PTY" {
    # shellcheck source=test/helper/cold_pty.bash
    source "${BATS_TEST_DIRNAME}/../helper/cold_pty.bash"
    _dev_mntns() { readlink /proc/self/ns/mnt; }
    run just box setup --terminal ghostty --box dev --distrobox "${DISTROBOX}"
    assert_success
    local _cmd _pid _comm _token="${BATS_TEST_TMPDIR}/cold-login"
    _cmd="$(sed -n 's/^command = //p' "${HOME}/.config/ghostty/config")"
    [[ -n "${_cmd}" ]] || fail 'setup wrote no managed command'
    # Corrupt the command in isolation: it never reaches the original entry.
    FIRST_ENTER_TIMEOUT=2 run _cold_default_login "printf corrupted-command-started; sleep 30; exit 17; ${_cmd}"
    assert_failure
    assert_output --partial "corrupted-command-started"
    assert_output --partial "default login process did not appear before timeout"
    assert [ ! -e "${HOME}/cold-input" ]
    while read -r _pid _comm; do
        [[ -r "/proc/${_pid}/environ" ]] || continue
        if tr '\0' '\n' <"/proc/${_pid}/environ" 2>/dev/null \
            | grep -qxF "WORKTOOL_COLD_LOGIN_TOKEN=${_token}"; then
            fail "cold helper left process ${_pid} (${_comm}) alive"
        fi
    done < <(ps -eo pid=,comm=)
}

@test "#1131: the managed distrobox.conf removes the host herdr socket from the target box" {
    local _conf="${BATS_TEST_TMPDIR}/distrobox.conf"
    local _probe="file=\"\$1\"; shift; . \"\${file}\"; printenv HERDR_SOCKET_PATH"
    bash -c 'source "$1"; enter_distrobox_conf_body dev' _ "${REPO_ROOT}/lib/enter.sh" >"${_conf}"
    run env HERDR_SOCKET_PATH=/host/herdr.sock sh -uc "${_probe}" sh "${_conf}" dev
    assert_failure 1
    assert_output ""
    run env HERDR_SOCKET_PATH=/host/herdr.sock sh -uc "${_probe}" sh "${_conf}" other
    assert_success
    assert_output "/host/herdr.sock"
}
