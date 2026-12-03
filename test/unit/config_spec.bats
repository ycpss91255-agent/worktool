#!/usr/bin/env bats
# shellcheck source-path=SCRIPTDIR  # resolve `source=` relative to this file's dir
# test/unit/config_spec.bats - lib/config.sh: the ONE owner of the worktool
# state file, issue #199 rounds 3-5.
#
# Contract under test:
#   - Only lib/config.sh knows where the state file is
#     ($XDG_CONFIG_HOME/worktool/config). Every public function works on THE
#     state file and takes no path, and messages naming it go through
#     config_log / config_say / config_fill. test/unit/config_owner_spec
#     proves by behaviour that no other module reaches the file.
#   - config_get <key>: the value of the FIRST `<key>=` line (a bare `<key>`
#     line reads as empty); nothing for an absent file or key.
#   - config_get_all <key>: every `<key>=` value, in file order.
#   - config_each <fn> [args]: calls `<fn> [args] <lineno> <key>
#     <has_value 0|1> <value>` for every line that is not a comment or
#     blank; stops at (and returns) the first non-zero status.
#   - config_exists: 0 when the state file exists.
#   - config_set <key> <value> [<key> <value> ...]: each given key is set
#     IN PLACE - its first line is replaced, any later line of the same key
#     is dropped (the writer owns that key) - and a key the file does not
#     hold yet is appended, in argument order. Every other byte stays:
#     comments, blank and whitespace-only lines, keys of other writers and
#     of later versions, their duplicates, CRLF line endings, trailing
#     blank lines and a missing final newline (a newline is only added
#     before an appended key, to separate it). A new file starts with one
#     comment header. Atomic (temp file + rename: a reader holding the old
#     file keeps the old bytes), keeps the file's mode, serialised by
#     flock(1), so two concurrent calls both land; without flock it
#     refuses (fails closed) rather than write unserialised.
#   - config_write_atomic <file>: replace <file> with stdin atomically,
#     keeping an existing file's mode (for the other files worktool writes).
#
# Every file comparison is byte-exact (cmp against an expected file):
# `run cat` / `$(...)` drop trailing newlines and could not see the
# framing this contract promises to keep. test/unit/config_mutation_spec
# proves these cases fail on broken copies of lib/config.sh.

load "${BATS_TEST_DIRNAME}/../helper/common"

setup() {
    HOME="${BATS_TEST_TMPDIR}/home"
    export HOME
    unset XDG_CONFIG_HOME
    mkdir -p "${HOME}"
    CONFIG="${HOME}/.config/worktool/config"
    EXPECTED="${BATS_TEST_TMPDIR}/expected"
    # shellcheck source=../../lib/log.sh
    source "${LIB_DIR}/log.sh"
    # shellcheck source=../../lib/config.sh
    source "${LIB_DIR}/config.sh"
}

# Write file $1 from string $2 with backslash escapes (\n, \r) expanded, so
# the exact bytes - final newline or not - are what the case says.
_bytes() {
    mkdir -p "$(dirname -- "$1")"
    printf '%b' "$2" >"$1"
}

# Byte-exact comparison of the state file with the expected file.
_assert_bytes() {
    run cmp -- "${EXPECTED}" "${CONFIG}"
    assert_success
}

@test "this spec is a required unit spec of test.sh" {
    run bash -c 'source "$1" && _required_specs unit' _ "${REPO_ROOT}/script/test/test.sh"
    assert_success
    assert_line "unit/$(basename -- "${BATS_TEST_FILENAME}")"
}

# --- location ------------------------------------------------------------------

@test "the state file is \$XDG_CONFIG_HOME/worktool/config, else ~/.config/worktool/config" {
    run config_set k v
    assert_success
    assert [ -f "${CONFIG}" ]
    run config_exists
    assert_success
    XDG_CONFIG_HOME="${BATS_TEST_TMPDIR}/xdg" run config_set k v
    assert_success
    assert [ -f "${BATS_TEST_TMPDIR}/xdg/worktool/config" ]
    rm -f "${CONFIG}"
    run config_exists
    assert_failure
}

