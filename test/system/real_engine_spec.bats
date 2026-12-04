#!/usr/bin/env bats
# test/system/real_engine_spec.bats - real docker engine (docker-in-docker),
# real-engine group of the system tier (M2)
#
# WHAT THIS PROVES
#   M2's "usable dev box" promise, end to end, against a REAL container
#   engine: the delivered wrapper `script/box/assemble.sh` with the DELIVERED
#   manifest box/dev.ini, through the REAL pinned distrobox (1.8.2.5), makes
#   a REAL dockerd create the `dev` box from ubuntu:26.04, distrobox-init
#   actually runs inside it and installs the manifest's additional_packages
#   (ripgrep fzf fish), and the box is usable: `distrobox enter dev --
#   rg --version` and `distrobox enter dev -- fzf --version` succeed. A
#   second assemble is idempotent (exit 0, still exactly one `dev`), and
#   `distrobox rm -f dev` removes the box.
#
#   M3 checks that Ghostty runs the enter.sh wrapper and reaches the box's
#   fish. The box ships pinned herdr and omits tmux (#1126, #1128).
#   Section (e3) runs the terminal chain with a live runner-side herdr
#   server and checks the default CLI route from several entry shapes (#1133).
#
#   M3 (issue #180): the FIRST enter runs through the delivered entry
#   setup-written command through script/box/enter.sh (issue #434),
#   and asserts that a real first initialisation is observable - the
#   first-launch notice, the host log path and progress lines on stderr -
#   and that the host log file exists and is not empty.
#
#   M3 (issues #150, #23) adds the enter-latency GATE: once the box is
#   initialised, the delivered `script/box/bench.sh` measures the real
#   enter latency (`--box dev --runs 5 --warmup 2`) with `--max-ms
#   ENTER_MAX_MS` (the < 300 ms target of doc/design.md, one constant
#   below); the case passes only when bench.sh exits 0, i.e. the SHELL
#   median (the user-perceived time to a prompt: enter + shell start-up)
#   is within the threshold. The shell metric is measured on the box's
#   fish (`--shell 'fish -c exit'`, issue #160): the 300 ms target of
#   issue #22 is judged on the shell the user actually gets, not on `sh`.
#   All three metric lines (enter, shell, and since issue #162 inbox: the
#   shell start-up clocked INSIDE the box by a bash timer, which proves the
#   in-box timer really prints a number on a real box) are still echoed
#   into the TAP stream as evidence. A negative case runs the same bench
#   with `--max-ms 1` and requires exit 1 plus bench.sh's threshold
#   message, so the gate is proven to bite on a real box - a green positive
#   case can never be a no-op threshold. The runtime decision (docker +
#   default runc stays; CI measured ~88 ms) is recorded in issue #22.
#
#   Issue #181 puts a quiet-host precondition in front of the gate: bench.sh
#   first waits for CPU pressure (PSI) `some avg10 <= 2.00` held for 5 s
#   (120 s at most on CI, where test.sh passes CI into the runner) and a
#   host that stays busy, or turns busy mid-run, is exit 3 (inconclusive).
#   Both cases here require their own verdict (0 / 1), so a 3 is red too:
#   CI never skips the gate because the runner is busy. Both cases also
#   require the precondition's evidence line (the PSI path, its value and
#   loadavg, or the warning that no PSI is readable) in the TAP stream.
#
# HOW (docker-in-docker; see doc/manifest.md 測試對應 and issue #129)
#   This spec runs ONLY inside the dedicated runner image
#   (dockerfile/Dockerfile.system-real, based on the official docker:dind
#   image) started with `docker run --rm --privileged` by
#   `script/test/test.sh --system-real`. The runner's entry script
#   (script/test/system-real-entry.sh) starts an isolated dockerd inside the
#   runner container, waits for it, then runs this spec through the normal
#   bats tier gate (--ci-system-real). Every container, image and volume the
#   test creates lives in that nested daemon and dies with the runner
#   container: the host daemon never sees the box. The host installs
#   nothing.
#
#   distrobox runs as root here (uid 0 inside the runner), which upstream
#   treats as "rootful, logged in as root": no sudo is prepended, the box
#   user is root with the fresh HOME below. That is fine for this proof and
#   is documented in doc/manifest.md.
#
# WHAT THIS DOES NOT PROVE
#   Real-host latency (the gate judges the DinD box on the CI runner; the
#   numbers of a real machine are collected in the human checklist, issue
#   #22), the terminal auto-enter flow, and the broader environment matrix
#   (real hardware, non-root user, other images) - those belong to M3/M5
#   and the human checklist.
#
# TIMEOUTS
#   Pulling ubuntu:26.04 and apt-installing distrobox's own dependencies plus
#   ripgrep/fzf/fish inside the box take minutes. Every long step is wrapped in
#   `timeout` with a generous but bounded budget, and every short engine
#   query (info / ps / inspect / logs, diagnostics included) goes through
#   `_docker`, which bounds it too - a wedged daemon cannot hold a case or
#   its failure diagnostics open. On failure the daemon log and the box's
#   own log are printed so a red run is diagnosable.

# Cases build on one another (one box created, used, then removed, with
# shared state in BATS_FILE_TMPDIR), so they stay serial within the file
# under `bats --jobs` (#689).
export BATS_NO_PARALLELIZE_WITHIN_FILE=true

load "${BATS_TEST_DIRNAME}/../helper/common"

# `run -127` (a control case asserting `command not found`) is a flagged
# run, which bats only accepts once the minimum version is declared.
bats_require_minimum_version 1.5.0

# Bounded budgets (seconds) for the long steps.
ASSEMBLE_TIMEOUT=600      # image pull + docker create (no start yet)
FIRST_ENTER_TIMEOUT=900   # first start: distrobox-init + apt installs
ENTER_TIMEOUT=300         # subsequent enters (box already initialised)
RM_TIMEOUT=120
QUERY_TIMEOUT=60          # short engine queries: info / ps / inspect / logs

# Enter-latency gate (M3, issue #23): the SHELL median bench.sh measures on
# the real box must not exceed this many milliseconds - the "< ~300 ms
# time to a prompt" performance target of doc/design.md. The number lives
# HERE only; doc/design.md and doc/manifest.md refer to this constant.
ENTER_MAX_MS=300

setup() {
    ASSEMBLE="${REPO_ROOT}/script/box/assemble.sh"
    BENCH="${REPO_ROOT}/script/box/bench.sh"
    ENTER="${REPO_ROOT}/script/box/enter.sh"

    # Hermetic distrobox environment: a fresh HOME (no ~/.distroboxrc, no
    # cache), docker selected explicitly, no desktop entry generation.
    #
    # The box persists across the cases in this file (create -> enter ->
    # idempotency -> rm) and its HOME is bind-mounted into it at create
    # time, so the HOME must be per-FILE (stable across cases), not the
    # per-test BATS_TEST_TMPDIR that bats removes after each case.
    export HOME="${BATS_FILE_TMPDIR}/home"
    mkdir -p "${HOME}"
    # Issue #198: the box's own HOME, requested with --home. Per-FILE for
    # the same reason as HOME, and deliberately NOT the default
    # ~/dev-box, so the case proves the requested path is the one used.
    BOX_HOME="${BATS_FILE_TMPDIR}/box-home"
    export DBX_CONTAINER_MANAGER=docker
    export DBX_CONTAINER_GENERATE_ENTRY=0

    # The ghostty cases (section (e), issue #172) write their config under
    # this HOME and read it back through a real ghostty, so the managed
    # block travels the same XDG path a user's would. The delivered
    # lib/enter.sh supplies the block markers and the composer, so the
    # test writes the SAME shape `just box setup` writes.
    export XDG_CONFIG_HOME="${HOME}/.config"
    # shellcheck source-path=SCRIPTDIR/../../lib
    # shellcheck source=enter.sh
    source "${REPO_ROOT}/lib/enter.sh"
    # GTK in a container with no GPU and no session bus: software X11 only.
    export LIBGL_ALWAYS_SOFTWARE=1
    export GDK_BACKEND=x11
    export XDG_RUNTIME_DIR="${BATS_FILE_TMPDIR}/run"
    mkdir -p "${XDG_RUNTIME_DIR}"
    chmod 700 "${XDG_RUNTIME_DIR}"
}

# --- bounded engine queries + diagnostics ------------------------------------

# Every short engine query goes through here: a hard bound (SIGTERM at
# QUERY_TIMEOUT, SIGKILL 5s later) so a wedged daemon cannot hang a case or
# the diagnostics that run when one fails.
_docker() {
    timeout -k 5 "${QUERY_TIMEOUT}" docker "$@"
}

# Names of every container the nested daemon knows about, one per line.
_container_names() {
    _docker ps -a --format '{{.Names}}'
}

# Count of containers named exactly $1.
_count_named() {
    _container_names | grep -c -x -- "$1" || true
}

# Print everything useful when a long step fails: the nested dockerd log
# (path exported by the runner entry) and the box's own log (distrobox-init
# output). bats shows a failed case's output, so plain echo is enough.
_diag() {
    echo "--- docker ps -a"
    _docker ps -a 2>&1 || true
    if [[ -n "${WORKTOOL_DOCKERD_LOG:-}" && -f "${WORKTOOL_DOCKERD_LOG}" ]]; then
        echo "--- dockerd log (tail): ${WORKTOOL_DOCKERD_LOG}"
        tail -n 60 "${WORKTOOL_DOCKERD_LOG}" 2>&1 || true
    fi
    if [[ "$(_count_named dev)" -gt 0 ]]; then
        echo "--- docker logs dev (tail)"
        _docker logs --tail 80 dev 2>&1 || true
    fi
}

# --- preflight: a live engine and the pinned distrobox -----------------------

@test "preflight (#1133): the runner ships the pinned herdr" {
    local pin
    pin="$(sed -n 's/^HERDR_VERSION=//p' "${REPO_ROOT}/box/herdr.pins")"
    run herdr --version
    assert_success
    assert_output "herdr ${pin}"
}

@test "preflight (#1133): the runner no longer ships tmux" {
    run command -v tmux
    assert_failure
}

@test "preflight: a real docker engine is live inside the runner" {
    run _docker info --format '{{.ServerVersion}} driver={{.Driver}} cgroup={{.CgroupDriver}}/{{.CgroupVersion}}'
    assert_success
    assert_output --regexp '^[0-9]+\.[0-9]+\.[0-9]+ driver=.+ cgroup=.+'
    echo "engine: ${output}"
}

@test "preflight: the real pinned distrobox is what runs" {
    [[ -n "${DISTROBOX_VERSION:-}" ]] \
        || fail "DISTROBOX_VERSION not set - this spec runs inside the system-real runner only"
    run distrobox --version
    assert_success
    assert_output "distrobox: ${DISTROBOX_VERSION}"
}

@test "preflight: no dev box exists before the run (fresh nested daemon)" {
    run _count_named dev
    assert_success
    assert_output "0"
}

# --- (b) real assemble: the box is created by the real engine ----------------

