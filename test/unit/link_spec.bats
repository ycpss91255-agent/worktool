#!/usr/bin/env bats
# shellcheck source-path=SCRIPTDIR  # resolve `source=` relative to this file's dir
# test/unit/link_spec.bats - lib/link.sh: link user config into the box HOME
# with symlinks (issue #199, ADR 0002 decision 3)
#
# Written test-first (RED) before lib/link.sh exists, then the library is
# implemented to pass (GREEN).
#
# Contract under test:
#   - The default list includes ~/.gitconfig, ~/.gnupg, ~/.config/gh, and
#     individual herdr settings. It excludes ~/.ssh (ADR-0026 decision 4).
#     The state file ($XDG_CONFIG_HOME/worktool/config) extends it with
#     `link=<path>` lines (HOME-relative, `~/` allowed). An entry outside
#     HOME or holding a `..` component is warned about and skipped.
#   - Each entry becomes <box home>/<path> -> $HOME/<path>, an ABSOLUTE
#     symlink (the host HOME is mounted at the same path inside the box).
#     Nothing is copied and the host file is never modified.
#   - An existing entry in the box HOME (file, directory or a foreign
#     symlink) is never overwritten: [WARN] and skip.
#   - A missing host source is skipped (no dangling link is made).
#   - Every entry is logged on stderr; stdout stays empty.
#   - The box HOME is given by the caller (assemble.sh passes the one it
#     resolved and recorded, lib/home.sh); nothing is linked
#     outside it: the box HOME itself, or a parent directory in it, that is
#     a symlink (or not a directory) blocks the entry - [WARN] and skip.
#   - Every path derives from HOME / XDG_CONFIG_HOME: a throwaway HOME per
#     case, the real home is never touched.

load "${BATS_TEST_DIRNAME}/../helper/common"

bats_require_minimum_version 1.5.0

setup() {
    HOME="${BATS_TEST_TMPDIR}/home"
    export HOME
    unset XDG_CONFIG_HOME
    mkdir -p "${HOME}"
    CONFIG="${HOME}/.config/worktool/config"
    BOX_HOME="${HOME}/dev-box"
    # shellcheck source=../../lib/log.sh
    source "${LIB_DIR}/log.sh"
    # shellcheck source=../../lib/link.sh
    source "${LIB_DIR}/link.sh"
}

# Create the user-config sources with known content, and opt in to .ssh
# (`link=.ssh`): it is no longer a default (issue #1130), so the cases that
# link it do so the way a user does.
_make_sources() {
    _write_config 'link=.ssh'
    mkdir -p "${HOME}/.ssh" "${HOME}/.gnupg" "${HOME}/.config/gh"
    printf 'fake-private-key\n' >"${HOME}/.ssh/id_test"
    printf '[user]\n\tname = test\n' >"${HOME}/.gitconfig"
    printf 'keyring\n' >"${HOME}/.gnupg/pubring.kbx"
    printf 'github.com:\n    user: test\n' >"${HOME}/.config/gh/hosts.yml"
}

# Write the state file with the given lines.
_write_config() {
    mkdir -p "$(dirname -- "${CONFIG}")"
    printf '%s\n' "$@" >"${CONFIG}"
}

# A fingerprint of every host source: path and type of each entry, then the
# content hash of each regular file. Any failure (find, stat, sha256sum)
# fails the fingerprint - a hash that could not be taken must never compare
# equal. (No `find -printf`: the test image's busybox find lacks it.)
_host_fingerprint() {
    (
        set -o pipefail
        cd "${HOME}" || exit 1
        { find .ssh .gitconfig .gnupg .config/gh -exec stat -c '%n %F' -- {} + | sort; } \
            && { find .ssh .gitconfig .gnupg .config/gh -type f -exec sha256sum -- {} + | sort; }
    )
}

