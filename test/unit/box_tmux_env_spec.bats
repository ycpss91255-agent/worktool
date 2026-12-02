#!/usr/bin/env bats
# test/unit/box_tmux_env_spec.bats - the box's tmux ENVIRONMENT (issue #179)
#
# WHAT THIS PROVES
#   Distrobox copies the caller's environment before launching a command
#   in the box. A host herdr pane exports HERDR_SOCKET_PATH and other
#   HERDR_* variables that would otherwise reach the box.
#
#   (1) distrobox-enter itself sources distrobox's user config
#       ($XDG_CONFIG_HOME/distrobox/distrobox.conf) before it copies the
#       environment. `just box setup` keeps a managed block there that
#       clears the host herdr variables for the selected box.
#
#   (2) the box's login shells, as a second line for a run that did not
#       read that config: box/tmux-env.sh (/etc/profile.d, sh / bash) and
#       box/tmux-env.fish (/etc/fish/conf.d) drop a TMUX that does not name
#       a socket under the box's own TMUX_TMPDIR, TMUX_PANE with it.
#
#   And there is no tmux wrapper any more: /usr/bin/tmux in the box is the
#   packaged binary, not moved aside, not replaced.
#
# HOW
#   (1) sources the managed line in POSIX sh with distrobox-enter's
#   argument shapes and host HERDR_SOCKET_PATH / HERDR_PANE_ID set.
#   (2) sources box/tmux-env.sh with every class of TMUX x TMUX_TMPDIR.
#   The real distrobox-enter path is proven by
#   test/system/real_enter_env_spec.bats (the pinned distrobox, dry-run).
#
load "${BATS_TEST_DIRNAME}/../helper/common"

setup() {
    ENV_SH="${REPO_ROOT}/box/tmux-env.sh"
    ENV_FISH="${REPO_ROOT}/box/tmux-env.fish"
    MANIFEST="${REPO_ROOT}/box/dev.ini"
    BOX_TMPDIR="/home/u/dev-box/.cache/tmux"
    HOST_TMUX="/tmp/tmux-1000/default,4242,0"
    # shellcheck source-path=SCRIPTDIR/../../lib
    # shellcheck source=enter.sh
    source "${REPO_ROOT}/lib/enter.sh"
}

# --- no tmux wrapper: the packaged binary stays where it is ------------------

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

@test "box/dev.ini installs box/tmux-env.sh, byte for byte, at /etc/profile.d/worktool-tmux.sh (sh / bash login shells)" {
    local _blob
    _blob="$(_install_blob /etc/profile.d/worktool-tmux.sh 0644)" \
        || fail "no init hook installs box/tmux-env.sh at /etc/profile.d/worktool-tmux.sh, mode 0644"
    assert_equal "$(printf '%s' "${_blob}" | base64 -d | sha256sum)" "$(sha256sum <"${ENV_SH}")"
}

@test "box/dev.ini installs box/tmux-env.fish, byte for byte, at /etc/fish/conf.d/worktool-tmux.fish (fish)" {
    local _blob
    _blob="$(_install_blob /etc/fish/conf.d/worktool-tmux.fish 0644)" \
        || fail "no init hook installs box/tmux-env.fish at /etc/fish/conf.d/worktool-tmux.fish, mode 0644"
    assert_equal "$(printf '%s' "${_blob}" | base64 -d | sha256sum)" "$(sha256sum <"${ENV_FISH}")"
}

# --- (2) the box's login shells: the keep / drop rule ------------------------

# Sources box/tmux-env.sh in a POSIX sh with the given TMUX / TMUX_TMPDIR
# (`-` = unset, empty = set but empty) and TMUX_PANE=%3, then reports what
# is left, and that the shell carried on with its options untouched.
_source_env_sh() {
    local _tmux="$1" _tmpdir="$2"
    local -a _env=(env -u TMUX -u TMUX_TMPDIR TMUX_PANE=%3)
    [[ "${_tmux}" == "-" ]] || _env+=("TMUX=${_tmux}")
    [[ "${_tmpdir}" == "-" ]] || _env+=("TMUX_TMPDIR=${_tmpdir}")
    local _probe="${BATS_TEST_TMPDIR}/source-env-probe.sh"
    cat >"${_probe}" <<'EOF'
before="$(set +o)"
. "$1"
printf 'TMUX=%s\n' "${TMUX-<unset>}"
printf 'TMUX_PANE=%s\n' "${TMUX_PANE-<unset>}"
printf 'TMUX_TMPDIR=%s\n' "${TMUX_TMPDIR-<unset>}"
[ "$(set +o)" = "${before}" ] && echo "options=unchanged"
echo "sourced=ok"
EOF
    "${_env[@]}" sh "${_probe}" "${ENV_SH}"
}

# TMUX classes x TMUX_TMPDIR classes (`-` = unset). TMUX is kept, and
# TMUX_PANE with it, only when TMUX_TMPDIR is non-empty and TMUX names a
# socket under it.
@test "tmux-env.sh keeps TMUX / TMUX_PANE only for a socket under the box's TMUX_TMPDIR (TMUX x TMUX_TMPDIR table)" {
    local _own="${BOX_TMPDIR}/tmux-1000/default,77,1"
    local _row _want _tmux _tmpdir _got
    local -a _table=(
        "drop|${HOST_TMUX}|${BOX_TMPDIR}"
        "keep|${_own}|${BOX_TMPDIR}"
        "drop|${BOX_TMPDIR}-evil/tmux-1000/default,1,0|${BOX_TMPDIR}"
        "drop|-|${BOX_TMPDIR}"
        "drop|${HOST_TMUX}|"
        "drop|${_own}|"
        "drop|${HOST_TMUX}|-"
        "drop|${_own}|-"
    )
    for _row in "${_table[@]}"; do
        IFS='|' read -r _want _tmux _tmpdir <<<"${_row}"
        _got="$(_source_env_sh "${_tmux}" "${_tmpdir}")"
        if [[ "${_want}" == "keep" ]]; then
            [[ "${_got}" == *"TMUX=${_tmux}"*"TMUX_PANE=%3"* ]] \
                || fail "TMUX='${_tmux}' TMUX_TMPDIR='${_tmpdir}': expected kept, got: ${_got}"
        else
            [[ "${_got}" == *"TMUX=<unset>"*"TMUX_PANE=<unset>"* ]] \
                || fail "TMUX='${_tmux}' TMUX_TMPDIR='${_tmpdir}': expected dropped, got: ${_got}"
        fi
        [[ "${_got}" == *"options=unchanged"*"sourced=ok"* ]] \
            || fail "TMUX='${_tmux}' TMUX_TMPDIR='${_tmpdir}': the snippet changed or ended the shell: ${_got}"
    done
}

@test "tmux-env.fish applies the same rule, TMUX_PANE included" {
    # The test image has no fish; the fish behaviour is proven in the box by
    # test/system/real_engine_spec.bats. Here: the rule's shape.
    run grep -cF "set -l _prefix \"\$TMUX_TMPDIR/\"" "${ENV_FISH}"
    assert_output "1"
    run grep -cE 'set -eg TMUX(_PANE)?$' "${ENV_FISH}"
    assert_output "2"
}
