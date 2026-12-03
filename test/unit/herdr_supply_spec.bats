#!/usr/bin/env bats
# test/unit/herdr_supply_spec.bats - herdr binary supply for the box image
# (issue #1126, ADR-0026 decision 3).
#
# WHAT THIS PROVES
#   box/herdr.pins is the ONE place that records the pinned herdr version and
#   the sha256 of both architectures' release assets; box/herdr-install.sh
#   checks that file (--check) and installs from it, failing the build with a
#   named reason when a hash is missing, malformed, or does not match the
#   downloaded bytes (ADR-0007: never silent). The installed `herdr` is a
#   wrapper that refuses `herdr update` and `herdr channel set` (the binary
#   itself sits root-owned and read-only, so it can never replace itself) and
#   otherwise execs the real binary. dockerfile/Dockerfile.box wires the three
#   together without `curl | sh`.
#
# HOW
#   The installer downloads over curl, so a file:// release directory with a
#   fake `herdr` script stands in for the upstream release assets
#   (HERDR_RELEASE_BASE overrides the download base URL). No network.

load "${BATS_TEST_DIRNAME}/../helper/common"

PINS="${REPO_ROOT}/box/herdr.pins"
INSTALL="${REPO_ROOT}/box/herdr-install.sh"
WRAPPER="${REPO_ROOT}/box/herdr-wrapper.sh"
DOCKERFILE="${REPO_ROOT}/dockerfile/Dockerfile.box"

setup() {
    REL="${BATS_TEST_TMPDIR}/release"
    mkdir -p "${REL}/v0.9.5"
    # A fake release asset per architecture: a script that reports a version.
    printf '#!/bin/sh\necho "fake-herdr $*"\n' >"${REL}/v0.9.5/herdr-linux-x86_64"
    printf '#!/bin/sh\necho "fake-herdr-arm $*"\n' >"${REL}/v0.9.5/herdr-linux-aarch64"
    SUM_AMD="$(sha256sum "${REL}/v0.9.5/herdr-linux-x86_64" | cut -d' ' -f1)"
    SUM_ARM="$(sha256sum "${REL}/v0.9.5/herdr-linux-aarch64" | cut -d' ' -f1)"
    TPINS="${BATS_TEST_TMPDIR}/herdr.pins"
    _write_pins "${SUM_AMD}" "${SUM_ARM}"
    DEST="${BATS_TEST_TMPDIR}/dest"
}

_write_pins() {
    printf 'HERDR_VERSION=0.9.5\nHERDR_SHA256_AMD64=%s\nHERDR_SHA256_ARM64=%s\n' "$1" "$2" >"${TPINS}"
}

_install() {
    HERDR_RELEASE_BASE="file://${REL}" run "${INSTALL}" --pins "${TPINS}" --dest "${DEST}" "$@"
}

# --- the pin file --------------------------------------------------------------

@test "box/herdr.pins pins 0.9.5 with a 64-hex sha256 for both architectures" {
    run grep -Ec '^HERDR_VERSION=0\.9\.5$' "${PINS}"
    assert_output 1
    run grep -Ec '^HERDR_SHA256_AMD64=[0-9a-f]{64}$' "${PINS}"
    assert_output 1
    run grep -Ec '^HERDR_SHA256_ARM64=[0-9a-f]{64}$' "${PINS}"
    assert_output 1
}

@test "herdr-install.sh --check accepts the delivered pins" {
    run "${INSTALL}" --check --pins "${PINS}"
    assert_success
}

@test "--check fails and names the key when a hash is missing" {
    printf 'HERDR_VERSION=0.9.5\nHERDR_SHA256_AMD64=%s\n' "${SUM_AMD}" >"${TPINS}"
    run "${INSTALL}" --check --pins "${TPINS}"
    assert_failure 1
    assert_output --partial "HERDR_SHA256_ARM64"
    assert_output --partial "missing"
}

