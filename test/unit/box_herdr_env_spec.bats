#!/usr/bin/env bats
# Covers the host-side distrobox.conf guard and the in-box login snippets.
load "${BATS_TEST_DIRNAME}/../helper/common"
bats_require_minimum_version 1.5.0

setup() {
    ENV_SH="${REPO_ROOT}/box/herdr-env.sh"
    ENV_FISH="${REPO_ROOT}/box/herdr-env.fish"
    MANIFEST="${REPO_ROOT}/box/dev.ini"
    # shellcheck source-path=SCRIPTDIR/../../lib
    # shellcheck source=enter.sh
    source "${REPO_ROOT}/lib/enter.sh"
}

# --- regression checks for removed login hooks ------------------------------

@test "there is no tmux wrapper: no box/tmux-guard.sh, no dpkg-divert, nothing installed at /usr/bin/tmux" {
    assert [ ! -e "${REPO_ROOT}/box/tmux-guard.sh" ]
    run grep -cE 'dpkg-divert|>/usr/bin/tmux|/usr/libexec/worktool|tmux\.real|/usr/local/bin/tmux' "${MANIFEST}"
    assert_output "0"
}

# --- #1129: the TMUX_TMPDIR flag and its directory hook are gone --------------

# herdr's socket lives in the box HOME's config dir, not the shared /tmp, so
# box/dev.ini pins HERDR_SOCKET_PATH (assemble supplies the value) instead of
# TMUX_TMPDIR, and no init hook creates a tmux socket directory any more.
@test "#1129: box/dev.ini forwards HERDR_SOCKET_PATH, not TMUX_TMPDIR, and has no hook that creates the tmux socket directory" {
    run grep -xF 'additional_flags="--env HERDR_SOCKET_PATH"' "${MANIFEST}"
    assert_success
    run grep -E '^(additional_flags|init_hooks)=.*TMUX_TMPDIR' "${MANIFEST}"
    assert_failure
}

# --- (1) the distrobox.conf line: drops HERDR_SOCKET_PATH / HERDR_PANE_ID for the box only ----

# Sources the managed line for box $1 in a POSIX sh under `set -u` (the
# line must be nounset-safe), with the rest of the arguments as "$@" - the
# arguments distrobox-enter was given - and HERDR_SOCKET_PATH (SOCKET_IN, default the host
# pane's) / HERDR_PANE_ID set. Prints what is left, and whether the positional
# parameters, the shell options and the loop variable are untouched.
_source_conf() {
    local _box="$1"
    shift
    local _conf="${BATS_TEST_TMPDIR}/distrobox.conf"
    enter_distrobox_conf_body "${_box}" >"${_conf}"
    local _probe="${BATS_TEST_TMPDIR}/conf-probe.sh"
    cat >"${_probe}" <<'EOF'
conf="$1"
shift
[ -n "${HERDR_SOCKET_PATH}" ] || unset HERDR_SOCKET_PATH
set -u
before_opts="$(set +o)"
before_args="$*"
. "${conf}"
printf 'HERDR_SOCKET_PATH=%s\n' "${HERDR_SOCKET_PATH-<unset>}"
printf 'HERDR_PANE_ID=%s\n' "${HERDR_PANE_ID-<unset>}"
[ "$*" = "${before_args}" ] && echo "args=unchanged"
[ "$(set +o)" = "${before_opts}" ] && echo "options=unchanged"
[ -z "${_worktool_a+x}${_worktool_n+x}${_worktool_v+x}" ] && echo "vars=unset"
EOF
    HERDR_SOCKET_PATH="${SOCKET_IN-/host/herdr.sock}" HERDR_PANE_ID="%3" sh "${_probe}" "${_conf}" "$@"
}

@test "the managed line is ONE line, names the box single-quoted, and unsets HERDR_SOCKET_PATH and HERDR_PANE_ID" {
    run enter_distrobox_conf_body dev
    assert_success
    assert_equal "${#lines[@]}" 1
    assert_output --partial "'dev'"
    assert_output --partial "unset HERDR_ENV HERDR_SOCKET_PATH HERDR_SESSION HERDR_WORKSPACE_ID HERDR_TAB_ID HERDR_PANE_ID HERDR_BIN_PATH"
}

