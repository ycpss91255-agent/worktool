#!/usr/bin/env bats
# test/unit/ssh_host_guard_spec.bats - the box's default ssh config refuses
# targets that resolve to the host (issue #1130, ADR-0026 decisions 3-5).
#
# WHAT THIS PROVES
#   The box manifest installs a default ssh_config.d drop-in
#   (box/ssh-host-guard.conf) whose `Match exec` asks box/ssh-host-guard.sh
#   whether the target resolves to this machine - a loopback address, an
#   address of a local interface (the box shares the host network), or the
#   machine's own name - and, if so, sends the connection through a
#   ProxyCommand that fails with a message saying why. `herdr --remote`
#   and `herdr machine` go through ssh, so they are refused the same way. An
#   ordinary remote is not affected.
#   This is a convention, not a guarantee (`ssh -F /dev/null`, a user's own
#   ~/.ssh/config or a key the user put in the box get around it); the docs
#   say so. Only the DEFAULT config is tested: no sshd, no real network.
#
# HOW
#   The guard resolves names with `getent ahosts`, reads local addresses
#   with `ip -o addr` and the machine name with `hostname`; each is replaced
#   by a stub first on PATH.

load "${BATS_TEST_DIRNAME}/../helper/common"

GUARD="${REPO_ROOT}/box/ssh-host-guard.sh"
CONF="${REPO_ROOT}/box/ssh-host-guard.conf"
MANIFEST="${REPO_ROOT}/box/dev.ini"

setup() {
    STUBS="${BATS_TEST_TMPDIR}/stubs"
    mkdir -p "${STUBS}"
    # hostname: the machine is called `devhost`.
    # `hostname -I` lists the machine's addresses, as in the real image.
    cat >"${STUBS}/hostname" <<'STUB'
#!/bin/sh
case "${1:-}" in
    -I) echo '192.168.1.10 fd00::10' ;;
    *) echo devhost ;;
esac
STUB
    # ip -o addr: the machine's own addresses (the box shares the host's).
    cat >"${STUBS}/ip" <<'STUB'
#!/bin/sh
echo '1: lo    inet 127.0.0.1/8 scope host lo'
echo '2: eth0    inet 192.168.1.10/24 brd 192.168.1.255 scope global eth0'
echo '2: eth0    inet6 fd00::10/64 scope global'
STUB
    # getent ahosts <name>: a fixed table; a literal address resolves to itself.
    cat >"${STUBS}/getent" <<'STUB'
#!/bin/sh
[ "$1" = ahosts ] || exit 2
case "$2" in
    localhost) echo '127.0.0.1       STREAM localhost'; echo '::1             STREAM localhost' ;;
    devhost) echo '192.168.1.10    STREAM devhost' ;;
    other-name-of-host) echo '192.168.1.10    STREAM other-name-of-host' ;;
    mixed.example) echo '203.0.113.9     STREAM mixed.example'; echo '192.168.1.10    STREAM mixed.example' ;;
    remote.example) echo '203.0.113.7     STREAM remote.example' ;;
    127.example.com) echo '203.0.113.8     STREAM 127.example.com' ;;
    loop.example) echo '127.0.0.2       STREAM loop.example' ;;
    nxdomain.example) exit 2 ;;
    *:*|[0-9]*.[0-9]*.[0-9]*.[0-9]*) echo "$2       STREAM $2" ;;
    *) exit 2 ;;
