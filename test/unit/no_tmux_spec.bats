#!/usr/bin/env bats

load "${BATS_TEST_DIRNAME}/../helper/common"

@test "#1193: tracked text has no unapproved references to the retired multiplexer" {
    local _matches="${BATS_TEST_TMPDIR}/matches" _rc=0
    # Scan the working copies of tracked files, including hidden files. ADRs
    # and changelogs are historical. The spec and its fixture describe the rule.
    # The fixture allows individual lines of historical evidence, legacy
    # input and cleanup, and regressions that verify removal.
    git -c "safe.directory=${REPO_ROOT}" -C "${REPO_ROOT}" grep -iIH -- 'tmux' \
        ':(top)**' ':(top,exclude)doc/adr/**' ':(exclude,icase,glob)**/changelog*' \
        ':(top,exclude)test/unit/no_tmux_spec.bats' \
        ':(top,exclude)test/unit/fixture/legacy_tmux_references.txt' >"${_matches}" || _rc=$?
    [ "${_rc}" -le 1 ]
    LC_ALL=C sort "${_matches}" -o "${_matches}"
    diff -u "${BATS_TEST_DIRNAME}/fixture/legacy_tmux_references.txt" "${_matches}"
}