@test "real engine: assemble.sh with the delivered box/dev.ini creates the dev box from ubuntu:26.04" {
    # Issue #199: host user config for assemble to link into the box HOME
    # (read back inside the box by the #199 case below).
    # .ssh is not a default link (issue #1130): opt in the way a user does.
    mkdir -p "${HOME}/.ssh" "${XDG_CONFIG_HOME}/worktool"
    local _herdr="${XDG_CONFIG_HOME}/herdr"
    mkdir -p "${_herdr}/plugins" "${_herdr}/shell"
    touch "${_herdr}/config.toml"
    printf 'link=.ssh\n' >>"${XDG_CONFIG_HOME}/worktool/config"
    printf 'worktool-link-probe\n' >"${HOME}/.ssh/worktool-link-probe"
    printf '[user]\n\tname = worktool-link-probe\n' >"${HOME}/.gitconfig"
    cd "${REPO_ROOT}"
    run env SHELL=/bin/bash timeout "${ASSEMBLE_TIMEOUT}" "${ASSEMBLE}" --home "${BOX_HOME}" </dev/null
    [[ "${status}" -eq 0 ]] || _diag
    assert_success
    assert_output --partial "Distrobox 'dev' successfully created."
    assert_line "[INFO] box home: ${BOX_HOME} (user)"
    assert_line "[INFO] link: ${BOX_HOME}/.ssh -> ${HOME}/.ssh"
    assert_line "[INFO] link: ${BOX_HOME}/.gitconfig -> ${HOME}/.gitconfig"

    # Exactly one container named dev now exists in the nested daemon ...
    run _count_named dev
    assert_output "1"
    # ... created from the manifest's image, managed by distrobox.
    run _docker inspect dev --format '{{.Config.Image}} {{index .Config.Labels "manager"}}'
    assert_success
    assert_output "ubuntu:26.04 distrobox"
}

# Shared evidence interface, also exercised by the acceptance gate fixtures.
# shellcheck source=test/helper/diagnostics.bash
source "${BATS_TEST_DIRNAME}/../helper/diagnostics.bash"

# --- (c) the box is usable: the manifest tools run inside it -----------------

# shellcheck source=test/helper/cold_pty.bash
source "${BATS_TEST_DIRNAME}/../helper/cold_pty.bash"

# Issue #434: execute the command setup really writes before any first enter.
# A PTY supplies fish input while preserving the terminal entry command.
@test "ghostty chain cold start (#434): setup-written command reports continuous first-init progress and enters fish" {
    cd "${REPO_ROOT}"
    run "${REPO_ROOT}/script/box/setup.sh" --terminal ghostty --box dev
    assert_success
    local _body _command _log="${HOME}/.cache/worktool/dev-init.log"
    _body="$(enter_block_body "$(enter_ghostty_target)")"
    [[ "${_body}" == 'command = '* ]] || fail "setup wrote no managed command"
    _command="${_body#command = }"
    run _docker inspect --type container -f '{{.State.StartedAt}}' dev
    assert_success
    assert_output --regexp '^0001-01-01'
    WORKTOOL_INIT_INTERVAL=1 WORKTOOL_INIT_TIMEOUT="${FIRST_ENTER_TIMEOUT}" \
        run _cold_default_login "${_command}"
    [[ "${status}" -eq 0 ]] || _diag
    assert_success
    local _out _progress
    _out="$(tr '\r' '\n' <<<"${output}")"
    _progress="$(grep -E 'first launch: .+ - [0-9m]+s elapsed - ' <<<"${_out}" | sort -u | wc -l)" || _progress=0
    [[ "${_progress}" -ge 2 ]] || fail "expected changing progress, got ${_progress}: ${_out}"
    assert_output --partial "default-login comm=fish namespace="
    assert_output --partial "first launch of box 'dev'"
    assert_output --partial "full init log: ${_log}"
    assert_output --partial "initialisation complete after"
    [[ "${_out}" =~ cold-fish=[0-9]+\.[0-9]+ ]] || fail "the command did not enter fish: ${_out}"
    [[ "${_out}" == *"$(_dev_mntns)"* ]] || fail "fish did not run in the dev mount namespace"
    assert [ -s "${_log}" ]
    run grep -c 'container_setup_done' "${_log}"
    assert_success
    diagnostic_lines chain-cold "changing progress updates=${_progress}; setup command entered fish in dev"
}

@test "real engine: enter.sh --box dev -- rg --version prints a ripgrep version after cold init" {
    run timeout -k 5 "${ENTER_TIMEOUT}" "${ENTER}" --box dev -- rg --version </dev/null
    [[ "${status}" -eq 0 ]] || _diag
    assert_success
    assert_line --regexp '^ripgrep [0-9]+\.[0-9]+'
}

@test "real engine (#1231): box/dev.ini installs the SSH guard and refuses a host alias" {
    local config=/etc/ssh/ssh_config.d/00-worktool-host-guard.conf
    local guard=/usr/local/libexec/worktool/ssh-host-guard
    local alias=worktool-ssh-host.test

    run timeout -k 5 "${FIRST_ENTER_TIMEOUT}" "${ENTER}" --box dev -- test -r "${config}" </dev/null
    [[ "${status}" -eq 0 ]] || _diag
    [[ "${status}" -eq 0 ]] || fail "box/dev.ini did not install a readable ${config}: ${output}"
    run _docker exec dev test -x "${guard}"
    assert_success

    # Distrobox mounts the runner hosts file read-only in dev.
    printf '127.0.0.1 %s\n' "${alias}" >"${BATS_TEST_TMPDIR}/ssh-host-alias"
    cat "${BATS_TEST_TMPDIR}/ssh-host-alias" >>/etc/hosts
    run _docker exec dev getent ahostsv4 "${alias}"
    assert_success
    assert_output --partial '127.0.0.1'
    run timeout -k 5 "${ENTER_TIMEOUT}" "${ENTER}" --box dev -- \
        fish -lc "exec ssh -o BatchMode=yes -o ConnectTimeout=5 ${alias}" </dev/null
    refute_output --partial 'Shell "fish" is not executable'
    assert_failure 255
    assert_output --partial "ssh: refused to connect to ${alias}: it resolves to this machine"
    assert_output --partial "${config}"
}

@test "real engine: distrobox enter dev -- fzf --version prints a version" {
    cd "${REPO_ROOT}"
    run timeout "${ENTER_TIMEOUT}" distrobox enter dev -- fzf --version </dev/null
    [[ "${status}" -eq 0 ]] || _diag
    assert_success
    assert_line --regexp '^[0-9]+\.[0-9]+'
}

# Keep the removed package out of the dev box.
@test "real engine (#1128): distrobox enter dev -- command -v tmux finds nothing (the box has no tmux package)" {
    cd "${REPO_ROOT}"
    run timeout "${ENTER_TIMEOUT}" distrobox enter dev -- sh -c 'command -v tmux' </dev/null
    assert_failure
    assert_output ""
}

@test "real engine: distrobox enter dev -- fish --version prints a fish version (auto-enter prerequisite)" {
    cd "${REPO_ROOT}"
    run timeout "${ENTER_TIMEOUT}" distrobox enter dev -- fish --version </dev/null
    [[ "${status}" -eq 0 ]] || _diag
    assert_success
    assert_line --regexp '^fish, version [0-9]+\.[0-9]+'
    diagnostic_lines fish "${lines[@]}"
}

# --- (c2) the box's own HOME (issue #198) -------------------------------------

# The runner image prep also bakes Herdr into the box. Require init logs
# from the delivered installer so the baked layer alone cannot satisfy this.
@test "real engine (#1201): default assemble initializes Herdr with the pinned version and SHA-256" {
    cd "${REPO_ROOT}"
    local _pin
    _pin="$(sed -n 's/^HERDR_VERSION=//p' "${REPO_ROOT}/box/herdr.pins")"
    [[ -n "${_pin}" ]]
    run timeout "${ENTER_TIMEOUT}" distrobox enter dev -- herdr --version </dev/null
    [[ "${status}" -eq 0 ]] || _diag
    assert_success
    assert_output "herdr ${_pin}"
    diagnostic_lines herdr "${lines[@]}"

    local _arch _sha
    run _docker exec dev dpkg --print-architecture
    assert_success
    _arch="${output}"
    _sha="$(sed -n "s/^HERDR_SHA256_${_arch^^}=//p" "${REPO_ROOT}/box/herdr.pins")"
    run _docker exec dev sha256sum /usr/local/libexec/worktool/herdr
    assert_success
    assert_output "${_sha}  /usr/local/libexec/worktool/herdr"
    run _docker logs dev
    assert_success
    assert_line "herdr-install: herdr ${_pin} (${_arch}) verified and installed under /usr/local"
}

@test "real engine (#1126): distrobox enter dev -- herdr update is refused and the binary is not writable" {
    cd "${REPO_ROOT}"
    run timeout "${ENTER_TIMEOUT}" distrobox enter dev -- herdr update </dev/null
    assert_failure
    assert_output --partial "disabled"
    # shellcheck disable=SC2016  # the command substitution runs inside the box
    run timeout "${ENTER_TIMEOUT}" distrobox enter dev -- sh -c 'test "$(stat -c %U:%a /usr/local/libexec/worktool/herdr)" = root:555' </dev/null
    assert_success
}

@test "real engine (#198): \$HOME inside the box is the path assemble --home asked for" {
    # printenv prints the two values in the order asked, one per line.
    run timeout "${ENTER_TIMEOUT}" distrobox enter dev -- \
        printenv HOME DISTROBOX_HOST_HOME </dev/null
    [[ "${status}" -eq 0 ]] || _diag
    assert_success
    assert_equal "${lines[0]}" "${BOX_HOME}"
    assert_equal "${lines[1]}" "${HOME}"
    diagnostic_lines box-home "${lines[@]}"
    # distrobox created the directory on the host side, and recorded it.
    assert [ -d "${BOX_HOME}" ]
    run grep -x "home=${BOX_HOME}" "${XDG_CONFIG_HOME}/worktool/config"
    assert_success
}

# Issue #199 (ADR 0002 decision 3): the dev box has its own HOME (BOX_HOME,
# #198), so assemble.sh linked the host user config into it - the first
# assemble case writes that config before it runs. The tools inside the
# box find it where they look: at `$HOME/.ssh` and `$HOME/.gitconfig` of
# the box, not by a host path.
@test "real engine (#199): the user config linked into the box HOME is found at \$HOME inside the box" {
    # The links sit in the box HOME on the host side ...
    assert_equal "$(readlink "${BOX_HOME}/.ssh")" "${HOME}/.ssh"
    assert_equal "$(readlink "${BOX_HOME}/.gitconfig")" "${HOME}/.gitconfig"
    # ... and resolve INSIDE the box, where $HOME is the box's own HOME
    # (quoted heredoc: nothing expands on the host side).
    local _probe="${HOME}/link-probe.sh"
    cat >"${_probe}" <<'PROBE'
printf 'home=%s\n' "$HOME"
printf 'ssh=%s\n' "$(cat "$HOME/.ssh/worktool-link-probe")"
printf 'git=%s\n' "$(sed -n 's/^[[:space:]]*name = //p' "$HOME/.gitconfig")"
PROBE
    run timeout "${ENTER_TIMEOUT}" distrobox enter dev -- sh "${_probe}" </dev/null
    [[ "${status}" -eq 0 ]] || _diag
    assert_success
    assert_line "home=${BOX_HOME}"
    assert_line "ssh=worktool-link-probe"
    assert_line "git=worktool-link-probe"
    diagnostic_lines link "${lines[@]}"
}

# --- (d) enter latency: bench.sh gates the real box (--max-ms) ----------------

# Regex of one bench.sh millisecond value (`88.7`, `120.0`).
BENCH_NUM='[0-9]+(\.[0-9]+)?'