@test "the host fingerprint fails when a hash cannot be taken" {
    _make_sources
    local _stub="${BATS_TEST_TMPDIR}/stub"
    mkdir -p "${_stub}"
    printf '#!/bin/sh\nexit 1\n' >"${_stub}/sha256sum"
    chmod +x "${_stub}/sha256sum"
    PATH="${_stub}:${PATH}" run _host_fingerprint
    assert_failure
}

@test "this spec is a required unit spec of test.sh" {
    run bash -c 'source "$1" && _required_specs unit' _ "${REPO_ROOT}/script/test/test.sh"
    assert_success
    assert_line "unit/$(basename -- "${BATS_TEST_FILENAME}")"
}

# --- the list ------------------------------------------------------------------

_expected_defaults() {
    printf '%s\n' .gitconfig .gnupg .config/gh \
        .config/herdr/config.toml .config/herdr/status.sh .config/herdr/lib_stat.sh \
        .config/herdr/shell .config/herdr/plugins
}

@test "the default list includes herdr settings and never names .ssh (#1130, #1137)" {
    run link_defaults
    assert_success
    assert_output "$(_expected_defaults)"
    run link_entries
    assert_success
    assert_output "$(_expected_defaults)"
}

@test "link=.ssh still opts in explicitly, after the defaults (#1130)" {
    _write_config 'link=.ssh'
    run link_entries
    assert_success
    assert_output "$(_expected_defaults; printf '%s\n' .ssh)"
}

@test "without link=.ssh a host ~/.ssh is not linked into the box HOME (#1130)" {
    mkdir -p "${HOME}/.ssh"
    printf 'fake-private-key\n' >"${HOME}/.ssh/id_test"
    printf '[user]\n' >"${HOME}/.gitconfig"
    run link_apply "${BOX_HOME}"
    assert_success
    [[ -L "${BOX_HOME}/.gitconfig" ]] || fail "the other defaults are still linked"
    [[ ! -e "${BOX_HOME}/.ssh" && ! -L "${BOX_HOME}/.ssh" ]] || fail ".ssh was linked by default"
}

# --- an old default link is reported, never removed (#1130) ---------------------

@test "link_legacy lists an old default .ssh link that is no longer an entry" {
    mkdir -p "${HOME}/.ssh" "${BOX_HOME}"
    ln -s "${HOME}/.ssh" "${BOX_HOME}/.ssh"
    run link_legacy "${BOX_HOME}"
    assert_success
    assert_output ".ssh"
}

@test "link_legacy is silent when .ssh is opted in, absent, or not our link" {
    mkdir -p "${HOME}/.ssh" "${BOX_HOME}"
    run link_legacy "${BOX_HOME}"
    assert_success
    assert_output ""
    ln -s /elsewhere "${BOX_HOME}/.ssh"
    run link_legacy "${BOX_HOME}"
    assert_output ""
    rm "${BOX_HOME}/.ssh"
    ln -s "${HOME}/.ssh" "${BOX_HOME}/.ssh"
    _write_config 'link=.ssh'
    run link_legacy "${BOX_HOME}"
    assert_output ""
}

@test "link_apply warns about an old default .ssh link and leaves it in place" {
    mkdir -p "${HOME}/.ssh" "${BOX_HOME}"
    ln -s "${HOME}/.ssh" "${BOX_HOME}/.ssh"
    run --separate-stderr link_apply "${BOX_HOME}"
    assert_success
    [[ "${stderr:-}" == *"[WARN]"*"${BOX_HOME}/.ssh"*"link=.ssh"* ]] || fail "no legacy warning: ${stderr:-}"
    assert_equal "$(readlink "${BOX_HOME}/.ssh")" "${HOME}/.ssh"
}

@test "link= lines in the state file extend the list, ~/ and duplicates handled" {
    _write_config 'box=dev' 'link=~/.aws' 'link=.config/nvim/' 'link=.gitconfig' "link=${HOME}/.netrc"
    run link_entries
    assert_success
    assert_output "$(_expected_defaults; printf '%s\n' .aws .config/nvim .netrc)"
}