@test "config_log / config_say / config_fill name the state file without handing out its path" {
    run --separate-stderr config_log error "" ": broken"
    assert_success
    assert_equal "${stderr:-}" "[ERROR] ${CONFIG}: broken"
    run config_say "config: " " (not found)"
    assert_output "config: ${CONFIG} (not found)"
    run config_fill <<<"state: {state-file} and {state-file}"
    assert_output "state: \$XDG_CONFIG_HOME/worktool/config and \$XDG_CONFIG_HOME/worktool/config"
}

# --- reading -----------------------------------------------------------------

# config_get / config_get_all / config_each output of "$@" into a file, then
# cmp against the bytes printf %b $1 gives: a trailing newline counts
# (bats' $output and $(...) would drop it).
_expect() {
    local _want="$1"
    shift
    printf '%b' "${_want}" >"${EXPECTED}"
    "$@" >"${BATS_TEST_TMPDIR}/got" || fail "$* failed"
    cmp -- "${EXPECTED}" "${BATS_TEST_TMPDIR}/got" \
        || fail "$*: got $(od -c "${BATS_TEST_TMPDIR}/got" | head -3)"
}

@test "config_get reads the first occurrence as value + LF (a bare key: LF, like key=); absent file or key prints nothing" {
    _expect '' config_get tmux
    _bytes "${CONFIG}" '# c\ntmux=host\ntmux=inside\nhome\npath=/a=b\nhome=/late\nempty=\nlast'
    _expect 'host\n' config_get tmux
    _expect '/a=b\n' config_get path
    _expect '\n' config_get home
    _expect '\n' config_get empty
    _expect '\n' config_get last
    _expect '' config_get box
    # bare and `key=` print the same bytes
    config_get home >"${BATS_TEST_TMPDIR}/bare"
    config_get empty >"${BATS_TEST_TMPDIR}/empty"
    run cmp -- "${BATS_TEST_TMPDIR}/bare" "${BATS_TEST_TMPDIR}/empty"
    assert_success
}

@test "config_get_all reads every occurrence in file order (a bare key as empty), the last line without a newline too" {
    _bytes "${CONFIG}" 'link=~/.aws\n# link=no\nlinks=no\nlink\nlink=.b\nlink=.c'
    local _t='~'
    _expect "${_t}/.aws\\n\\n.b\\n.c\\n" config_get_all link
}

# Records every config_each call, one line each.
_record() { printf '%s|%s|%s|%s\n' "$1" "$2" "$3" "$4"; }

@test "config_each passes line number, key, has-value and value of every entry; comments and blanks skipped" {
    _bytes "${CONFIG}" '# c\n\ntmux=host\n   \nhome\n  # indented\nfuture=a = b\nlast=x'
    _expect '3|tmux|1|host\n5|home|0|\n7|future|1|a = b\n8|last|1|x\n' config_each _record
}

_stop_at_home() { [[ "$2" != home ]] || { echo "stop at $1"; return 3; }; }

@test "config_each stops at the first failing callback and returns its status" {
    _bytes "${CONFIG}" 'tmux=host\nhome=/x\nbox=dev\n'
    run config_each _stop_at_home
    assert_failure 3
    assert_output "stop at 2"
}

# --- writing: in place, byte-exact -------------------------------------------

@test "config_set replaces its keys in place, drops their duplicates, appends new keys, keeps every other line" {
    # The historical tmux entries belong to the untouched state.
    _bytes "${CONFIG}" '# notes\n\nlink=~/.aws\nterminal=none\ntmux=host\nfuture=x = y\nlink=~/.aws\nbox=dev\r\nlink=.b\nterminal=none\ntmux=inside\nhome\n  \n# end\n'
    _bytes "${EXPECTED}" '# notes\n\nlink=~/.aws\nterminal=ghostty\ntmux=host\nfuture=x = y\nlink=~/.aws\nbox=dev\r\nlink=.b\ntmux=inside\nhome=/srv/box\n  \n# end\nhome.source=user\nextra=1\n'
    run config_set terminal ghostty home /srv/box home.source user extra 1
    assert_success
    _assert_bytes
}

# EOF framings, one `<name>|<tail>` per line; the tail is a printf %b
# string ending the file.
_framings() {
    printf '%s\n' \
        'nl|link=.a\n' \
        'nonl|link=.a' \
        'blanks|link=.a\n\n\n' \
        'ws|link=.a\n  \t ' \
        'crlf|link=.a\r\n# c\r\n' \
        'crlf-nonl|link=.a\r\n# c\r' \
        'crlf-blanks|link=.a\r\n\r\n\r\n' \
        'crlf-ws|link=.a\r\n  \t \r'
}