# Assert that the last `run` printed all three bench.sh metric lines
# (stdout); they must appear whether the threshold passed or not. The inbox
# line is the one that can only be produced by a timer that really ran
# inside the box and printed an integer (bench.sh aborts otherwise).
_assert_metric_lines() {
    assert_line --regexp "^enter: min=${BENCH_NUM} median=${BENCH_NUM} max=${BENCH_NUM} ms$"
    assert_line --regexp "^shell: min=${BENCH_NUM} median=${BENCH_NUM} max=${BENCH_NUM} ms$"
    assert_line --regexp "^inbox: min=${BENCH_NUM} median=${BENCH_NUM} max=${BENCH_NUM} ms$"
}

# Assert that the last `run` printed the quiet-host evidence (issue #181):
# the PSI file read, its value and loadavg - or the warning that no PSI
# file is readable and the run went unguarded.
_assert_quiet_host_evidence() {
    assert_line --regexp '^\[INFO\] host quiet: /.+ some avg10=[0-9.]+ <= 2\.00 for 5s; loadavg=.+$|^\[WARN\] no CPU pressure \(PSI\) readable .* measuring anyway; loadavg=.+$'
}

# The shell metric is measured on the box's fish (issue #160): `fish -c
# exit` is the cheapest fish start-up, i.e. the floor of "time to a fish
# prompt". This constant is what the gate below hands to bench.sh --shell.
BENCH_SHELL='fish -c exit'

# Assert that the last `run` timed fish for BOTH shell-shaped metrics, with
# the given warmup / runs counts: the host-side `shell` metric AND the
# in-box `inbox` timer (`bash -c <timer> bench-inbox fish -c exit`). Codex
# round 1 on PR #169: evidence that only names `sh -c :` cannot prove the
# in-box timer ever started fish, so the spec pins the command in both
# INFO lines (bench.sh names the timed command per metric).
_assert_fish_timed() {
    local _warmup="$1" _runs="$2"
    assert_line --regexp "^\[INFO\] shell: ${_warmup} warmup \+ ${_runs} run\(s\) of '.*[/]script/box/enter[.]sh' --distrobox '[^']+' --box 'dev' -- ${BENCH_SHELL}' done$"
    assert_line --regexp "^\[INFO\] inbox: ${_warmup} warmup \+ ${_runs} run\(s\) of '.*[/]script/box/enter[.]sh' --distrobox '[^']+' --box 'dev' -- bash -c <timer> bench-inbox ${BENCH_SHELL}' done$"
    refute_line --regexp "^\[INFO\] (shell|inbox): .* sh -c :' done$"
}

@test "real engine: bench.sh --box dev --runs 5 --warmup 2 --shell 'fish -c exit' --max-ms ENTER_MAX_MS exits 0 (enter-latency gate on fish) and prints the enter, shell and inbox metric lines" {
    cd "${REPO_ROOT}"
    # 3 metrics x (2 warmup + 5 runs) = 21 enters of an initialised box.
    # Exit 0 IS the gate: bench.sh returns 1 when the shell median exceeds
    # --max-ms, so a slow box (or a slow fish start-up) fails this case.
    run timeout "${ENTER_TIMEOUT}" bash "${BENCH}" \
        --box dev --runs 5 --warmup 2 --shell "${BENCH_SHELL}" \
        --max-ms "${ENTER_MAX_MS}" </dev/null
    [[ "${status}" -eq 0 ]] || _diag
    assert_success
    _assert_metric_lines
    # Both the shell metric and the in-box timer really ran fish.
    _assert_fish_timed 2 5
    _assert_quiet_host_evidence
    # The threshold was really evaluated (not merely accepted as an option).
    assert_line --regexp "^\[INFO\] shell median ${BENCH_NUM} ms within --max-ms ${ENTER_MAX_MS}$"
    diagnostic_lines bench "${lines[@]}"
}

@test "real engine: bench.sh --box dev --runs 1 --warmup 0 --shell 'fish -c exit' --max-ms 1 exits 1 with the threshold message (the gate bites on a real box)" {
    cd "${REPO_ROOT}"
    # 3 metrics x (0 warmup + 1 run) = 3 enters. A real engine round trip
    # is never below 1 ms, so the gate must refuse: exit 1, all three metric
    # lines still printed, the reason on stderr in bench.sh's own words.
    run timeout "${ENTER_TIMEOUT}" bash "${BENCH}" \
        --box dev --runs 1 --warmup 0 --shell "${BENCH_SHELL}" --max-ms 1 </dev/null
    [[ "${status}" -eq 1 ]] || _diag
    assert_failure 1
    _assert_metric_lines
    _assert_fish_timed 0 1
    _assert_quiet_host_evidence
    assert_line --regexp "^\[ERROR\] shell median ${BENCH_NUM} ms exceeds --max-ms 1$"
    refute_line --regexp '^\[INFO\] shell median .* within --max-ms'
    diagnostic_lines bench-gate "${lines[@]}"
}

# --- (e) the ghostty chain: a real window enters the real box ----------------
#
# Layer 2 of issue #172: a REAL ghostty, on a REAL (headless) X server,
# reading a REAL managed block, opens a window whose command enters the
# REAL box of the cases above and leaves a marker INSIDE it. Layer 1 (the
# display-free half: the block a real ghostty parses and resolves) is
# test/integration/ghostty_config_spec.bats.
#
# WHY THE WITNESS IS THE MARKER FILE, NOT GHOSTTY'S EXIT CODE
#   With `gtk-single-instance` on, a second `ghostty` only asks an existing
#   primary instance over D-Bus to open the window, and returns 0 without
#   waiting for the command it asked for - so exit 0 proves nothing about
#   that command. The test config therefore
#   pins `gtk-single-instance = false` (asserted below), and what a case
#   accepts as success is the marker the command wrote inside the box. The
#   last case in this section demonstrates the false positive on purpose.
#
# WHY IT CANNOT HANG
#   The config does NOT override `wait-after-command` (default false) or
#   `quit-after-last-window-closed` (default true on Linux), so ghostty
#   closes the window and exits by itself once the command returns; every
#   launch is additionally wrapped in `timeout -k` (_ghostty_run), and the
#   CI job has its own `timeout-minutes`. The deliberate-hang case proves
#   the second of the three bites.

# Budgets (seconds) for the ghostty cases.
GHOSTTY_CLI_TIMEOUT=60      # +version / +show-config: no window at all
GHOSTTY_CHAIN_TIMEOUT=180   # one windowed run of the whole chain
GHOSTTY_HANG_TIMEOUT=45     # the deliberate-hang case: must be REACHED

# Where the chain writes its evidence. HOME is the box's bind-mounted home
# (see setup), so a file the command writes inside the box shows up here.
# NOTE: this is a SHARED mount, not a namespace the runner cannot reach -
# what makes the marker in-box evidence is that the runner has no fish (the
# preflight case asserts that), the file is removed before every launch,
# and its content is produced by fish syntax plus the box's own node name,
# which the case compares against `docker inspect dev`.
_chain_marker() { printf '%s/ghostty-chain.txt\n' "${HOME}"; }
_chain_script() { printf '%s/ghostty-chain.fish\n' "${HOME}"; }

# The deliberate-hang case's own files: a READY marker the in-box command
# writes BEFORE blocking forever, and the fish payload that does it.
_hang_ready() { printf '%s/ghostty-hang-ready.txt\n' "${HOME}"; }
_hang_script() { printf '%s/ghostty-hang.fish\n' "${HOME}"; }

# Write the fish payload the chain runs INSIDE the box: it records the fish
# version (only fish sets FISH_VERSION, and this runner has no fish at
# all), the engine's container file it sees, the mount namespace it runs
# in, and the box's own node name. The negative herdr marker preserves the
# historical #179 regression check that Ghostty starts the box shell directly.
#
# THE CONTAINER IDENTITY (issue #179 asks for /run/.containerenv; codex
# round 1 on PR #232 asks for an assertion that holds on Docker AND
# Podman). /run/.containerenv is podman's file; docker writes /.dockerenv
# instead, and distrobox itself takes either as "in a container"
# (distrobox-init). So the payload records the one it sees (ctrenv=) and
# the case requires the file of the engine in use (_engine_ctrenv). That
# alone cannot tell the box from THIS runner - a docker container itself,
# with its own /.dockerenv - so the case also requires the mount namespace
# of the engine's own pid for the dev container (`inspect --format
# '{{.State.Pid}}'`, the same template on docker and podman): a process in
# the box shares it, a process on the runner does not.
_write_chain_script() {
    cat >"$(_chain_script)" <<EOF
set -l under_herdr no
for herdr_name in (set --names --export | string match 'HERDR_*')
    if test "\$herdr_name" != HERDR_SOCKET_PATH; or test "\$HERDR_SOCKET_PATH" != "\$HOME/.config/herdr/herdr.sock"
        set under_herdr yes
        break
    end
end
set -l ctrenv none
for f in /run/.containerenv /.dockerenv
    if test -e \$f
        set ctrenv \$f
        break
    end
end
printf '${CHAIN_MARKER_FORMAT}' "\$FISH_VERSION" \$ctrenv (readlink /proc/self/ns/mnt) "\$under_herdr" (uname -n) \
    >$(_chain_marker)
EOF
}

# The line the chain marker must hold: fish answered, seeing a container
# file, in some mount namespace, with no herdr in between, on some node
# name (the file, the namespace and the name are compared against the
# engine and the dev container below).
CHAIN_OK='^inbox-ok fish=[0-9]+\.[0-9]+[^ ]* ctrenv=(/run/\.containerenv|/\.dockerenv) mntns=mnt:\[[0-9]+\] herdr=no host=.+$'

# The container file the engine in use writes into every container:
# podman /run/.containerenv, docker /.dockerenv.
_engine_ctrenv() {
    case "${DBX_CONTAINER_MANAGER}" in
        podman) printf '/run/.containerenv\n' ;;
        docker) printf '/.dockerenv\n' ;;
        *) fail "no container file known for engine '${DBX_CONTAINER_MANAGER}'" ;;
    esac
}

# The mount namespace of the dev container, as the engine's pid for it
# sees it from here (distrobox shares the pid namespace, so it is visible).
# `inspect --format '{{.State.Pid}}'` is the same on docker and podman.
_dev_mntns() {
    local _pid
    _pid="$(timeout -k 5 "${QUERY_TIMEOUT}" "${DBX_CONTAINER_MANAGER}" inspect dev --format '{{.State.Pid}}')"
    readlink "/proc/${_pid}/ns/mnt"
}