@test "an entry outside HOME or with a .. component is warned about and skipped" {
    _write_config 'link=/etc/passwd' 'link=../escape' 'link=.config/../../x' 'link=' 'link=~'
    run --separate-stderr link_entries
    assert_success
    assert_output "$(_expected_defaults)"
    [[ "${stderr:-}" == *"[WARN]"*"/etc/passwd"* ]] || fail "no warning for /etc/passwd: ${stderr}"
    [[ "${stderr:-}" == *"../escape"* ]] || fail "no warning for ../escape: ${stderr}"
    [[ "${stderr:-}" == *".config/../../x"* ]] || fail "no warning for .config/../../x: ${stderr}"
}

# --- applying the links ---------------------------------------------------------

@test "the default list is linked into the box HOME as absolute symlinks" {
    _make_sources
    run link_apply "${BOX_HOME}"
    assert_success
    local _rel
    for _rel in .ssh .gitconfig .gnupg .config/gh; do
        [[ -L "${BOX_HOME}/${_rel}" ]] || fail "${_rel} is not a symlink"
        assert_equal "$(readlink "${BOX_HOME}/${_rel}")" "${HOME}/${_rel}"
    done
    assert_equal "$(cat "${BOX_HOME}/.ssh/id_test")" "fake-private-key"
}

@test "linking never copies or modifies the host files" {
    _make_sources
    local _before
    _before="$(_host_fingerprint)"
    [[ "${_before}" == *".ssh/id_test regular file"* ]] || fail "fingerprint has no content: ${_before}"
    [[ "${_before}" =~ [0-9a-f]{64}\ +\.gitconfig ]] || fail "fingerprint has no hash: ${_before}"
    run link_apply "${BOX_HOME}"
    assert_success
    assert_equal "$(_host_fingerprint)" "${_before}"
    # The sources are still real files / directories, not moved or replaced.
    [[ -d "${HOME}/.ssh" && ! -L "${HOME}/.ssh" ]] || fail "host .ssh changed"
    [[ -f "${HOME}/.gitconfig" && ! -L "${HOME}/.gitconfig" ]] || fail "host .gitconfig changed"
    # A write through the box side lands in the ONE host copy (no second copy).
    printf 'added\n' >>"${BOX_HOME}/.gitconfig"
    run tail -n 1 "${HOME}/.gitconfig"
    assert_output "added"
}

@test "every entry is logged on stderr and stdout stays empty" {
    _make_sources
    rm -rf "${HOME}/.gnupg"
    run --separate-stderr link_apply "${BOX_HOME}"
    assert_success
    assert_output ""
    [[ "${stderr:-}" == *"[INFO] link: ${BOX_HOME}/.ssh -> ${HOME}/.ssh"* ]] || fail "${stderr:-}"
    [[ "${stderr:-}" == *"[INFO] link: ${BOX_HOME}/.gitconfig -> ${HOME}/.gitconfig"* ]] || fail "${stderr:-}"
    [[ "${stderr:-}" == *"[INFO] link: ${BOX_HOME}/.config/gh -> ${HOME}/.config/gh"* ]] || fail "${stderr:-}"
    [[ "${stderr:-}" == *"${HOME}/.gnupg"*"not found"* ]] || fail "missing source not logged: ${stderr}"
}

@test "an existing file in the box HOME is not overwritten: warn and skip, the rest is linked" {
    _make_sources
    mkdir -p "${BOX_HOME}"
    printf 'box-own\n' >"${BOX_HOME}/.gitconfig"
    run --separate-stderr link_apply "${BOX_HOME}"
    assert_success
    [[ ! -L "${BOX_HOME}/.gitconfig" ]] || fail ".gitconfig was replaced by a link"
    assert_equal "$(cat "${BOX_HOME}/.gitconfig")" "box-own"
    [[ "${stderr:-}" == *"[WARN]"*"${BOX_HOME}/.gitconfig"* ]] || fail "no warning: ${stderr}"
    [[ -L "${BOX_HOME}/.ssh" ]] || fail "the other entries were not linked"
    # The host copy is untouched too.
    assert_equal "$(head -n 1 "${HOME}/.gitconfig")" "[user]"
}

