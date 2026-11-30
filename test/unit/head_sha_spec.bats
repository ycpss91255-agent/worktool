#!/usr/bin/env bats
# shellcheck source-path=SCRIPTDIR  # resolve `source=` relative to this file's dir
# test/unit/head_sha_spec.bats - lib/head_sha.sh (issue #1095)
#
# Contract under test: head_sha prints the full 40-character commit SHA of
# the checkout at $1 on stdout and exits 0; a directory that is not a
# checkout, or git output that is not a full lowercase SHA, fails closed
# (exit 1, nothing on stdout).

load "${BATS_TEST_DIRNAME}/../helper/common"
bats_require_minimum_version 1.5.0

setup() {
    # shellcheck source=../../lib/head_sha.sh
    source "${LIB_DIR}/head_sha.sh"
    CHECKOUT="${BATS_TEST_TMPDIR}/checkout"
    git init -q "${CHECKOUT}"
    git -C "${CHECKOUT}" -c user.name=t -c user.email=t@example.invalid \
        commit -q --allow-empty -m init
}

@test "#1095: head_sha prints the full 40-character HEAD SHA of a checkout" {
    local expected
    expected="$(git -C "${CHECKOUT}" rev-parse HEAD)"
    run --separate-stderr head_sha "${CHECKOUT}"
    assert_success
    assert_output "${expected}"
    [[ "${output}" =~ ^[0-9a-f]{40}$ ]]
}

@test "#1095: head_sha fails closed outside a checkout" {
    mkdir -p "${BATS_TEST_TMPDIR}/plain"
    run --separate-stderr head_sha "${BATS_TEST_TMPDIR}/plain"
    assert_failure 1
    assert_output ''
}

@test "#1095: head_sha refuses git output that is not a full SHA" {
    mkdir -p "${BATS_TEST_TMPDIR}/bin"
    printf '#!/usr/bin/env bash\nprintf "abc123\\n"\n' >"${BATS_TEST_TMPDIR}/bin/git"
    chmod +x "${BATS_TEST_TMPDIR}/bin/git"
    PATH="${BATS_TEST_TMPDIR}/bin:${PATH}" run --separate-stderr head_sha "${CHECKOUT}"
    assert_failure 1
    assert_output ''
}