# Assert the chain marker exists, holds CHAIN_OK, saw the engine's own
# container file, was written in the dev container's mount namespace (not
# the runner's) and names the dev box's own hostname as the engine reports
# it - so the line cannot have been produced anywhere else on this shared
# HOME mount. $1 tags the evidence.
_assert_chain_marker_in_box() {
    local _line _marker_ns _marker_host _box_host
    assert [ -f "$(_chain_marker)" ]
    _line="$(cat "$(_chain_marker)")"
    diagnostic_lines "$1" "${_line}"
    [[ "${_line}" =~ ${CHAIN_OK} ]] \
        || fail "chain marker '${_line}' does not match ${CHAIN_OK}"
    assert_equal "$(sed -nE 's/^inbox-ok .* ctrenv=([^ ]+) .*$/\1/p' "$(_chain_marker)")" "$(_engine_ctrenv)"
    _marker_ns="$(sed -nE 's/^inbox-ok .* mntns=([^ ]+) .*$/\1/p' "$(_chain_marker)")"
    assert_equal "${_marker_ns}" "$(_dev_mntns)"
    [[ "${_marker_ns}" != "$(readlink /proc/self/ns/mnt)" ]] \
        || fail "chain marker was written in the runner's own mount namespace ${_marker_ns}"
    _marker_host="$(sed -nE 's/^inbox-ok .* host=(.+)$/\1/p' "$(_chain_marker)")"
    _box_host="$(_docker inspect dev --format '{{.Config.Hostname}}')"
    assert_equal "${_marker_host}" "${_box_host}"
    diagnostic_in_box "$1" "${_marker_ns}" "${_marker_host}"
}

# Write the fish payload of the deliberate-hang case. It announces that it
# REALLY STARTED INSIDE THE BOX first, and only then blocks forever. That
# ready marker is what separates the two ways to collect a 124: "a command
# that had begun was cut at the budget" (what this case must prove) from
# "Xvfb / GTK / ghostty / distrobox enter wedged before the box was ever
# reached" (a different bug, and a false green if accepted here).
_write_hang_script() {
    cat >"$(_hang_script)" <<EOF
printf '${HANG_READY_FORMAT}' "\$FISH_VERSION" (uname -n) >$(_hang_ready)
exec sleep infinity
EOF
}

# Write the ghostty config the case under test uses, into the throwaway
# XDG_CONFIG_HOME: the false-positive guard first, then EXACTLY ONE real
# worktool managed block (composed by the delivered lib/enter.sh, markers
# and all) holding `command = $1`. Nothing else is set - in particular
# `wait-after-command` and `quit-after-last-window-closed` keep their
# defaults, which is what makes ghostty exit on its own.
_write_ghostty_config() {
    local _file
    _file="$(enter_ghostty_target)"
    mkdir -p "$(dirname -- "${_file}")"
    printf 'gtk-single-instance = false\n' >"${_file}"
    enter_block_compose "${_file}" "command = $1" >"${_file}.new"
    mv -f "${_file}.new" "${_file}"
}

# Launch ghostty on a throwaway X server under a hard bound of $1 seconds.
# LIBGL_ALWAYS_SOFTWARE / GDK_BACKEND keep GTK on the software X11 path in
# a container with no GPU; `xvfb-run -a` picks a free display number.
# Exit status is ghostty's (124 when the bound was reached).
_ghostty_run() {
    timeout -k 5 "$1" xvfb-run -a ghostty </dev/null
}

@test "preflight: the runner has a real ghostty and Xvfb, and no fish of its own" {
    run timeout -k 5 "${GHOSTTY_CLI_TIMEOUT}" ghostty +version
    assert_success
    assert_line --regexp '^Ghostty [0-9]+\.[0-9]+'
    diagnostic_lines ghostty "${lines[0]}"
    run command -v xvfb-run
    assert_success
    # The chain's evidence is "fish answered". The runner must not be able
    # to produce that itself: the only fish in this container tree is the
    # box's.
    run command -v fish
    assert_failure
}

@test "ghostty chain: the managed block pins gtk-single-instance = false (no D-Bus false positive)" {
    _write_ghostty_config "distrobox enter dev -- true"
    run env XDG_CONFIG_HOME="${XDG_CONFIG_HOME}" \
        timeout -k 5 "${GHOSTTY_CLI_TIMEOUT}" ghostty +show-config
    assert_success
    # The EFFECTIVE value, not the text on disk: `detect` must not be what
    # decides whether this window is real or forwarded to a background
    # process nobody reaps.
    assert_line 'gtk-single-instance = false'
    assert_line 'command = distrobox enter dev -- true'
}

@test "ghostty chain: a real window runs the managed block's command and leaves a marker INSIDE the box (fish, the box's mount namespace, no herdr)" {
    rm -f "$(_chain_marker)"
    _write_chain_script
    # The full chain #5 promises, in one command, but ending: ghostty ->
    # distrobox enter dev -> fish -> the marker. Issue #179: no herdr in
    # between; the script ends, `distrobox enter` returns and ghostty
    # closes the window.
    _write_ghostty_config "distrobox enter dev -- fish $(_chain_script)"
    run _ghostty_run "${GHOSTTY_CHAIN_TIMEOUT}"
    [[ "${status}" -eq 0 ]] || _diag
    assert_success
    # The witness: the file the command wrote inside the box.
    _assert_chain_marker_in_box chain
}

@test "ghostty chain: a command that has STARTED inside the box and never ends FAILS within its budget instead of hanging" {
    rm -f "$(_chain_marker)" "$(_hang_ready)"
    _write_hang_script
    # Same chain as the case above, but the in-box payload announces itself
    # and then blocks forever.
    _write_ghostty_config "distrobox enter dev -- fish $(_hang_script)"
    local _start="${SECONDS}" _elapsed _hang_status
    run _ghostty_run "${GHOSTTY_HANG_TIMEOUT}"
    _elapsed=$(( SECONDS - _start ))
    # Keep ghostty's own status: the `run cat` below would overwrite it.
    _hang_status="${status}"

    # (1) The thing being cut really was a running in-box command. Without
    # this, a 124 could just as well mean the window never opened or
    # `distrobox enter` wedged before reaching the box - a different bug,
    # and this case would be a false green.
    if [[ ! -f "$(_hang_ready)" ]]; then
        _diag
        fail "no ready marker at $(_hang_ready) after ${_elapsed}s (status ${_hang_status}): the in-box command never STARTED, so this 124 is a start-up / enter hang, not a bounded never-ending command"
    fi
    run cat "$(_hang_ready)"
    assert_success
    assert_line --regexp '^hang-ready fish=[0-9]+\.[0-9]+.* host=.+$'
    diagnostic_lines hang-ready "${lines[@]}"

    # (2) It was `timeout` that ended the run: 124 is its own "the bound
    # was reached" status, so the run was cut here and not left to the CI
    # job timeout.
    [[ "${_hang_status}" -eq 124 ]] || _diag
    assert_equal "${_hang_status}" "124"

    # (3) And it was cut AT the budget: the run lasted essentially the
    # whole budget (lower bound; `SECONDS` is integer, hence the 2s slack)
    # and did not drag on far past it (upper bound, covering the -k grace).
    assert [ "${_elapsed}" -ge $(( GHOSTTY_HANG_TIMEOUT - 2 )) ]
    assert [ "${_elapsed}" -lt $(( GHOSTTY_HANG_TIMEOUT + 30 )) ]

    # (4) The chain marker of the previous case is gone and was not
    # recreated: this payload never got past the sleep.
    assert [ ! -f "$(_chain_marker)" ]
    diagnostic_hang "${_elapsed}" "${GHOSTTY_HANG_TIMEOUT}" "${_hang_status}"
}

@test "ghostty chain: with gtk-single-instance on, a forwarded launch exits 0 while the command it asked for has not begun yet (the false positive the guard prevents)" {
    local _probe="${REPO_ROOT}/test/system/fixture/ghostty_single_instance.sh"
    run timeout -k 5 "${GHOSTTY_CHAIN_TIMEOUT}" bash "${_probe}" \
        "${BATS_TEST_TMPDIR}/si" </dev/null
    assert_success
    diagnostic_lines single-instance "${lines[@]}"
    # The fixture OBSERVES every line below; none of them is a fixed echo.
    #   The primary was really running before the second launch ...
    assert_line 'PRIMARY=up'
    #   ... the second launch reported success ...
    assert_line 'SECOND_RC=0'
    #   ... and returned far sooner than the command it asked for could
    #   ever take, since that command never ends. The threshold is
    #   generous on purpose: the claim is "did not wait for the command",
    #   not "within N seconds", and a tight number is only a way for a
    #   slow runner to go red. Measured at 0-1s.
    assert_line --regexp '^SECOND_ELAPSED=([0-9]|1[0-5])$'
    #   Read IMMEDIATELY AFTER the return (timestamp first, then the
    #   count - see the fixture header: neither is an atomic snapshot of
    #   the return instant). Still 1: the work this launch reported
    #   success for had not begun. A forwarded command fast enough to
    #   slip into that sampling gap would read 2 and fail the case, so
    #   the delay can only cost a pass, never buy one.
    assert_line 'STARTED_AT_RETURN=1'
    #   A second window command did begin ...
    assert_line 'FORWARDED_STARTED=yes'
    #   ... and its start time is MEASURED to be later than that return
    #   (mtime of its own start file vs the timestamp taken at return).
    assert_line 'FORWARDED_AFTER_RETURN=yes'
    assert_line --regexp '^FORWARDED_DELAY_MS=[1-9][0-9]*$'
    #   Both of this run's window commands are still running - asked of
    #   the command processes themselves: the pid each one recorded is
    #   present, its starttime is unchanged (so it is not a recycled pid)
    #   and it is not a zombie. `kill -0` alone would accept both of
    #   those; process-name or command-line scanning would be wrong too
    #   (the dev box's leftover sleeps share the runner's PID namespace
    #   under DinD, and `pgrep -f` matches the harness) ...
    assert_line 'RUNNING_COMMANDS=2'
    #   ... under the ghostty process that owns the bus name, which
    #   outlived the launch that "succeeded" (the wrapper, not the
    #   command's own shell - STARTED_AT_RETURN is what speaks for the
    #   command) ...
    assert_line 'PRIMARY_WRAPPER_ALIVE=yes'
    #   ... and no window command has returned at all.
    assert_line 'COMMAND_FINISHED=no'
    # That is the false positive: exit status alone is not a witness once
    # ghostty forwards over D-Bus. Which is why every case above pins
    # `gtk-single-instance = false` and judges on an in-box marker file.
}

# --- (e2) issue #175: the chain survives a desktop session's PATH ------------
#
# WHAT THIS ADDS TO THE CASES ABOVE
#   They all launch ghostty with the runner's full PATH, which holds
#   /usr/local/bin/distrobox - so a bare `distrobox` in the managed command
#   works and the real-machine bug of issue #175 is invisible. On a real
#   desktop the terminal is started by the session, inherits the systemd
#   user manager's PATH (no ~/.local/bin), and the bare name died with
#   `/bin/sh: 1: distrobox: not found`.
#
#   This case reproduces that PATH deliberately: a directory holding only
#   the container engine, plus /usr/bin:/bin - distrobox is NOT reachable
#   by name from it (the control assertion proves that first). What makes
#   the chain work anyway is the ABSOLUTE path the DELIVERED
#   script/box/setup.sh resolved into the managed block, which this case
#   reads back out of the file setup wrote.

# A PATH shaped like a desktop session's: the engine is reachable (a real
# GNOME session finds /usr/bin/docker), distrobox is not (it lives in
# /usr/local/bin here, as a user's lives in ~/.local/bin). Printed on
# stdout; the engine symlink is created under $1.
_desktop_path() {
    local _dir="$1"
    mkdir -p "${_dir}"
    ln -sf "$(command -v docker)" "${_dir}/docker"
    printf '%s:/usr/bin:/bin\n' "${_dir}"
}