# The target box is decided by distrobox-enter's OWN option grammar (pinned
# 1.8.2.5, its `while :; do case $1 in` loop), not by "some token equals
# the box name" (codex round 4 on PR #232):
#   - value-taking options: -n / --name (the box) and -a /
#     --additional-flags (engine flags): their VALUE is never a box name;
#   - every other option is a flag (-v -T -H -r -d -nw -Y --clean-path ...);
#   - every positional argument sets the name, so the LAST one wins;
#   - `--`, `-e`, `--exec` end the options: what follows is the command;
#   - with no name at all, DBX_CONTAINER_NAME (then upstream's default).
# `drop` = the run targets the box, so HERDR_SOCKET_PATH and HERDR_PANE_ID must not reach
# it; `keep` = another box, upstream behaviour.
@test "the line targets the box by distrobox-enter's option grammar (value-taking option x value = box x targeted)" {
    local _row _want _got
    local -a _args
    local -a _table=(
        # -n / --name: the value IS the box
        "drop|-n dev"
        "drop|--name dev -- sh -l"
        "keep|-n other"
        "keep|--name other -- dev"
        # -a / --additional-flags: a value equal to the box name is NOT the box
        "keep|-a dev"
        "keep|-a dev other"
        "keep|--additional-flags dev other -- herdr"
        "drop|-a dev dev"
        "drop|--additional-flags other dev"
        "drop|-a --tty -n dev"
        "keep|-a dev -n other"
        # positionals: the last one wins, after -n too
        "drop|dev"
        "drop|other dev"
        "keep|dev other"
        "keep|-n dev other"
        "drop|-n other dev"
        # flags take no value
        "drop|-nw dev"
        "drop|--no-workdir -T dev"
        "drop|-r -v -d --clean-path -Y -H dev"
        # the separator ends the options
        "drop|dev --"
        "drop|dev -- /usr/bin/env printenv"
        "drop|dev -e other"
        "keep|other -- dev"
        "keep|-e dev"
        "keep|--exec dev"
        "keep|--name other --exec -n dev"
        # no name at all
        "keep|"
        "keep|-nw"
        "keep|devx"
    )
    for _row in "${_table[@]}"; do
        _want="${_row%%|*}"
        read -r -a _args <<<"${_row#*|}"
        _got="$(_source_conf dev "${_args[@]}")"
        if [[ "${_want}" == "drop" ]]; then
            [[ "${_got}" == *"HERDR_SOCKET_PATH=<unset>"*"HERDR_PANE_ID=<unset>"* ]] \
                || fail "args '${_args[*]}': expected HERDR_SOCKET_PATH / HERDR_PANE_ID dropped, got: ${_got}"
        else
            [[ "${_got}" == *"HERDR_SOCKET_PATH=/host/herdr.sock"*"HERDR_PANE_ID=%3"* ]] \
                || fail "args '${_args[*]}': expected HERDR_SOCKET_PATH / HERDR_PANE_ID kept, got: ${_got}"
        fi
        [[ "${_got}" == *"args=unchanged"*"options=unchanged"*"vars=unset"* ]] \
            || fail "args '${_args[*]}': the line changed the sourcing shell: ${_got}"
    done
}

@test "DBX_CONTAINER_NAME names the box only when the command line names none" {
    DBX_CONTAINER_NAME=dev run _source_conf dev
    assert_success
    assert_line "HERDR_SOCKET_PATH=<unset>"
    assert_line "HERDR_PANE_ID=<unset>"
    DBX_CONTAINER_NAME=dev run _source_conf dev -nw -- herdr
    assert_line "HERDR_SOCKET_PATH=<unset>"
    DBX_CONTAINER_NAME=dev run _source_conf dev other
    assert_line "HERDR_SOCKET_PATH=/host/herdr.sock"
    DBX_CONTAINER_NAME=other run _source_conf dev dev
    assert_line "HERDR_SOCKET_PATH=<unset>"
    DBX_CONTAINER_NAME=other run _source_conf dev
    assert_line "HERDR_SOCKET_PATH=/host/herdr.sock"
}