@test "--check fails when a hash is not 64 lowercase hex (short, uppercase, non-hex)" {
    local _bad
    for _bad in "abc123" "$(printf '%s' "${SUM_ARM}" | tr 'a-f' 'A-F')" "$(printf 'z%.0s' {1..64})"; do
        _write_pins "${SUM_AMD}" "${_bad}"
        run "${INSTALL}" --check --pins "${TPINS}"
        assert_failure 1
        assert_output --partial "HERDR_SHA256_ARM64"
        assert_output --partial "64 lowercase hex"
    done
}

@test "--check fails when the version is missing or not a plain x.y.z" {
    printf 'HERDR_SHA256_AMD64=%s\nHERDR_SHA256_ARM64=%s\n' "${SUM_AMD}" "${SUM_ARM}" >"${TPINS}"
    run "${INSTALL}" --check --pins "${TPINS}"
    assert_failure 1
    assert_output --partial "HERDR_VERSION"
    printf 'HERDR_VERSION=latest\nHERDR_SHA256_AMD64=%s\nHERDR_SHA256_ARM64=%s\n' "${SUM_AMD}" "${SUM_ARM}" >"${TPINS}"
    run "${INSTALL}" --check --pins "${TPINS}"
    assert_failure 1
    assert_output --partial "HERDR_VERSION"
}

@test "--check fails on a missing pins file" {
    run "${INSTALL}" --check --pins "${BATS_TEST_TMPDIR}/nope"
    assert_failure 1
    assert_output --partial "nope"
}

# --- install -------------------------------------------------------------------

@test "install (amd64) verifies the hash, puts the binary read-only under libexec and the wrapper on bin" {
    _install --arch amd64
    assert_success
    assert [ -x "${DEST}/libexec/worktool/herdr" ]
    assert [ "$(stat -c %a "${DEST}/libexec/worktool/herdr")" = 555 ]
    assert [ -x "${DEST}/bin/herdr" ]
    run "${DEST}/bin/herdr" --version
    assert_success
    assert_output "fake-herdr --version"
}

@test "install (arm64) takes the aarch64 asset against the arm64 hash" {
    _install --arch arm64
    assert_success
    run "${DEST}/bin/herdr" --version
    assert_output "fake-herdr-arm --version"
}

@test "install fails with a hash-mismatch message and installs nothing when the bytes differ" {
    _write_pins "${SUM_AMD}" "${SUM_ARM}"
    printf 'tampered\n' >>"${REL}/v0.9.5/herdr-linux-x86_64"
    _install --arch amd64
    assert_failure 1
    assert_output --partial "sha256 mismatch"
    assert_output --partial "herdr-linux-x86_64"
    assert [ ! -e "${DEST}/libexec/worktool/herdr" ]
    assert [ ! -e "${DEST}/bin/herdr" ]
}

@test "install fails when the pins are invalid, before downloading anything" {
    printf 'HERDR_VERSION=0.9.5\n' >"${TPINS}"
    HERDR_RELEASE_BASE="file:///nonexistent" run "${INSTALL}" --pins "${TPINS}" --dest "${DEST}" --arch amd64
    assert_failure 1
    assert_output --partial "HERDR_SHA256_AMD64"
    refute_output --partial "download"
}

@test "install fails clearly when the asset cannot be downloaded" {
    rm "${REL}/v0.9.5/herdr-linux-x86_64"
    _install --arch amd64
    assert_failure 1
    assert_output --partial "download"
    assert [ ! -e "${DEST}/bin/herdr" ]
}

@test "install refuses an unknown architecture" {
    _install --arch riscv64
    assert_failure 2
    assert_output --partial "riscv64"
}

@test "the installer never pipes a download into a shell" {
    assert [ -f "${INSTALL}" ]
    run grep -En '\|[[:space:]]*(ba|z)?sh\b' "${INSTALL}"
    assert_failure
}

# --- wrapper: update is refused -------------------------------------------------