@test "ghostty chain (#175): the absolute distrobox path just box setup writes enters the box from a desktop session's PATH" {
    local _setup="${REPO_ROOT}/script/box/setup.sh"
    local _gui_path _prog _ghostty_config _command
    _gui_path="$(_desktop_path "${BATS_FILE_TMPDIR}/desktop-bin")"

    # (1) The control: from that PATH, `distrobox` by name does not exist.
    # Without this the case could pass with the old bare-name command.
    run -127 env -i PATH="${_gui_path}" /bin/sh -c 'distrobox --version'
    assert_failure 127
    diagnostic_lines desktop-path "PATH=${_gui_path} has no distrobox by name"

    # (2) The DELIVERED setup.sh resolves it and writes the managed block.
    # The program is read back with the delivered decoder, so the assertion
    # travels through the same shell quoting setup.sh wrote (issue #175
    # round 1).
    run "${_setup}" --terminal ghostty --box dev
    assert_success
    _ghostty_config="$(enter_ghostty_target)"
    _prog="$(enter_body_distrobox "$(enter_block_body "${_ghostty_config}")")"
    [[ "${_prog}" == /* && -x "${_prog}" ]] \
        || fail "setup.sh wrote a command whose program is not an absolute executable: '${_prog}'"
    _command="$(enter_block_body "${_ghostty_config}")"
    run grep -qxF "command = $(enter_sh_squote "${REPO_ROOT}/script/box/enter.sh") --distrobox $(enter_sh_squote "${_prog}") --box 'dev'" \
        "${_ghostty_config}"
    assert_success
    diagnostic_lines setup-command "${_command}"

    # (3) The same distrobox program in the chain shape that ends by
    # itself, run by a real
    # ghostty window under the desktop PATH.
    rm -f "$(_chain_marker)"
    _write_chain_script
    _write_ghostty_config \
        "${_command#command = } -- fish $(_chain_script)"
    run env PATH="${_gui_path}" \
        timeout -k 5 "${GHOSTTY_CHAIN_TIMEOUT}" xvfb-run -a ghostty </dev/null
    [[ "${status}" -eq 0 ]] || _diag
    assert_success
    _assert_chain_marker_in_box chain-desktop-path
}

# --- (e3) issue #179: a host multiplexer must not capture the box -----------

_host_herdr() {
    timeout -k 5 "${QUERY_TIMEOUT}" env -u HERDR_ENV -u HERDR_SESSION \
        HERDR_SOCKET_PATH="${XDG_CONFIG_HOME}/herdr/herdr.sock" herdr "$@"
}

_start_host_herdr() {
    mkdir -p "${XDG_CONFIG_HOME}/herdr"
    env -u HERDR_ENV -u HERDR_SESSION HERDR_SOCKET_PATH="${XDG_CONFIG_HOME}/herdr/herdr.sock" \
        SHELL=/bin/bash herdr server </dev/null >"${BATS_TEST_TMPDIR}/host-herdr.log" 2>&1 3>&- &
    HOST_HERDR_PID=$!
    local attempt
    for ((attempt = 0; attempt < 100; attempt++)); do
        if _host_herdr status server --json | jq -e '.running' >/dev/null; then
            return 0
        fi
        sleep 0.1
    done
    cat "${BATS_TEST_TMPDIR}/host-herdr.log"
    fail "the runner's herdr fixture did not start"
}

# Only the fixture starters set these per-test PID variables. Check the box
# namespace before signaling a PID from the shared process namespace.
teardown() {
    local cleanup_rc=0
    local ssh_host_alias="${BATS_TEST_TMPDIR}/ssh-host-alias"
    if [[ -s "${ssh_host_alias}" ]]; then
        # Rewrite the runner's mounted hosts file in place.
        local hosts_without_alias="${BATS_TEST_TMPDIR}/hosts-without-ssh-alias"
        if awk -v entry="$(cat "${ssh_host_alias}")" '$0 != entry' /etc/hosts >"${hosts_without_alias}"; then
            cat "${hosts_without_alias}" >/etc/hosts || cleanup_rc=$?
        else
            cleanup_rc=$?
        fi
    fi
    if [[ -n "${HOST_SSH_GUARD_PROBE:-}" ]]; then
        _docker exec dev mv -T "${HOST_SSH_GUARD_PROBE}.original" "${HOST_SSH_GUARD_PROBE}" || cleanup_rc=$?
    fi
    if [[ -n "${HOST_SSHD_PID:-}" ]]; then
        if kill -0 "${HOST_SSHD_PID}" 2>/dev/null; then
            kill "${HOST_SSHD_PID}" || cleanup_rc=$?
        fi
        local sshd_rc=0
        wait "${HOST_SSHD_PID}" || sshd_rc=$?
        if [[ "${sshd_rc}" -ne 0 && "${sshd_rc}" -ne 143 ]]; then
            diagnostic_lines remote-herdr "runner sshd exited with status ${sshd_rc}"
            cleanup_rc="${sshd_rc}"
        fi
    fi
    if [[ -n "${REMOTE_HERDR_CONTAINER:-}" ]]; then
        _docker rm -f "${REMOTE_HERDR_CONTAINER}" >/dev/null || cleanup_rc=$?
    fi
    if [[ -n "${REMOTE_HERDR_SSH_DIR:-}" ]]; then
        rm -rf -- "${REMOTE_HERDR_SSH_DIR}" || cleanup_rc=$?
        if [[ -e "${BATS_TEST_TMPDIR}/saved-box-ssh" || -L "${BATS_TEST_TMPDIR}/saved-box-ssh" ]]; then
            mv -T "${BATS_TEST_TMPDIR}/saved-box-ssh" "${REMOTE_HERDR_SSH_DIR}" || cleanup_rc=$?
        fi
    fi
    if [[ -s "${BOX_HERDR_PID_FILE:-}" ]]; then
        local _pid _pid_namespace _dev_namespace
        read -r _pid <"${BOX_HERDR_PID_FILE}"
        if [[ -d "/proc/${_pid}" ]]; then
            if _pid_namespace="$(readlink "/proc/${_pid}/ns/mnt")" &&
                _dev_namespace="$(_dev_mntns)" &&
                [[ "${_pid_namespace}" == "${_dev_namespace}" ]]; then
                kill "${_pid}"
            else
                diagnostic_lines box-herdr "could not verify fixture PID ${_pid}; leaving cleanup to the runner"
            fi
        fi
    fi
    if [[ -n "${HOST_HERDR_PID:-}" ]]; then
        if kill -0 "${HOST_HERDR_PID}" 2>/dev/null; then
            kill "${HOST_HERDR_PID}"
        fi
        local _wait_rc=0
        wait "${HOST_HERDR_PID}" || _wait_rc=$?
        [[ "${_wait_rc}" -eq 0 || "${_wait_rc}" -eq 143 ]] \
            || fail "the runner's herdr fixture exited with status ${_wait_rc}"
    fi
    [[ "${cleanup_rc}" -eq 0 ]] || fail "SSH fixture cleanup failed with status ${cleanup_rc}"
}

@test "#179 chain (#1133): the delivered Ghostty command enters the box with a host herdr server running" {
    local _setup="${REPO_ROOT}/script/box/setup.sh" _body _file
    _start_host_herdr

    # The command exactly as the delivered setup.sh writes it.
    run "${_setup}" --terminal ghostty --box dev
    assert_success
    _file="$(enter_ghostty_target)"
    _body="$(enter_block_body "${_file}")"
    [[ "${_body}" == "command = "*" --box 'dev'" ]] \
        || fail "setup.sh wrote an unexpected managed body: '${_body}'"

    rm -f "$(_chain_marker)"
    _write_chain_script
    _write_ghostty_config "${_body#command = }"
    printf 'input = "raw:fish %s; exit\\n"\n' "$(_chain_script)" >>"${_file}"
    run _ghostty_run "${GHOSTTY_CHAIN_TIMEOUT}"
    [[ "${status}" -eq 0 ]] || _diag
    assert_success
    _assert_chain_marker_in_box host-herdr-chain

    _host_herdr status server --json | jq -e '.running'
}

# Issue #1129 (ADR-0026): assemble pins HERDR_SOCKET_PATH to the box's own
# HOME (<box HOME>/.config/herdr/herdr.sock), whatever the caller exports,
# and passes no TMUX_TMPDIR.
@test "real engine (#1129): distrobox enter dev -- printenv HERDR_SOCKET_PATH is the socket under the box HOME" {
    cd "${REPO_ROOT}"
    run env -u HERDR_SOCKET_PATH -u HERDR_SESSION timeout "${ENTER_TIMEOUT}" \
        distrobox enter dev -- printenv HERDR_SOCKET_PATH </dev/null
    [[ "${status}" -eq 0 ]] || _diag
    assert_success
    assert_output "${BOX_HOME}/.config/herdr/herdr.sock"
    run env -u TMUX_TMPDIR timeout "${ENTER_TIMEOUT}" \
        distrobox enter dev -- sh -c 'printenv TMUX_TMPDIR' </dev/null
    assert_failure
    assert_output ""
}

# The box reads the host settings through real assemble links. A deliberately
# invalid key proves that herdr reads config.toml even without a running TUI.
@test "real engine (#1137): herdr reads shared settings without sharing socket or sessions" {
    cd "${REPO_ROOT}"
    local host_config="${HOME}/.config/herdr"
    mkdir -p "${host_config}"/{plugins/probe,sessions/host-probe-session}
    touch "${host_config}/herdr.sock"
    printf 'worktool_probe_unknown_key = true\n' >"${host_config}/config.toml"
    cat >"${host_config}/plugins/probe/herdr-plugin.toml" <<'PLUGIN'
id = "worktool.probe"
name = "Worktool test plugin"
version = "0.1.0"
min_herdr_version = "0.9.5"
PLUGIN
    run timeout "${ASSEMBLE_TIMEOUT}" "${ASSEMBLE}" </dev/null
    [[ "${status}" -eq 0 ]] || _diag
    assert_success

    run _docker exec dev env HOME="${BOX_HOME}" XDG_CONFIG_HOME="${BOX_HOME}/.config" \
        herdr config check
    assert_failure 1
    assert_output --partial 'worktool_probe_unknown_key'
    printf 'onboarding = false\n' >"${host_config}/config.toml"

    local box_config="${BOX_HOME}/.config/herdr"
    run _docker exec dev test -d "${box_config}"
    assert_success
    run _docker exec dev test ! -L "${box_config}"
    assert_success
    run _docker exec dev test ! -e "${box_config}/herdr.sock"
    assert_success
    run _docker exec dev test ! -e "${box_config}/sessions/host-probe-session"
    assert_success
    run _docker exec dev env HOME="${BOX_HOME}" XDG_CONFIG_HOME="${BOX_HOME}/.config" \
        herdr plugin link "${box_config}/plugins/probe" --disabled
    assert_success
    assert_output --partial 'worktool.probe'

    local socket="${box_config}/herdr.sock" _attempt
    local -a box_env=(env HOME="${BOX_HOME}" XDG_CONFIG_HOME="${BOX_HOME}/.config"
        XDG_STATE_HOME="${BOX_HOME}/.local/state" HERDR_SOCKET_PATH="${socket}")
    run _docker exec -d dev "${box_env[@]}" herdr server
    assert_success
    for _attempt in {1..10}; do
        run _docker exec dev "${box_env[@]}" herdr status server
        [[ "${status}" -eq 0 && "${output}" == *'status: running'* ]] && break
        sleep 1
    done
    assert_success
    assert_output --partial 'status: running'
    assert_output --partial "${socket}"
    refute_output --partial "${host_config}"

    run _docker exec dev "${box_env[@]}" herdr session list --json
    assert_success
    assert_output --partial "${BOX_HOME}/.config/herdr/herdr.sock"
    refute_output --partial 'host-probe-session'
    refute_output --partial "${host_config}"

    run _docker exec dev "${box_env[@]}" herdr server stop
    assert_success

    # Even an entire-directory link now resolves to the settings-only view.
    local control="${BOX_HOME}/herdr-whole-directory-control"
    mkdir -p "${control}/.config"
    ln -s "${host_config}" "${control}/.config/herdr"
    run _docker exec dev test ! -e "${control}/.config/herdr/herdr.sock"
    assert_success
    run _docker exec dev env -u HERDR_SOCKET_PATH HOME="${control}" \
        XDG_CONFIG_HOME="${control}/.config" herdr session list --json
    assert_success
    refute_output --partial 'host-probe-session'
}

# Each probe prints a routing decision and two independently queried lists.
# Herdr 0.9.5 resolves status and server stop through the same active API
# socket. Observe that socket with status; never submit a stop request.
_write_herdr_probe() {
    cat >"${1}" <<'PROBE'
set -eu
printf 'herdr-env=%s\n' "$(env | awk '/^HERDR_/ {print}' | sort | paste -sd ' ' -)"
herdr status server --json
herdr session list --json
herdr pane list
PROBE
}

_herdr_routes_to_box() {
    jq -e --arg socket "${BOX_HOME}/.config/herdr/herdr.sock" \
        ".running and .socket == \$socket" <<<"$1"
}

_herdr_probe_records() {
    printf '%s\n' "$@" |
        jq -cs 'if length == 3 then .[] else error("expected three Herdr responses") end'
}

_assert_box_herdr() {
    local _context="$1" _response
    local -a _records
    shift
    assert_equal "${_context}" "herdr-env=HERDR_SOCKET_PATH=${BOX_HOME}/.config/herdr/herdr.sock"
    _response="$(_herdr_probe_records "$@")"
    mapfile -t _records <<<"${_response}"
    _herdr_routes_to_box "${_records[0]}"
    jq -e --arg socket "${BOX_HOME}/.config/herdr/herdr.sock" \
        ".sessions | length == 1 and .[0].running and .[0].socket_path == \$socket" <<<"${_records[1]}"
    jq -e '.result.panes | any(.label == "box-only") and all(.label != "host-only")' <<<"${_records[2]}"
}

_label_herdr_pane() {
    local _label="$1" _cwd="$2" _new_pane
    shift 2
    _new_pane="$("$@" workspace create --cwd "${_cwd}" | jq -er '.result.root_pane.pane_id')" || return
    "$@" pane rename "${_new_pane}" "${_label}" >/dev/null || return
    printf '%s\n' "${_new_pane}"
}

_start_box_herdr() {
    local _probe="${1}"
    BOX_HERDR_PID_FILE="${BATS_TEST_TMPDIR}/box-herdr.pid"
    _docker exec -d -e "HOME=${BOX_HOME}" -e "XDG_CONFIG_HOME=${BOX_HOME}/.config" dev sh -ec \
        "printf '%s\n' \"\$\$\" >\"\$1\"; exec herdr server" sh "${BOX_HERDR_PID_FILE}"
    local _deadline=$((SECONDS + 15))
    while :; do
        if [[ -S "${BOX_HOME}/.config/herdr/herdr.sock" ]] &&
            timeout -k 1 2 distrobox enter dev -- herdr status server --json |
                jq -e '.running' >/dev/null; then
            break
        fi
        [[ "${SECONDS}" -lt "${_deadline}" ]] || fail "the box herdr fixture did not start"
        sleep 0.1
    done
    [[ -s "${BOX_HERDR_PID_FILE}" ]] || fail "the box herdr fixture did not write its PID"
    local _pid _pid_namespace _dev_namespace
    read -r _pid <"${BOX_HERDR_PID_FILE}"
    [[ -e "/proc/${_pid}/ns/mnt" ]] \
        || fail "the box herdr PID ${_pid} is not visible in the runner's /proc; the fixture requires a shared PID namespace"
    _pid_namespace="$(readlink "/proc/${_pid}/ns/mnt")"
    _dev_namespace="$(_dev_mntns)"
    assert_equal "${_pid_namespace}" "${_dev_namespace}"
    diagnostic_lines box-herdr "pid=${_pid} mntns=${_pid_namespace}"
    _label_herdr_pane box-only "${BOX_HOME}" \
        timeout -k 5 "${QUERY_TIMEOUT}" distrobox enter dev -- herdr
    _write_herdr_probe "${_probe}"
}

_probe_entry_shape() {
    local _shape="${1}" _probe="${2}" _probe_output
    shift 2
    local -a _enter _probe_lines
    case "${_shape}" in
        positional) _enter=(distrobox enter dev) ;;
        named) _enter=(distrobox enter --name dev) ;;
        wrapper) _enter=("${ENTER}" --box dev) ;;
    esac
    _probe_output="$(env "$@" timeout -k 5 "${ENTER_TIMEOUT}" "${_enter[@]}" -- sh "${_probe}" </dev/null)" \
        || fail "${_shape} entry failed: ${_probe_output}"
    mapfile -t _probe_lines <<<"${_probe_output}"
    diagnostic_lines "${_shape}" "${_probe_lines[@]}"
    _assert_box_herdr "${_probe_lines[@]}"
}

_probe_herdr_entry_shapes() {
    local _probe="$1" _host_cfg="${XDG_CONFIG_HOME}/herdr" _box_cfg="${BOX_HOME}/.config/herdr"
    shift
    local _shared _shape _shared_contents
    for _shared in off on; do
        if [[ "${_shared}" == off ]]; then
            rm -f "${_box_cfg}/config.toml" "${_box_cfg}/plugins"
        else
            ln -s "${_host_cfg}/config.toml" "${_box_cfg}/config.toml"
            ln -s "${_host_cfg}/plugins" "${_box_cfg}/plugins"
            _shared_contents="$(timeout -k 5 "${ENTER_TIMEOUT}" distrobox enter dev -- \
                cat "${_box_cfg}/config.toml" "${_box_cfg}/plugins/fixture" </dev/null)"
            assert_equal "${_shared_contents}" $'# herdr fixture config\nshared-plugin'
        fi
        diagnostic_lines shared-config "${_shared}"
        for _shape in positional named wrapper; do
            _probe_entry_shape "${_shape}" "${_probe}" "$@"
        done
    done
}

_probe_host_paths() {
    local _host_cfg="$1" _check_paths="${BATS_TEST_TMPDIR}/host-paths.sh" _host_paths
    local -a _mount_lines
    local _probe_status=0
    cat >"${_check_paths}" <<'PROBE'
visible=0
for config do
    for path in "$config/herdr.sock" "$config/sessions"; do
        if test -e "$path"; then
            printf 'visible: %s\n' "$path"
            visible=1
        else
            printf 'absent: %s\n' "$path"
        fi
    done
done
exit "$visible"
PROBE
    _host_paths="$(timeout -k 5 "${ENTER_TIMEOUT}" distrobox enter dev -- sh "${_check_paths}" \
        "${_host_cfg}" "/run/host${_host_cfg}" </dev/null)" || _probe_status=$?
    mapfile -t _mount_lines <<<"${_host_paths}"
    diagnostic_lines host-paths "${_mount_lines[@]}"
    assert_equal "${_probe_status}" 0
}

_probe_from_host_pane() {
    local _pane="${1}" _probe="${2}" _config_home="${3}"
    local _output="${BATS_TEST_TMPDIR}/pane.out" _pane_done="${BATS_TEST_TMPDIR}/pane.done"
    local _runner="${BATS_TEST_TMPDIR}/from-pane.sh" _command _attempt
    rm -f "${_pane_done}"
    cat >"${_runner}" <<'PROBE'
set -eu
test "${HERDR_ENV-}" = 1
printf 'pane-socket=%s\n' "$HERDR_SOCKET_PATH"
export XDG_CONFIG_HOME="$3"
exec "$1" --box dev -- sh "$2" </dev/null
PROBE
    # printf %q quotes the fixture paths for the runner pane's Bash.
    printf -v _command 'bash %q %q %q %q >%q 2>&1; echo $? >%q' \
        "${_runner}" "${ENTER}" "${_probe}" "${_config_home}" "${_output}" "${_pane_done}"
    _host_herdr pane run "${_pane}" "${_command}" >/dev/null
    for ((_attempt = 0; _attempt < 300; _attempt++)); do
        if [[ -s "${_pane_done}" ]]; then
            cat "${_output}"
            return "$(cat "${_pane_done}")"
        fi
        sleep 0.1
    done
    [[ ! -f "${_output}" ]] || cat "${_output}"
    fail "the probe in the runner's herdr pane did not finish"
}

@test "real engine (#1137): entering with host XDG_CONFIG_HOME still routes herdr to the box" {
    local host_xdg="${BATS_TEST_TMPDIR}/host-config"
    local probe="${BATS_TEST_TMPDIR}/shared-entry.sh"
    mkdir -p "${host_xdg}/herdr/sessions/host-xdg-probe"
    _start_box_herdr "${probe}"

    run env XDG_CONFIG_HOME="${host_xdg}" timeout -k 5 "${ENTER_TIMEOUT}" \
        distrobox enter dev -- sh "${probe}" </dev/null
    assert_success
    refute_output --partial 'host-xdg-probe'
    _assert_box_herdr "${lines[@]}"
}

@test "real engine (#1133): herdr CLI routes to the box for each entry shape and shared config state" {
    local _host_cfg="${XDG_CONFIG_HOME}/herdr"
    local _probe="${BATS_TEST_TMPDIR}/route.sh" _setup="${REPO_ROOT}/script/box/setup.sh"
    local _pane _box_pid
    run "${_setup}" --terminal ghostty --box dev
    assert_success
    _start_box_herdr "${_probe}"
    read -r _box_pid <"${BOX_HERDR_PID_FILE}"

    mkdir -p "${_host_cfg}/plugins" "${_host_cfg}/sessions/host-only"
    printf '# herdr fixture config\n' >"${_host_cfg}/config.toml"
    printf 'shared-plugin\n' >"${_host_cfg}/plugins/fixture"
    _host_herdr status server --json | jq -e '.running == false'
    _probe_herdr_entry_shapes "${_probe}" -u HERDR_SOCKET_PATH -u HERDR_SESSION -u HERDR_ENV

    _start_host_herdr
    assert [ "${HOST_HERDR_PID}" != "${_box_pid}" ]
    diagnostic_lines host-herdr "pid=${HOST_HERDR_PID}"
    _pane="$(_label_herdr_pane host-only "${HOME}" _host_herdr)"
    _probe_host_paths "${_host_cfg}"

    _probe_herdr_entry_shapes "${_probe}" HERDR_SOCKET_PATH="${_host_cfg}/herdr.sock" \
        HERDR_ENV=1 HERDR_PANE_ID="${_pane}" HERDR_SESSION=host-only

    # Exercise a real pane, then bypass the managed distrobox.conf with an
    # empty host XDG config root to check that the mask still blocks access.
    run _probe_from_host_pane "${_pane}" "${_probe}" "${XDG_CONFIG_HOME}"
    assert_success
    assert_line --index 0 "pane-socket=${_host_cfg}/herdr.sock"
    _assert_box_herdr "${lines[@]:1}"

    local _unguarded="${BATS_TEST_TMPDIR}/unguarded-config"
    mkdir "${_unguarded}"
    local _check="${BATS_TEST_TMPDIR}/unguarded-route.sh"
    cat >"${_check}" <<'PROBE'
set -eu
test "${HERDR_ENV-}" = 1
test -n "${HERDR_SOCKET_PATH-}"
test ! -e "$HERDR_SOCKET_PATH"
herdr status server --json
PROBE
    run _probe_from_host_pane "${_pane}" "${_check}" "${_unguarded}"
    assert_success
    assert_line --index 0 "pane-socket=${_host_cfg}/herdr.sock"
    jq -e '.running == false' <<<"${lines[1]}"

    # Point another config root at the host directory to check both the
    # explicit socket path and session discovery without the box pin.
    local _linked="${BATS_TEST_TMPDIR}/linked-config"
    local _session_check="${REPO_ROOT}/test/helper/herdr_hidden_sessions.jq" _host_sessions
    _host_sessions="$(_host_herdr session list --json)"
    jq -e '.sessions | any(.name == "host-only")' <<<"${_host_sessions}"
    run jq -ef "${_session_check}" <<<"${_host_sessions}"
    assert_failure 1
    mkdir "${_linked}"
    ln -s "${_host_cfg}" "${_linked}/herdr"
    run timeout -k 5 "${ENTER_TIMEOUT}" distrobox enter dev -- \
        env -u HERDR_SOCKET_PATH "XDG_CONFIG_HOME=${_linked}" herdr session list --json </dev/null
    assert_success
    jq -ef "${_session_check}" <<<"${output}"
    _host_herdr status server --json | jq -e '.running'
}

@test "real engine (#1132): fish startup keeps only the box socket and its pane context" {
    local own_socket="${BOX_HOME}/.config/herdr/herdr.sock"
    local host_config="${HOME}/.config/herdr"
    mkdir -p "${host_config}" "${BOX_HOME}/.config/herdr"
    touch "${host_config}/herdr.sock" "${host_config}/config.toml"
    ln -sf "${host_config}/config.toml" "${BOX_HOME}/.config/herdr/config.toml"

    run _docker exec dev sh -ec '
        test ! -e /etc/profile.d/worktool-tmux.sh
        test ! -e /etc/fish/conf.d/worktool-tmux.fish
        test -r /etc/fish/conf.d/worktool-herdr.fish
    '
    assert_success

    local socket
    local -a socket_env
    for socket in '-' '' "${own_socket}" /tmp/herdr.sock "${host_config}/herdr.sock"; do
        socket_env=(-u HERDR_SOCKET_PATH)
        if [[ "${socket}" != '-' ]]; then
            socket_env+=("HERDR_SOCKET_PATH=${socket}")
        fi
        run _docker exec dev env "${socket_env[@]}" HOME="${BOX_HOME}" \
            XDG_CONFIG_HOME="${BOX_HOME}/.config" HERDR_PANE_ID=%3 HERDR_SESSION=host \
            HERDR_FUTURE_VALUE='two words' KEEP_ME=yes fish -c 'env | sort'
        assert_success
        assert_line 'KEEP_ME=yes'
        if [[ "${socket}" == "${own_socket}" ]]; then
            assert_line "HERDR_SOCKET_PATH=${own_socket}"
            assert_line 'HERDR_PANE_ID=%3'
            assert_line 'HERDR_SESSION=host'
            assert_line 'HERDR_FUTURE_VALUE=two words'
        else
            refute_line --regexp '^HERDR_'
        fi
    done
}

@test "real engine (#1137): installed sh and fish startup load the shared machine helper" {
    cd "${REPO_ROOT}"
    local shell_dir="${HOME}/.config/herdr/shell"
    mkdir -p "${shell_dir}"
    cat >"${shell_dir}/herdr-machine.bash" <<'HELPER'
worktool_herdr_machine_probe() { printf '%s\n' 'sh machine helper'; }
worktool_herdr_machine_status() { herdr machine status "$1" --json; }
HELPER
    cat >"${shell_dir}/herdr-machine.fish" <<'HELPER'
function worktool_herdr_machine_probe
    echo 'fish machine helper'
end
function worktool_herdr_machine_status
    herdr machine status $argv[1] --json
end
HELPER
    run timeout "${ASSEMBLE_TIMEOUT}" "${ASSEMBLE}" </dev/null
    [[ "${status}" -eq 0 ]] || _diag
    assert_success

    run _docker exec dev env HOME="${BOX_HOME}" sh -ec \
        '. /etc/profile.d/worktool-herdr.sh; worktool_herdr_machine_probe'
    assert_success
    assert_output 'sh machine helper'
    run _docker exec dev env HOME="${BOX_HOME}" XDG_CONFIG_HOME="${BOX_HOME}/.config" \
        fish -c worktool_herdr_machine_probe
    assert_success
    assert_output 'fish machine helper'
}

# --- SSH remote fixture (#1135) --------------------------------------------
# The dev box shares the runner's network. The sibling's bridge address is
# reachable from that namespace without publishing a port on the runner.
_box_remote_herdr() {
    _docker exec -e "HOME=${BOX_HOME}" -e "XDG_CONFIG_HOME=${BOX_HOME}/.config" \
        -e "XDG_STATE_HOME=${BATS_TEST_TMPDIR}/client-state" dev herdr "$@"
}

_prepare_remote_client() {
    if [[ -e "${BOX_HOME}/.ssh" || -L "${BOX_HOME}/.ssh" ]]; then
        mv "${BOX_HOME}/.ssh" "${BATS_TEST_TMPDIR}/saved-box-ssh"
    fi
    REMOTE_HERDR_SSH_DIR="${BOX_HOME}/.ssh"
    install -d -m 0700 "${REMOTE_HERDR_SSH_DIR}"
}

_start_remote_herdr() {
    _prepare_remote_client
    local key="${REMOTE_HERDR_SSH_DIR}/fixture_key" ip host_key deadline
    _docker exec dev ssh-keygen -q -t ed25519 -N '' -f "${key}"
    # The runner also tags its customised dev image ubuntu:26.04.
    # Resolve the sibling's base from the registry, outside that setup.
    QUERY_TIMEOUT="${ASSEMBLE_TIMEOUT}" _docker build --pull \
        --build-arg "APT_MIRROR=${WORKTOOL_APT_MIRROR:-}" \
        -t worktool-herdr-remote:local -f "${REPO_ROOT}/dockerfile/Dockerfile.herdr-remote" "${REPO_ROOT}"

    REMOTE_HERDR_NAME="ci-sibling-${BATS_RUN_TMPDIR##*-}-${BATS_TEST_NUMBER}"
    REMOTE_HERDR_CONTAINER="$(_docker run -d --network bridge --hostname "${REMOTE_HERDR_NAME}" \
        --mount "type=bind,src=${key}.pub,dst=/fixture/authorized_key,readonly" \
        worktool-herdr-remote:local "${REMOTE_HERDR_NAME}")"
    ip="$(_docker inspect --format '{{.NetworkSettings.Networks.bridge.IPAddress}}' "${REMOTE_HERDR_CONTAINER}")"
    [[ -n "${ip}" ]] || fail "the sibling did not receive a bridge address"
    deadline=$((SECONDS + 30))
    until timeout 1 bash -c "exec 9<>\"/dev/tcp/\$1/22\"" bash "${ip}" 2>/dev/null; do
        if (( SECONDS >= deadline )); then
            _docker logs "${REMOTE_HERDR_CONTAINER}"
            fail "the sibling SSH server did not start"
        fi
        sleep 0.1
    done
    host_key="$(_docker exec "${REMOTE_HERDR_CONTAINER}" cat /run/sshd/fixture_key.pub)"
    printf '%s %s\n' "${ip}" "${host_key}" >"${REMOTE_HERDR_SSH_DIR}/known_hosts"
    cat >"${REMOTE_HERDR_SSH_DIR}/config" <<CONFIG
Host ci-sibling
    HostName ${ip}
    User root
    IdentityFile "${key}"
    IdentitiesOnly yes
    UserKnownHostsFile "${REMOTE_HERDR_SSH_DIR}/known_hosts"
    StrictHostKeyChecking yes
    BatchMode yes
    ConnectTimeout 5
CONFIG
}
@test "real engine (#1135): machine add without a TTY reaches the sibling herdr server" {
    _start_remote_herdr

    run _box_remote_herdr machine add ci-sibling --remote-session ci --label ci-remote </dev/null
    if [[ "${status}" -ne 0 ]]; then
        _docker logs "${REMOTE_HERDR_CONTAINER}"
    fi
    assert_success
    diagnostic_lines remote-herdr "machine add completed without a TTY"

    run _box_remote_herdr machine status --json
    assert_success
    jq -e 'any(.[]; .label == "ci-remote" and .status == "reachable")' <<<"${output}"

    run _box_remote_herdr --machine ci-remote workspace list
    assert_success
    jq -e --arg name "${REMOTE_HERDR_NAME}" \
        'any(.result.workspaces[]; .label == $name)' <<<"${output}"
}

@test "real engine (#1135): the saved machine reports an agent from the sibling process" {
    _start_box_herdr "${BATS_TEST_TMPDIR}/box-probe"
    _start_host_herdr
    _start_remote_herdr

    run _box_remote_herdr machine add ci-sibling --remote-session ci --label ci-remote </dev/null
    assert_success
    run _box_remote_herdr --machine ci-remote agent list
    assert_success
    jq -e 'any(.result.agents[]; .name == "ci-remote-only-agent")' <<<"${output}"

    local list_agents
    for list_agents in _box_remote_herdr _host_herdr; do
        run "${list_agents}" agent list
        assert_success
        jq -e 'all(.result.agents[]; .name != "ci-remote-only-agent")' <<<"${output}"
    done

    local remote_host remote_pid box_pid
    remote_host="$(_docker exec "${REMOTE_HERDR_CONTAINER}" cat /proc/sys/kernel/hostname)"
    assert_equal "${remote_host}" "${REMOTE_HERDR_NAME}"
    assert [ "${remote_host}" != "$(hostname)" ]
    assert [ "${remote_host}" != "$(_docker exec dev hostname)" ]

    # docker top reports PIDs as seen by the runner, so all three PIDs
    # are compared in the same namespace.
    remote_pid="$(_docker top "${REMOTE_HERDR_CONTAINER}" -eo pid,args |
        awk '$2 ~ /(^|\/)herdr$/ && $3 == "--session" && $4 == "ci" && $5 == "server" {print $1}')"
    [[ "${remote_pid}" =~ ^[0-9]+$ ]] || fail "expected one sibling Herdr PID, got '${remote_pid}'"
    read -r box_pid <"${BOX_HERDR_PID_FILE}"
    assert [ "${remote_pid}" != "${box_pid}" ]
    assert [ "${remote_pid}" != "${HOST_HERDR_PID}" ]
    diagnostic_lines remote-herdr "hostname=${remote_host}; pid=${remote_pid}; box pid=${box_pid}; runner pid=${HOST_HERDR_PID}"
}

_start_host_sshd() {
    local key="${BATS_TEST_TMPDIR}/host-sshd-key" port
    # GNU parallel already brings Perl into the runner. Ask the kernel for
    # an unused loopback port before handing it to sshd.
    port="$(perl -MIO::Socket::INET -e \
        'print IO::Socket::INET->new(LocalAddr => "127.0.0.1", LocalPort => 0, Listen => 1)->sockport')"
    HOST_SSHD_PORT="${port}"
    _prepare_remote_client
    install -D -m 0755 "${BATS_TEST_DIRNAME}/fixture/herdr-ssh-probe.sh" "${BATS_TEST_TMPDIR}/bin/ssh"
    ssh-keygen -q -t ed25519 -N '' -f "${key}"
    install -d -m 0755 /run/sshd
    /usr/sbin/sshd -D -e -f /dev/null -h "${key}" -p "${port}" \
        -o ListenAddress=127.0.0.1 -o PidFile=none -o AuthorizedKeysFile=none \
        -o PasswordAuthentication=no -o KbdInteractiveAuthentication=no -o LogLevel=VERBOSE \
        </dev/null >"${BATS_TEST_TMPDIR}/host-sshd.log" 2>&1 3>&- &
    HOST_SSHD_PID=$!
    local deadline=$((SECONDS + 10))
    until grep -Fq "Server listening on 127.0.0.1 port ${port}." "${BATS_TEST_TMPDIR}/host-sshd.log"; do
        if ! kill -0 "${HOST_SSHD_PID}" 2>/dev/null || (( SECONDS >= deadline )); then
            cat "${BATS_TEST_TMPDIR}/host-sshd.log"
            fail "the runner sshd failed to bind its ephemeral port"
        fi
        sleep 0.1
    done
    # The TCP probe must succeed from the box before checking Herdr's refusal.
    until _docker exec dev timeout 1 bash -c "exec 9<>\"/dev/tcp/127.0.0.1/\$1\"" bash "${port}" 2>/dev/null; do
        if (( SECONDS >= deadline )); then
            cat "${BATS_TEST_TMPDIR}/host-sshd.log"
            fail "the runner SSH listener is not reachable from dev"
        fi
        sleep 0.1
    done
    kill -0 "${HOST_SSHD_PID}"
    # Wait for the successful TCP control probe to appear in sshd's log.
    until grep -q '^Connection from ' "${BATS_TEST_TMPDIR}/host-sshd.log"; do
        if (( SECONDS >= deadline )); then
            cat "${BATS_TEST_TMPDIR}/host-sshd.log"
            fail "the runner SSH listener did not log the TCP control probe"
        fi
        sleep 0.1
    done
    printf 'Host localhost\n    Port %s\n    BatchMode yes\n    ConnectTimeout 5\n' "${port}" \
        >"${REMOTE_HERDR_SSH_DIR}/config"
}

_seed_host_machine() {
    # Machine add itself requires a working SSH target. Use a catalog fixture
    # to exercise the user's saved-machine path after a target points at host.
    local catalog="${BATS_TEST_TMPDIR}/client-state/herdr/client"
    install -d -m 0700 "${catalog}"
    (umask 077; cat >"${catalog}/endpoints.json" <<'JSON'
{"version":1,"ssh":[{"id":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","label":"ci-host","target":"localhost","session":"default","enabled":true}]}
JSON
    )
}

_herdr_host_ssh() {
    _docker exec -e "HOME=${BOX_HOME}" -e "XDG_CONFIG_HOME=${BOX_HOME}/.config" \
        -e "XDG_STATE_HOME=${BATS_TEST_TMPDIR}/client-state" \
        -e "PATH=${BATS_TEST_TMPDIR}/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin" \
        -e "WORKTOOL_SSH_PORT_LOG=${BATS_TEST_TMPDIR}/herdr-ssh-ports" \
        -e "WORKTOOL_SSH_REFUSAL_LOG=${BATS_TEST_TMPDIR}/host-ssh-refusals" \
        -e "WORKTOOL_SSH_CONTROL=${WORKTOOL_SSH_CONTROL:-0}" dev herdr "$@"
}

_install_host_ssh_guard_probe() {
    local guard=/usr/local/libexec/worktool/ssh-host-guard
    local probe="${BATS_TEST_TMPDIR}/guard-probe"
    install -m 0555 "${BATS_TEST_DIRNAME}/fixture/herdr-ssh-guard-probe.sh" "${probe}"
    _docker exec dev mv -T "${guard}" "${guard}.original"
    HOST_SSH_GUARD_PROBE="${guard}"
    _docker exec dev install -m 0555 "${probe}" "${guard}"
}

_assert_herdr_ssh_targets_listener() {
    local -a ports
    mapfile -t ports <"${BATS_TEST_TMPDIR}/herdr-ssh-ports"
    assert [ "${#ports[@]}" -gt 0 ]
    local port
    for port in "${ports[@]}"; do
        assert_equal "${port}" "${HOST_SSHD_PORT}"
    done
}

_assert_herdr_ssh_reaches_listener() {
    local before after
    before="$(grep -c '^Connection from ' "${BATS_TEST_TMPDIR}/host-sshd.log")"
    : >"${BATS_TEST_TMPDIR}/herdr-ssh-ports"
    WORKTOOL_SSH_CONTROL=1 run _herdr_host_ssh "$@" </dev/null
    # The listener accepts the TCP connection and rejects authentication.
    assert_failure 1
    _assert_herdr_ssh_targets_listener
    after="$(grep -c '^Connection from ' "${BATS_TEST_TMPDIR}/host-sshd.log")"
    assert [ "${after}" -gt "${before}" ]
}

@test "real engine (#1135): host sshd listens on a port from the ephemeral range" {
    _start_host_sshd
    local first last
    read -r first last </proc/sys/net/ipv4/ip_local_port_range
    assert [ "${HOST_SSHD_PORT}" -ge "${first}" ]
    assert [ "${HOST_SSHD_PORT}" -le "${last}" ]
}

@test "real engine (#1135): Herdr rejects the runner SSH endpoint without changing its server" {
    _start_host_herdr
    _start_host_sshd
    _seed_host_machine
    _install_host_ssh_guard_probe

    local status_before workspaces_before
    status_before="$(_host_herdr status server --json)"
    workspaces_before="$(_host_herdr workspace list | jq -c '.result.workspaces')"

    run _box_remote_herdr machine list --json
    assert_success
    jq -e 'any(.[]; .label == "ci-host" and .target == "localhost" and .enabled)' <<<"${output}"

    : >"${BATS_TEST_TMPDIR}/herdr-ssh-ports"
    run _herdr_host_ssh --remote localhost </dev/null
    assert_failure 1
    _assert_herdr_ssh_targets_listener
    run grep -F 'ssh: refused to connect to localhost:' "${BATS_TEST_TMPDIR}/host-ssh-refusals"
    assert_success
    assert_output --partial '00-worktool-host-guard.conf'
    : >"${BATS_TEST_TMPDIR}/host-ssh-refusals"
    : >"${BATS_TEST_TMPDIR}/herdr-ssh-ports"
    run _herdr_host_ssh --machine ci-host workspace list
    assert_failure 1
    _assert_herdr_ssh_targets_listener
    run grep -F 'ssh: refused to connect to localhost:' "${BATS_TEST_TMPDIR}/host-ssh-refusals"
    assert_success
    assert_output --partial '00-worktool-host-guard.conf'

    # Herdr can collapse the proxy's stderr into a transport error. The TCP
    # control is the only connection sshd should have received.
    run grep -c '^Connection from ' "${BATS_TEST_TMPDIR}/host-sshd.log"
    assert_success
    assert_output 1

    _assert_herdr_ssh_reaches_listener --remote localhost
    _assert_herdr_ssh_reaches_listener --machine ci-host workspace list

    kill -0 "${HOST_HERDR_PID}"
    assert_equal "$(_host_herdr status server --json)" "${status_before}"
    assert_equal "$(_host_herdr workspace list | jq -c '.result.workspaces')" "${workspaces_before}"
    diagnostic_lines remote-herdr "both routes rejected the runner's SSH endpoint"
}

@test "real engine (#1137): installed sh, Bash and fish helpers query the remote fixture" {
    _start_remote_herdr
    run _box_remote_herdr machine add ci-sibling --remote-session ci --label ci-remote </dev/null
    assert_success

    local shell
    local -a env_args=(-e "HOME=${BOX_HOME}" -e "XDG_CONFIG_HOME=${BOX_HOME}/.config"
        -e "XDG_STATE_HOME=${BATS_TEST_TMPDIR}/client-state")
    for shell in sh bash; do
        run _docker exec "${env_args[@]}" dev "${shell}" -ec \
            '. /etc/profile.d/worktool-herdr.sh; worktool_herdr_machine_status ci-remote'
        assert_success
        jq -e 'any(.[]; .label == "ci-remote" and .status == "reachable")' <<<"${output}"
    done
    run _docker exec "${env_args[@]}" dev fish -c 'worktool_herdr_machine_status ci-remote'
    assert_success
    jq -e 'any(.[]; .label == "ci-remote" and .status == "reachable")' <<<"${output}"
    diagnostic_lines remote-herdr "sh, Bash and fish helpers reported ci-remote reachable"
}

# --- (f) idempotency: assembling again neither errors nor duplicates ---------

@test "real engine: a second assemble.sh run exits 0 and does not duplicate the dev box" {
    cd "${REPO_ROOT}"
    run timeout "${ASSEMBLE_TIMEOUT}" "${ASSEMBLE}" </dev/null
    [[ "${status}" -eq 0 ]] || _diag
    assert_success
    # Upstream's own idempotency message (distrobox-assemble): the existing
    # box is left alone, nothing is re-created.
    assert_output --partial "dev already exists"
    refute_output --partial "successfully created"
    # Issue #198: no --home given, so the recorded user choice is reused -
    # the same HOME the box has, hence no refusal.
    assert_line "[INFO] box home: ${BOX_HOME} (user)"
    run _count_named dev
    assert_output "1"
    # And it is still the same usable box.
    run timeout "${ENTER_TIMEOUT}" distrobox enter dev -- rg --version </dev/null
    [[ "${status}" -eq 0 ]] || _diag
    assert_success
    assert_line --regexp '^ripgrep [0-9]+\.[0-9]+'
}

@test "real engine (#198): assemble with a DIFFERENT --home is refused (exit 1) and the box keeps its HOME" {
    cd "${REPO_ROOT}"
    local _other="${BATS_FILE_TMPDIR}/other-home"
    run timeout "${ASSEMBLE_TIMEOUT}" "${ASSEMBLE}" --home "${_other}" </dev/null
    assert_failure 1
    assert_line --partial "[ERROR] box 'dev' already exists with HOME ${BOX_HOME}"
    assert_line "[ERROR]   distrobox rm dev"
    refute_output --partial "Creating dev"
    assert [ ! -e "${_other}" ]
    run _count_named dev
    assert_output "1"
    run timeout "${ENTER_TIMEOUT}" distrobox enter dev -- printenv HOME </dev/null
    assert_success
    assert_output "${BOX_HOME}"
    run grep -x "home=${BOX_HOME}" "${XDG_CONFIG_HOME}/worktool/config"
    assert_success
}

# --- (g) teardown: distrobox rm removes the box ------------------------------

@test "real engine: distrobox rm -f dev removes the box from the engine" {
    run timeout "${RM_TIMEOUT}" distrobox rm -f dev </dev/null
    [[ "${status}" -eq 0 ]] || _diag
    assert_success
    run _count_named dev
    assert_output "0"
}