@test "an existing directory in the box HOME is not replaced and gets no link inside it" {
    _make_sources
    mkdir -p "${BOX_HOME}/.ssh"
    run --separate-stderr link_apply "${BOX_HOME}"
    assert_success
    [[ ! -L "${BOX_HOME}/.ssh" ]] || fail ".ssh was replaced"
    [[ ! -e "${BOX_HOME}/.ssh/.ssh" ]] || fail "a link was created inside the existing directory"
    [[ "${stderr:-}" == *"[WARN]"*"${BOX_HOME}/.ssh"* ]] || fail "no warning: ${stderr}"
}

@test "a foreign symlink in the box HOME (even a dangling one) is left as is" {
    _make_sources
    mkdir -p "${BOX_HOME}"
    ln -s /nonexistent/elsewhere "${BOX_HOME}/.gnupg"
    run --separate-stderr link_apply "${BOX_HOME}"
    assert_success
    assert_equal "$(readlink "${BOX_HOME}/.gnupg")" "/nonexistent/elsewhere"
    [[ "${stderr:-}" == *"[WARN]"*"${BOX_HOME}/.gnupg"* ]] || fail "no warning: ${stderr}"
}

@test "a missing host source makes no (dangling) link and is not a failure" {
    run link_apply "${BOX_HOME}"
    assert_success
    local _rel
    for _rel in .ssh .gitconfig .gnupg .config/gh; do
        [[ ! -e "${BOX_HOME}/${_rel}" && ! -L "${BOX_HOME}/${_rel}" ]] || fail "${_rel} was created"
    done
}

@test "an extended entry is linked, parent directories created in the box HOME" {
    _make_sources
    mkdir -p "${HOME}/.config/nvim"
    printf 'set number\n' >"${HOME}/.config/nvim/init.vim"
    _write_config 'link=~/.config/nvim'
    run link_apply "${BOX_HOME}"
    assert_success
    assert_equal "$(readlink "${BOX_HOME}/.config/nvim")" "${HOME}/.config/nvim"
    [[ -d "${BOX_HOME}/.config" && ! -L "${BOX_HOME}/.config" ]] || fail "parent not a real dir"
}

@test "a second run is idempotent: the links stay and are reported as already linked" {
    _make_sources
    link_apply "${BOX_HOME}" 2>/dev/null
    run --separate-stderr link_apply "${BOX_HOME}"
    assert_success
    assert_equal "$(readlink "${BOX_HOME}/.ssh")" "${HOME}/.ssh"
    [[ "${stderr:-}" == *"already linked"* ]] || fail "${stderr:-}"
    [[ "${stderr:-}" != *"[WARN]"* ]] || fail "our own link was reported as blocked: ${stderr}"
}

@test "a symlinked parent in the box HOME is never followed: warn and skip, nothing written outside" {
    _make_sources
    local _outside="${BATS_TEST_TMPDIR}/outside"
    mkdir -p "${BOX_HOME}" "${_outside}"
    ln -s "${_outside}" "${BOX_HOME}/.config"
    run --separate-stderr link_apply "${BOX_HOME}"
    assert_success
    [[ ! -e "${_outside}/gh" && ! -L "${_outside}/gh" ]] || fail "linked through the parent symlink into ${_outside}"
    assert_equal "$(readlink "${BOX_HOME}/.config")" "${_outside}"
    [[ "${stderr:-}" == *"[WARN]"*"${BOX_HOME}/.config"* ]] || fail "no warning: ${stderr}"
    [[ -L "${BOX_HOME}/.ssh" ]] || fail "the other entries were not linked"
    run link_state .config/gh "${BOX_HOME}"
    assert_output "blocked"
}