@test "config_set replace-only keeps every EOF framing byte-for-byte" {
    local _name _tail
    while IFS='|' read -r _name _tail; do
        _bytes "${CONFIG}" "# h\nhome=/old\n${_tail}"
        _bytes "${EXPECTED}" "# h\nhome=/new\n${_tail}"
        run config_set home /new
        assert_success
        run cmp -- "${EXPECTED}" "${CONFIG}"
        [[ "${status}" -eq 0 ]] || fail "framing ${_name}: ${output}"
    done < <(_framings)
}

@test "config_set replace-only keeps a missing final newline on its own last line" {
    _bytes "${CONFIG}" 'link=~/.aws\nhome=/old'
    _bytes "${EXPECTED}" 'link=~/.aws\nhome=/new'
    run config_set home /new
    assert_success
    _assert_bytes
}

@test "config_set appending keeps every EOF framing and separates a last line without a newline" {
    local _name _tail _sep
    while IFS='|' read -r _name _tail; do
        _sep=''
        [[ "${_tail}" == *'\n' ]] || _sep='\n'
        _bytes "${CONFIG}" "# h\n${_tail}"
        _bytes "${EXPECTED}" "# h\n${_tail}${_sep}home=/new\n"
        run config_set home /new
        assert_success
        run cmp -- "${EXPECTED}" "${CONFIG}"
        [[ "${status}" -eq 0 ]] || fail "framing ${_name}: ${output}"
    done < <(_framings)
}

@test "config_set keeps backslashes and spaces verbatim" {
    _bytes "${CONFIG}" 'note=a\\tb \\\\ c\nbox=dev\n'
    printf '%s\n' 'note=a\tb \\ c' 'box=dev' 'home=/srv/my \n box' >"${EXPECTED}"
    run config_set home '/srv/my \n box'
    assert_success
    _assert_bytes
}

@test "config_set creates a missing file (and its directory) with a header" {
    run config_set home /srv/box home.source default
    assert_success
    {
        head -n 1 "${CONFIG}"
        printf '%s\n' home=/srv/box home.source=default
    } >"${EXPECTED}"
    _assert_bytes
    run head -n 1 "${CONFIG}"
    assert_output --regexp '^# worktool state'
}

@test "config_set keeps the file's mode and leaves only the file behind" {
    _bytes "${CONFIG}" 'tmux=host\n'
    chmod 0640 "${CONFIG}"
    run config_set tmux inside
    assert_success
    assert_equal "$(stat -c %a "${CONFIG}")" "640"
    run ls -A "$(dirname -- "${CONFIG}")"
    assert_output "config"
}

@test "config_set replaces the file by rename: a reader holding the old file still reads the old bytes" {
    _bytes "${CONFIG}" '# old\ntmux=host\n'
    cp "${CONFIG}" "${EXPECTED}"
    local _fd _held
    exec {_fd}<"${CONFIG}"
    run config_set tmux inside
    assert_success
    _held="${BATS_TEST_TMPDIR}/held"
    cat <&"${_fd}" >"${_held}"
    exec {_fd}<&-
    run cmp -- "${EXPECTED}" "${_held}"
    assert_success
}

@test "a failing render writes nothing: config_set returns 1, the file keeps its bytes" {
    _bytes "${CONFIG}" '# keep\nhome=/old\n'
    cp "${CONFIG}" "${EXPECTED}"
    _config_render() { printf 'partial\n'; return 1; }
    run config_set home /new
    assert_failure 1
    _assert_bytes
    run ls -A "$(dirname -- "${CONFIG}")"
    assert_output "config"
}

@test "config_set with an odd number of arguments is refused and writes nothing" {
    _bytes "${CONFIG}" 'tmux=host'
    cp "${CONFIG}" "${EXPECTED}"
    run config_set tmux
    assert_failure
    _assert_bytes
}

