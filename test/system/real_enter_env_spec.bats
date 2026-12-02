#!/usr/bin/env bats
# test/system/real_enter_env_spec.bats - what the REAL distrobox-enter hands
# the box, system tier, shim group (issue #179)
#
# WHAT THIS PROVES
#   The pinned distrobox-enter (1.8.2.5) turns printenv into one --env=
#   argument per variable in its exec request, with a fixed skip list.
#   A host herdr pane exports HERDR_SOCKET_PATH and other HERDR_* values.
#   The delivered setup writes a managed block that distrobox-enter
#   sources before assembling the engine request.
#   The real dry-run prints the engine command without running it:
#     - without the block, the host's HERDR_* arguments appear;
#     - with the block, every entry shape for the selected box drops
#       those arguments and preserves the caller's other variables;
#     - other boxes retain the host's HERDR_* variables.
#
load "${BATS_TEST_DIRNAME}/../helper/common"

setup() {
    SETUP="${REPO_ROOT}/script/box/setup.sh"
    # Hermetic distrobox environment: a fresh HOME (no ~/.distroboxrc, no
    # distrobox.conf), docker selected by name (dry-run never runs it).
    export HOME="${BATS_TEST_TMPDIR}/home"
    mkdir -p "${HOME}"
    unset XDG_CONFIG_HOME
    export DBX_CONTAINER_MANAGER=docker
    # distrobox-enter runs under `set -o nounset` and reads USER.
    export USER="${USER:-root}"
    HERDR_NAMES=(HERDR_ENV HERDR_SOCKET_PATH HERDR_SESSION HERDR_WORKSPACE_ID HERDR_TAB_ID HERDR_PANE_ID HERDR_BIN_PATH)
}

_request() {
    local _name
    local -a _env=(WORKTOOL_PROBE=kept)
    for _name in "${HERDR_NAMES[@]}"; do
        _env+=("${_name}=host-${_name}")
    done
    env "${_env[@]}" distrobox enter --dry-run "$@" </dev/null
}

_assert_host_herdr_present() {
    local _name
    for _name in "${HERDR_NAMES[@]}"; do
        assert_line --partial "--env=${_name}=host-${_name}"
    done
}

@test "control: without a managed block, distrobox-enter forwards the host herdr environment" {
    [[ -n "${DISTROBOX_VERSION:-}" ]] \
        || fail "DISTROBOX_VERSION not set - this tier runs inside the test image only"
    run _request dev -- /usr/bin/herdr --help
    assert_success
    _assert_host_herdr_present
    assert_line --partial "--env=WORKTOOL_PROBE=kept"
}

@test "the delivered setup.sh writes the distrobox.conf block distrobox-enter reads, whatever the terminal decision" {
    run "${SETUP}" --terminal none --box dev
    assert_success
    assert [ -f "${HOME}/.config/distrobox/distrobox.conf" ]
    run grep -c "unset ${HERDR_NAMES[*]}" "${HOME}/.config/distrobox/distrobox.conf"
    assert_output "1"
}

@test "after setup.sh, no entry shape into the box carries host herdr variables (entry-shape table)" {
    run "${SETUP}" --terminal none --box dev
    assert_success
    local _row
    local -a _args
    local -a _table=(
        "dev"
        "dev -- herdr status"
        "dev -- herdr session list"
        "dev -- /usr/bin/herdr --help"
        "dev -- sh -c herdr"
        "dev -- sh -l"
        "dev -- fish -l"
        "--name dev -- /usr/bin/herdr --help"
        "-n dev -e /usr/bin/herdr"
    )
    for _row in "${_table[@]}"; do
        read -r -a _args <<<"${_row}"
        run _request "${_args[@]}"
        assert_success
        refute_line --partial "--env=HERDR_"
        assert_line --partial "--env=WORKTOOL_PROBE=kept"
    done
}

# The target box is distrobox-enter's own decision, so the pinned
# distrobox-enter is the oracle (codex round 4 on PR #232: a value of -a
# equal to the box name must not count): for every command line, its
# dry-run request names the container it would enter (the first word of
# the last line), and host herdr variables must be in the
# request exactly when that container is not the box.
@test "after setup.sh, host herdr variables are dropped exactly when the real distrobox-enter targets the box (option-grammar table, distrobox-enter as the oracle)" {
    run "${SETUP}" --terminal none --box dev
    assert_success
    local _row _target _n=0
    local -a _args
    local -a _table=(
        "-n dev" "--name dev -- herdr status" "-n other" "--name other -- dev"
        "-a dev" "-a dev other" "--additional-flags dev other -- herdr"
        "-a dev dev" "--additional-flags other dev" "-a --tty -n dev" "-a dev -n other"
        "dev" "other dev" "dev other" "-n dev other" "-n other dev"
        "-nw dev" "--no-workdir -T dev" "-r -d --clean-path -Y -H dev"
        "dev --" "dev -- /usr/bin/herdr session list" "dev -e other"
        "other -- dev" "-e dev" "--exec dev" "--name other --exec -n dev"
        "" "-nw" "devx"
    )
    for _row in "${_table[@]}"; do
        read -r -a _args <<<"${_row}"
        run _request "${_args[@]}"
        assert_success
        _target="${lines[${#lines[@]}-1]%% *}"
        if [[ "${_target}" == "dev" ]]; then
            _n=$((_n + 1))
            refute_line --partial "--env=HERDR_"
        else
            _assert_host_herdr_present
        fi
    done
    # Both classes were really exercised.
    (( _n > 0 && _n < ${#_table[@]} )) || fail "the table hit only one class (${_n} of ${#_table[@]} target dev)"
}

@test "after setup.sh, another box keeps upstream behaviour: the block names the box" {
    run "${SETUP}" --terminal none --box dev
    assert_success
    run _request other -- herdr status
    assert_success
    _assert_host_herdr_present
}