@test "a parent in the box HOME that is a file blocks the entry: warn and skip" {
    _make_sources
    mkdir -p "${BOX_HOME}"
    printf 'not a dir\n' >"${BOX_HOME}/.config"
    run --separate-stderr link_apply "${BOX_HOME}"
    assert_success
    assert_equal "$(cat "${BOX_HOME}/.config")" "not a dir"
    [[ "${stderr:-}" == *"[WARN]"*"${BOX_HOME}/.config"* ]] || fail "no warning: ${stderr}"
}

@test "a box HOME that is itself a symlink is never followed: warn and skip, nothing written outside" {
    _make_sources
    local _outside="${BATS_TEST_TMPDIR}/outside"
    mkdir -p "${_outside}"
    ln -s "${_outside}" "${BOX_HOME}"
    run --separate-stderr link_apply "${BOX_HOME}"
    assert_success
    [[ "${stderr:-}" == *"[WARN]"*"${BOX_HOME} (parent of ${BOX_HOME}/.ssh)"* ]] || fail "no warning: ${stderr}"
    assert_equal "$(readlink "${BOX_HOME}")" "${_outside}"
    run find "${_outside}" -mindepth 1
    assert_output ""
    run link_state .ssh "${BOX_HOME}"
    assert_output "blocked"
}

@test "a symlinked box HOME given with a trailing slash is still never followed" {
    _make_sources
    local _outside="${BATS_TEST_TMPDIR}/outside"
    mkdir -p "${_outside}"
    ln -s "${_outside}" "${BOX_HOME}"
    run --separate-stderr link_apply "${BOX_HOME}/"
    assert_success
    run find "${_outside}" -mindepth 1
    assert_output ""
    run link_state .ssh "${BOX_HOME}//"
    assert_output "blocked"
}

@test "a box HOME that is a file blocks every entry: warn and skip" {
    _make_sources
    printf 'not a dir\n' >"${BOX_HOME}"
    run --separate-stderr link_apply "${BOX_HOME}"
    assert_success
    assert_equal "$(cat "${BOX_HOME}")" "not a dir"
    [[ "${stderr:-}" == *"[WARN]"*"${BOX_HOME} (parent of ${BOX_HOME}/.gitconfig)"* ]] || fail "no warning: ${stderr}"
    run link_state .gitconfig "${BOX_HOME}"
    assert_output "blocked"
}

# --- states (read by `just box status`) ----------------------------------------

@test "link_state reports linked, missing-source, blocked and absent" {
    _make_sources
    run link_state .ssh "${BOX_HOME}"
    assert_output "absent"
    link_apply "${BOX_HOME}" 2>/dev/null
    run link_state .ssh "${BOX_HOME}"
    assert_output "linked"
    rm -rf "${HOME}/.gnupg" "${BOX_HOME}/.gnupg"
    run link_state .gnupg "${BOX_HOME}"
    assert_output "missing-source"
    rm "${BOX_HOME}/.gitconfig"
    printf 'box-own\n' >"${BOX_HOME}/.gitconfig"
    run link_state .gitconfig "${BOX_HOME}"
    assert_output "blocked"
}

@test "herdr state and its parent directories are refused as link entries (#1137)" {
    _write_config 'link=.config' 'link=~/.config/herdr/' \
        "link=${HOME}/.config/herdr/herdr.sock" 'link=.config//herdr//sessions' \
        'link=.config/herdr/sessions/host-probe' 'link=.config/herdr/machines'
    run --separate-stderr link_entries
    assert_success
    for path in .config .config/herdr .config/herdr/herdr.sock \
        .config/herdr/sessions .config/herdr/sessions/host-probe .config/herdr/machines; do
        refute_line "${path}"
        [[ "${stderr}" == *"'${path}'"*"private to the box"* ]] || fail "${stderr}"
    done
}