@test "config_write_atomic replaces by rename: a reader holding the old file still reads the old bytes" {
    local _f="${BATS_TEST_TMPDIR}/other" _fd _held="${BATS_TEST_TMPDIR}/held"
    _bytes "${_f}" 'old\n'
    cp "${_f}" "${EXPECTED}"
    exec {_fd}<"${_f}"
    run config_write_atomic "${_f}" <<<"new"
    assert_success
    cat <&"${_fd}" >"${_held}"
    exec {_fd}<&-
    run cmp -- "${EXPECTED}" "${_held}"
    assert_success
}

@test "config_write_atomic replaces the file with stdin byte-for-byte and keeps its mode" {
    local _f="${BATS_TEST_TMPDIR}/other"
    _bytes "${_f}" 'old\n'
    chmod 0604 "${_f}"
    _bytes "${EXPECTED}" 'new\n\n'
    run config_write_atomic "${_f}" <"${EXPECTED}"
    assert_success
    run cmp -- "${EXPECTED}" "${_f}"
    assert_success
    assert_equal "$(stat -c %a "${_f}")" "604"
}

# --- concurrency ---------------------------------------------------------------

# Wait until any of the files $@ exists. The bound only stops a broken
# race from hanging the suite; no outcome depends on how long a step takes.
_await() {
    local _i _f
    for _i in $(seq 1 3000); do
        for _f in "$@"; do
            [[ ! -e "${_f}" ]] || return 0
        done
        sleep 0.01
    done
    echo "race step never happened: $*"
    return 1
}

# Two writers of different keys, forced to interleave (issue #814): no
# outcome depends on the scheduler. Writer A pauses inside config_set right
# after it has read the file, until writer B has either finished its own
# write or is shown to be held off by A's lock (a non-blocking flock on the
# lock directory fails). Serialised, B is held off, A lands, then B reads
# A's result and both keys land; unserialised, B's write completes during
# A's pause and A's rename of its stale render erases B's key, every time.
# Writer A's _config_render (installed under that name by _race_paused):
# render as usual, then hold the write until writer B has moved.
_render_then_pause() {
    _config_render_real "$@" || return 1
    : >"${RACE_SIG}/a-read"
    _await "${RACE_SIG}/b-done" "${RACE_SIG}/b-blocked" >&2
}

_race_paused() {
    local _sig="${BATS_TEST_TMPDIR}/race" _dir _a=0 _b=0
    RACE_SIG="${_sig}"
    _dir="$(dirname -- "${CONFIG}")"
    mkdir -p "${_sig}" "${_dir}"
    (
        eval "$(declare -f _config_render | sed '1s/^_config_render /_config_render_real /')"
        eval "$(declare -f _render_then_pause | sed '1s/^_render_then_pause /_config_render /')"
        config_set "$1" a
    ) &
    local _pa=$!
    (
        _await "${_sig}/a-read" || exit 1
        if flock -n "${_dir}" true; then
            config_set "$2" b || exit 1
            : >"${_sig}/b-done"
        else
            : >"${_sig}/b-blocked"
            config_set "$2" b
        fi
    ) &
    local _pb=$!
    wait "${_pa}" || _a=$?
    wait "${_pb}" || _b=$?
    [[ "${_a}" -eq 0 && "${_b}" -eq 0 ]] \
        || { echo "a writer failed (A=${_a}, B=${_b})"; return 1; }
    [[ "$(config_get "$1")" == a && "$(config_get "$2")" == b ]] \
        || { echo "lost a write"; return 1; }
}

@test "two concurrent config_set calls both land (flock)" {
    _bytes "${CONFIG}" '# shared\n'
    run _race_paused home box
    assert_success
}

@test "the paused race loses a write when config_set is not locked" {
    _bytes "${CONFIG}" '# shared\n'
    _config_locked() { shift; "$@"; }
    run _race_paused home box
    assert_failure
    assert_output --partial 'lost a write'
}

@test "without flock(1) config_set refuses (exit 1, a clear error) and writes nothing" {
    _config_have_flock() { return 1; }
    ! _config_have_flock || fail "the flock seam was not overridden"
    _bytes "${CONFIG}" 'home=/old\n'
    cp "${CONFIG}" "${EXPECTED}"
    run --separate-stderr config_set home /new
    assert_failure 1
    assert_equal "${stderr:-}" "[ERROR] flock (util-linux) not found: cannot lock ${CONFIG} for writing"
    _assert_bytes
    run ls -A "$(dirname -- "${CONFIG}")"
    assert_output "config"
}