esac
STUB
    chmod +x "${STUBS}"/*
}

_guard() { PATH="${STUBS}:${PATH}" run "${GUARD}" "$@"; }

# --- match: does the target resolve to the host? --------------------------------

@test "match: loopback names and every loopback literal are host targets" {
    local _t
    for _t in localhost 127.0.0.1 127.8.8.8 ::1 ::ffff:127.0.0.1 0.0.0.0 ::; do
        _guard match "${_t}"
        assert_success
    done
}

@test "match: the machine's own name and any name resolving to a local interface address are host targets" {
    local _t
    for _t in devhost DEVHOST other-name-of-host 192.168.1.10 fd00::10; do
        _guard match "${_t}"
        assert_success
    done
}

@test "match: one local address among several resolved addresses is enough" {
    _guard match mixed.example
    assert_success
}

@test "match: an ordinary remote, a literal remote address and an unresolvable name are not host targets" {
    local _t
    for _t in remote.example 203.0.113.7 192.168.1.11 nxdomain.example; do
        _guard match "${_t}"
        assert_failure 1
    done
}

@test "match: without ip, the addresses from hostname -I are still host targets" {
    printf '#!/bin/sh\nexit 127\n' >"${STUBS}/ip"
    local _t
    for _t in 192.168.1.10 fd00::10; do
        _guard match "${_t}"
        assert_success
    done
}

@test "match: with no obtainable local address, warns on stderr and still decides" {
    printf '#!/bin/sh\nexit 127\n' >"${STUBS}/ip"
    cat >"${STUBS}/hostname" <<'STUB'
#!/bin/sh
[ "${1:-}" = -I ] && exit 1
echo devhost
STUB
    # run merges stderr into output: the warning must be there.
    _guard match 192.168.1.10
    assert_failure 1
    assert_output --partial "cannot determine"
}

@test "match: 127.* applies to address forms and resolved addresses, not to names like 127.example.com" {
    _guard match 127.example.com
    assert_failure 1
    _guard match loop.example
    assert_success
}

@test "match: an ::ffff: prefix and a %scope suffix are stripped before comparing" {
    local _t
    for _t in ::ffff:192.168.1.10 fd00::10%eth0 ::ffff:127.0.0.1 ::1%lo; do
        _guard match "${_t}"
        assert_success
    done
    _guard match ::ffff:203.0.113.7
    assert_failure 1
}

@test "match: a missing target is a usage error, exit 2" {
    _guard match
    assert_failure 2
    _guard bogus x
    assert_failure 2
}

# --- refuse: the ProxyCommand ---------------------------------------------------

@test "refuse: fails and says the target resolves to the host and which file refused it" {
    _guard refuse 192.168.1.10 22
    assert_failure 1
    assert_output --partial "192.168.1.10"
    assert_output --partial "resolves to this machine's host"
    assert_output --partial "00-worktool-host-guard.conf"
}

# --- the ssh_config drop-in -----------------------------------------------------

@test "the drop-in matches on the guard's verdict and refuses through the guard" {
    assert [ -f "${CONF}" ]
    run grep -E '^Match exec "/usr/local/libexec/worktool/ssh-host-guard match %h"$' "${CONF}"
    assert_success
    run grep -E '^[[:space:]]+ProxyCommand /usr/local/libexec/worktool/ssh-host-guard refuse %h %p$' "${CONF}"
    assert_success
}

@test "the drop-in sets nothing else (no agent forwarding, no host key policy)" {
    assert [ -f "${CONF}" ]
    run grep -Eiv '^[[:space:]]*(#|$|Match |ProxyCommand )' "${CONF}"
    assert_failure
}

# --- the product manifest -------------------------------------------------------

_assert_manifest_guard_hook() {
    local source_file="$1" dest="$2" mode="$3" blob
    blob="$(base64 -w0 <"${source_file}")"
    run grep -Fx "init_hooks=mkdir -p ${dest%/*} && echo ${blob} | base64 -d >${dest} && chmod ${mode} ${dest}" "${MANIFEST}"
    if [[ "${status}" -ne 0 ]]; then
        fail "no box/dev.ini init hook installs ${dest} from ${source_file##*/} with mode ${mode}"
    fi
}

@test "box/dev.ini installs the SSH host guard executable" {
    _assert_manifest_guard_hook "${GUARD}" /usr/local/libexec/worktool/ssh-host-guard 0555
}

@test "box/dev.ini installs the SSH host guard drop-in" {
    _assert_manifest_guard_hook "${CONF}" /etc/ssh/ssh_config.d/00-worktool-host-guard.conf 0444
}

# --- the docs say what this is --------------------------------------------------

@test "doc/manifest.md documents the default, that it is best effort, and the bypasses" {
    run grep -F 'ssh-host-guard' "${REPO_ROOT}/doc/manifest.md"
    assert_success
    run grep -F 'ssh -F /dev/null' "${REPO_ROOT}/doc/manifest.md"
    assert_success
    run grep -F '約定' "${REPO_ROOT}/doc/manifest.md"
    assert_success
}

@test "the default user-config list is documented without .ssh in contract, manifest, enter and ADR 0002" {
    run grep -F "預設清單:\`~/.gitconfig\`、\`~/.gnupg\`、\`~/.config/gh\`" "${REPO_ROOT}/doc/manifest.md"
    assert_success
    run grep -F "預設的 \`.ssh\`" "${REPO_ROOT}/doc/contract.md"
    assert_failure
    run grep -F '/dev-box/.ssh -> /home/me/.ssh (linked)' "${REPO_ROOT}/doc/enter.md"
    assert_failure
    run grep -F "預設清單不含 \`.ssh\`" "${REPO_ROOT}/doc/adr/0002-box-owns-its-home.md"
    assert_success
}