_wrapper_env() {
    # The wrapper execs the real binary at a path it reads from
    # HERDR_REAL_BIN (default: the image's libexec path), so a stand-in works.
    REAL="${BATS_TEST_TMPDIR}/real-herdr"
    printf '#!/bin/sh\necho "real $*"\n' >"${REAL}"
    chmod +x "${REAL}"
    export HERDR_REAL_BIN="${REAL}"
}

@test "wrapper passes ordinary commands through to the real binary" {
    _wrapper_env
    run "${WRAPPER}" --version
    assert_success
    assert_output "real --version"
    run "${WRAPPER}" session list
    assert_output "real session list"
}

@test "wrapper gives Herdr's remote commands an executable SHELL path for OpenSSH" {
    _wrapper_env
    cat >"${REAL}" <<'HERDR'
#!/bin/sh
printf '%s\n' "${SHELL}"
HERDR
    local shell_path
    shell_path="$(command -v bash)"

    run env SHELL=bash "${WRAPPER}" machine status
    assert_success
    assert_output "${shell_path}"
    run env SHELL=bash "${WRAPPER}" --machine=ci-remote workspace list
    assert_success
    assert_output "${shell_path}"
    run env SHELL=bash "${WRAPPER}" --remote localhost
    assert_success
    assert_output "${shell_path}"
    run env SHELL="${shell_path}" "${WRAPPER}" machine status
    assert_success
    assert_output "${shell_path}"
    run env SHELL=bash "${WRAPPER}" workspace list
    assert_success
    assert_output bash
    run env SHELL=bash "${WRAPPER}" agent prompt w1:p1 --machine
    assert_success
    assert_output bash
}

@test "wrapper refuses 'herdr update' (also after global options) without running the binary" {
    _wrapper_env
    local _args
    for _args in "update" "update --handoff" "--session x update" "--machine m update" "--remote host update"; do
        # shellcheck disable=SC2086  # word splitting of the case string is the point
        run "${WRAPPER}" ${_args}
        assert_failure 2
        assert_output --partial "disabled"
        assert_output --partial "box/herdr.pins"
        refute_output --partial "real "
    done
}

@test "wrapper refuses 'herdr channel set' but lets 'channel' queries through" {
    _wrapper_env
    run "${WRAPPER}" channel set preview
    assert_failure 2
    assert_output --partial "disabled"
    run "${WRAPPER}" channel get
    assert_success
    assert_output "real channel get"
}

@test "wrapper does not mistake the word update inside another command for self-update" {
    _wrapper_env
    run "${WRAPPER}" pane run update
    assert_success
    assert_output "real pane run update"
}

# --- Dockerfile.box --------------------------------------------------------------

@test "Dockerfile.box layers herdr over BASE_IMAGE from the pins, verified, with a version smoke check" {
    assert [ -f "${DOCKERFILE}" ]
    run grep -E '^ARG BASE_IMAGE=ubuntu:26\.04$' "${DOCKERFILE}"
    assert_success
    run grep -E '^FROM \$\{BASE_IMAGE\}' "${DOCKERFILE}"
    assert_success
    run grep -F 'box/herdr.pins' "${DOCKERFILE}"
    assert_success
    run grep -F 'herdr-install.sh' "${DOCKERFILE}"
    assert_success
    run grep -F 'herdr-wrapper.sh' "${DOCKERFILE}"
    assert_success
    run grep -E 'herdr --version' "${DOCKERFILE}"
    assert_success
    run grep -En '\|[[:space:]]*(ba|z)?sh\b' "${DOCKERFILE}"
    assert_failure
}

@test "Dockerfile.box picks the architecture from TARGETARCH and downloads through the build's proxy arg" {
    run grep -E 'TARGETARCH' "${DOCKERFILE}"
    assert_success
    # The predefined http_proxy build arg (ADR-0023) reaches curl without any
    # Dockerfile text of its own; the file must not pin or unset it.
    run grep -E 'unset http_proxy|ENV http_proxy|--noproxy' "${DOCKERFILE}"
    assert_failure
}
