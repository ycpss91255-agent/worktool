#!/usr/bin/env bats

load "${BATS_TEST_DIRNAME}/../../helper/common"

@test "rootless Docker: the box user can create private SSH state and start herdr in its HOME" {
    export HOME="${BATS_TEST_TMPDIR}/host-home"
    export XDG_CONFIG_HOME="${HOME}/.config"
    export DBX_CONTAINER_MANAGER=docker DBX_CONTAINER_GENERATE_ENTRY=0
    local box_home="${BATS_TEST_TMPDIR}/box-home"
    mkdir -m 700 -- "${HOME}" "${box_home}" "${box_home}/.config"

    run docker info --format '{{json .SecurityOptions}}'
    assert_success
    assert_output --partial 'name=rootless'
    [[ "$(id -u)" -ne 0 ]]

    run timeout 600 "${REPO_ROOT}/script/box/assemble.sh" --home "${box_home}"
    assert_success
    # The test supplies herdr independently of the product installation.
    run docker cp /usr/local/bin/herdr dev:/usr/local/bin/herdr
    assert_success

    local probe
    probe="$(cat <<'PROBE'
        id
        stat -c "box HOME owner=%u:%g mode=%a" "$HOME"
        test "$(id -u)" -ne 0
        test "$HERDR_SOCKET_PATH" = "$HOME/.config/herdr/herdr.sock"
        mkdir -m 700 "$HOME/.ssh"
        touch "$HOME/.ssh/test-key"
        herdr server > /tmp/worktool-i1202-herdr.log 2>&1 &
        server=$!
        trap "kill $server 2>/dev/null" EXIT
        for attempt in 1 2 3 4 5 6 7 8 9 10; do
            if test -S "$HERDR_SOCKET_PATH"; then
                herdr status server
                exit
            fi
            sleep 1
        done
        cat /tmp/worktool-i1202-herdr.log
        exit 1
PROBE
    )"
    run timeout 900 "${REPO_ROOT}/script/box/enter.sh" --box dev -- sh -ec "${probe}"
    assert_success
    assert_output --partial 'status: running'

    run docker rm -f dev
    assert_success
    # The box user owns the private directory. Exercise the realbox cleanup
    # helper on the host side of the rootless daemon.
    # shellcheck source=lib/rootless_home.sh
    source "${REPO_ROOT}/lib/rootless_home.sh"
    run rootless_home_empty "${box_home}" 60 "$(stat -c '%d:%i' -- "${box_home}")"
    assert_success
    assert [ -z "$(ls -A -- "${box_home}")" ]
}