@test "assemble links individual herdr settings and keeps runtime paths private (#1137)" {
    local config="${HOME}/.config/herdr" entry
    mkdir -p "${config}/"{shell,plugins,sessions/host-probe}
    touch "${config}/"{config.toml,status.sh,lib_stat.sh,herdr.sock}
    run link_apply "${BOX_HOME}"
    assert_success
    for entry in config.toml status.sh lib_stat.sh shell plugins; do
        assert_equal "$(readlink "${BOX_HOME}/.config/herdr/${entry}")" "${config}/${entry}"
    done
    [[ -d "${BOX_HOME}/.config/herdr" && ! -L "${BOX_HOME}/.config/herdr" ]]
    [[ ! -e "${BOX_HOME}/.config/herdr/herdr.sock" && ! -e "${BOX_HOME}/.config/herdr/sessions" ]]
}

@test "herdr sharing skips unavailable symlink trees with a warning (#1137)" {
    local config="${HOME}/.config/herdr" outside="${BATS_TEST_TMPDIR}/outside"
    mkdir -p "${config}/plugins" "${HOME}/helper-files" "${outside}" "${config}/sessions"
    touch "${outside}/plugin.toml" "${HOME}/helper-files/herdr-machine.bash" "${config}/herdr.sock"
    ln -s "${outside}" "${config}/plugins/outside"
    ln -s ../../helper-files "${config}/shell"
    ln -s missing.toml "${config}/config.toml"
    ln -s herdr.sock "${config}/status.sh"
    run --separate-stderr link_apply "${BOX_HOME}"
    assert_success
    assert_equal "$(readlink "${BOX_HOME}/.config/herdr/shell")" "${config}/shell"
    for entry in plugins config.toml status.sh; do
        [[ ! -L "${BOX_HOME}/.config/herdr/${entry}" ]] || fail "linked unsafe ${entry}"
        [[ "${stderr}" == *"[WARN]"*"${config}/${entry}"*"skipped"* ]] || fail "${stderr}"
    done
}

@test "box herdr state gets its own directory even when the host installed no settings (#1137)" {
    run link_apply "${BOX_HOME}"
    assert_success
    [[ -d "${BOX_HOME}/.config/herdr" && ! -L "${BOX_HOME}/.config/herdr" ]]
    [[ ! -e "${HOME}/.config/herdr" ]]
}

@test "the herdr machine catalog and its ancestors are refused as link entries (#1137)" {
    _write_config 'link=.local' 'link=.local/state' 'link=.local/state/herdr' \
        'link=.local/state/herdr/client/endpoints.json'
    run --separate-stderr link_entries
    assert_success
    for path in .local .local/state .local/state/herdr .local/state/herdr/client/endpoints.json; do
        refute_line "${path}"
        [[ "${stderr}" == *"'${path}'"*"private to the box"* ]] || fail "${stderr}"
    done
}

@test "a herdr link chain that leaves host HOME and returns is skipped (#1137)" {
    local config="${HOME}/.config/herdr" outside="${BATS_TEST_TMPDIR}/outside"
    mkdir -p "${config}/plugins" "${outside}" "${HOME}/available"
    touch "${HOME}/available/plugin.toml"
    ln -s "${HOME}/available" "${outside}/bridge"
    ln -s "${outside}/bridge" "${config}/plugins/probe"
    run --separate-stderr link_apply "${BOX_HOME}"
    assert_success
    [[ ! -L "${BOX_HOME}/.config/herdr/plugins" ]] || fail "linked through a path outside HOME"
    [[ "${stderr}" == *"[WARN]"*"${config}/plugins"*"skipped"* ]] || fail "${stderr}"
}

@test "#1187: mount sources include only safe existing Herdr entries of the expected type" {
    local config="${HOME}/.config/herdr"
    mkdir -p "${config}/shell" "${config}/sessions"
    touch "${config}/config.toml" "${config}/plugins" "${config}/sessions/runtime"
    ln -s sessions/runtime "${config}/lib_stat.sh"

    run link_herdr_mount_sources
    assert_success
    assert_output $'.config/herdr/config.toml\n.config/herdr/shell'
}
