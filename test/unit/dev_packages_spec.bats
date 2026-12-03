#!/usr/bin/env bats
# test/unit/dev_packages_spec.bats - the dev box package list (issue #1128)
#
# WHAT THIS PROVES
#   ADR-0026: the dev box has no tmux package; herdr comes from the box
#   image (#1126), never from an init_hook download. box/dev.ini keeps
#   ripgrep fzf fish. The prose copies of that list (doc/manifest.md,
#   doc/structure.md, README.md) must agree with box/dev.ini (ADR-0005:
#   one source, copies must not drift).
#
# Out of scope: TMUX_TMPDIR, init_hooks and environment scrubbing (E1-E3).

load "${BATS_TEST_DIRNAME}/../helper/common"

setup() {
    MANIFEST="${REPO_ROOT}/box/dev.ini"
}

_packages() {
    sed -n 's/^additional_packages="\(.*\)"$/\1/p' "${MANIFEST}"
}

@test "box/dev.ini additional_packages is exactly 'ripgrep fzf fish'" {
    run _packages
    assert_success
    assert_output "ripgrep fzf fish"
}

@test "box/dev.ini additional_packages does not contain tmux" {
    run _packages
    refute_output --regexp '(^| )tmux( |$)'
}

@test "box/dev.ini adds no herdr download init_hook (the image supplies herdr)" {
    run grep -E \
        -e '^init_hooks(=.*)?[=[:space:]/;&|()](curl|wget)([[:space:];&|()]|$)' \
        -e '^init_hooks=.*(github[.]com/herdrdev/|/releases/(download|latest))' \
        "${MANIFEST}"
    assert_equal "${status}" 1
}

@test "doc/manifest.md quotes box/dev.ini's additional_packages line verbatim" {
    run grep -Fxq "$(grep '^additional_packages=' "${MANIFEST}")" "${REPO_ROOT}/doc/manifest.md"
    assert_success
}

@test "no doc copy lists tmux among the dev box packages" {
    local _f
    for _f in doc/manifest.md doc/structure.md README.md; do
        run grep -nE 'fzf( \+)? tmux' "${REPO_ROOT}/${_f}"
        assert_failure
    done
}

@test "README.md no longer says tmux was installed in M3" {
    run grep -nF '先裝的 tmux' "${REPO_ROOT}/README.md"
    assert_failure
}