@test "the box name is matched literally: a name with a dot does not match any character" {
    run _source_conf 'dev.1' devX1
    assert_line "HERDR_SOCKET_PATH=/host/herdr.sock"
    run _source_conf 'dev.1' dev.1 -- herdr
    assert_line "HERDR_SOCKET_PATH=<unset>"
    assert_line "HERDR_PANE_ID=<unset>"
}

@test "with no HERDR_SOCKET_PATH in the caller the line is a no-op and does not fail" {
    SOCKET_IN="" run _source_conf dev dev
    assert_success
    assert_line "HERDR_SOCKET_PATH=<unset>"
    assert_line "args=unchanged"
}

# --- (2) the box's login shells: installed byte for byte ---------------------

# Prints the base64 blob of the install hook of <dest> (mode <mode>) from
# box/dev.ini, failing when there is none.
_install_blob() {
    local _dest="$1" _mode="$2" _hook
    _hook="$(grep -F " >${_dest} " "${MANIFEST}")" || return 1
    [[ "${_hook}" =~ ^init_hooks=(mkdir\ -p\ [^ ]+\ \&\&\ )?echo\ ([A-Za-z0-9+/=]+)\ \|\ base64\ -d\ \>([^ ]+)\ \&\&\ chmod\ ([0-7]+)\ ([^ ]+)$ ]] \
        || return 1
    [[ "${BASH_REMATCH[3]}" == "${_dest}" && "${BASH_REMATCH[5]}" == "${_dest}" && "${BASH_REMATCH[4]}" == "${_mode}" ]] \
        || return 1
    printf '%s' "${BASH_REMATCH[2]}"
}

@test "box/dev.ini installs box/herdr-env.sh, byte for byte, at /etc/profile.d/worktool-herdr.sh (sh / bash login shells)" {
    local _blob
    _blob="$(_install_blob /etc/profile.d/worktool-herdr.sh 0644)" \
        || fail "no init hook installs box/herdr-env.sh at /etc/profile.d/worktool-herdr.sh, mode 0644"
    assert_equal "$(printf '%s' "${_blob}" | base64 -d | sha256sum)" "$(sha256sum <"${ENV_SH}")"
}

@test "box/dev.ini installs box/herdr-env.fish, byte for byte, at /etc/fish/conf.d/worktool-herdr.fish (fish)" {
    local _blob
    _blob="$(_install_blob /etc/fish/conf.d/worktool-herdr.fish 0644)" \
        || fail "no init hook installs box/herdr-env.fish at /etc/fish/conf.d/worktool-herdr.fish, mode 0644"
    assert_equal "$(printf '%s' "${_blob}" | base64 -d | sha256sum)" "$(sha256sum <"${ENV_FISH}")"
}

# Run the shipped hook under sh with its container paths isolated to the test.
_run_herdr_install_hook() {
    local _hook
    _hook="$(sed -n '/herdr-install\.sh/s/^init_hooks=//p' "${MANIFEST}")"
    [[ -n "${_hook}" ]] || return 1
    _hook="${_hook//\/usr\/local\/share\/worktool\/herdr/installer}"
    _hook="${_hook//\/usr\/local\/libexec\/worktool/state}"
    sh -eu -c "${_hook}"
}

@test "Herdr initialization warns on stderr when no installer is provided" {
    local stderr=""
    cd "${BATS_TEST_TMPDIR}"
    run --separate-stderr _run_herdr_install_hook
    assert_success
    assert_output ""
    assert_equal "${stderr}" "Warning: the herdr installer was not provided; skipping installation."
}

@test "Herdr initialization retries a failed install and skips installation after success" {
    cd "${BATS_TEST_TMPDIR}"
    mkdir -p installer state bin
    cat >bin/dpkg <<'STUB'
#!/bin/sh
printf 'amd64\n'
STUB
    chmod +x bin/dpkg
    PATH="${PWD}/bin:${PATH}"
    cat >installer/herdr-install.sh <<'STUB'
#!/bin/bash
set -euo pipefail
printf '%s\n' "$*" >>attempts
[[ -e allow-install ]]
STUB

    run _run_herdr_install_hook
    assert_failure 1
    assert [ ! -e state/herdr-init-done ]

    touch allow-install
    run _run_herdr_install_hook
    assert_success
    assert [ -f state/herdr-init-done ]

    run _run_herdr_install_hook
    assert_success
    run cat attempts
    assert_output $'--arch amd64\n--arch amd64'
}

@test "herdr-env.sh keeps exported pane context only for the box socket" {
    local box_home="${BATS_TEST_TMPDIR}/box [custom]"
    local host_config="${BATS_TEST_TMPDIR}/host/.config/herdr"
    local own_socket="${box_home}/.config/herdr/herdr.sock"
    mkdir -p "${host_config}" "${box_home}/.config/herdr"
    touch "${host_config}/herdr.sock" "${host_config}/config.toml"
    ln -s "${host_config}/config.toml" "${box_home}/.config/herdr/config.toml"
    local probe="${BATS_TEST_TMPDIR}/source-env-probe.sh"
    cat >"${probe}" <<'EOF'
before="$(set +o)"
. "$1"
[ "$(set +o)" = "${before}" ]
printf '%s\n' "${HERDR_SOCKET_PATH-<unset>}" "${HERDR_PANE_ID-<unset>}" \
    "${HERDR_SESSION-<unset>}" "${HERDR_FUTURE_VALUE-<unset>}" "${KEEP_ME}"
EOF

    local socket
    local -a socket_env
    for socket in '-' '' "${own_socket}" '/tmp/herdr.sock' \
        "${host_config}/herdr.sock" "${own_socket}.other"; do
        socket_env=(-u HERDR_SOCKET_PATH)
        if [[ "${socket}" != '-' ]]; then
            socket_env+=("HERDR_SOCKET_PATH=${socket}")
        fi
        run env "${socket_env[@]}" HOME="${box_home}" XDG_CONFIG_HOME="${host_config%/herdr}" \
            HERDR_PANE_ID=%3 HERDR_SESSION=host HERDR_FUTURE_VALUE='two words' KEEP_ME=yes \
            sh -eu "${probe}" "${ENV_SH}"
        assert_success
        if [[ "${socket}" == "${own_socket}" ]]; then
            assert_output "$(printf '%s\n' "${own_socket}" %3 host 'two words' yes)"
        else
            assert_output "$(printf '%s\n' '<unset>' '<unset>' '<unset>' '<unset>' yes)"
        fi
    done
}

@test "sh and Bash load the box herdr machine helper after dropping host pane context (#1137)" {
    local box_home="${BATS_TEST_TMPDIR}/box [custom]" shell
    mkdir -p "${box_home}/.config/herdr/shell"
    cat >"${box_home}/.config/herdr/shell/herdr-machine.bash" <<'HELPER'
worktool_herdr_machine_probe() {
    printf 'machine helper: %s\n' "${HERDR_SESSION-dropped}"
}
HELPER
    local probe="${BATS_TEST_TMPDIR}/load-machine-helper.sh"
    cat >"${probe}" <<'PROBE'
. "$1"
worktool_herdr_machine_probe
PROBE
    for shell in sh bash; do
        run env HOME="${box_home}" HERDR_SOCKET_PATH=/host/herdr.sock HERDR_SESSION=host \
            "${shell}" "${probe}" "${ENV_SH}"
        assert_success
        assert_output 'machine helper: dropped'
    done
}

@test "#1187: the masked session assertion rejects an empty response and a visible host session" {
    local check="${REPO_ROOT}/test/helper/herdr_hidden_sessions.jq"
    run jq -ef "${check}" <<<'{"sessions":[{"name":"default","default":true,"running":false}]}'
    assert_success
    run jq -ef "${check}" <<<'{"sessions":[{"name":"default","default":true,"running":false},{"name":"host-only","running":false}]}'
    assert_failure 1
    run jq -ef "${check}" <<<'{"sessions":[]}'
    assert_failure 1
}
