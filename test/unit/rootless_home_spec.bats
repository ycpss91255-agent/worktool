#!/usr/bin/env bats

load "${BATS_TEST_DIRNAME}/../helper/common"

setup() {
    mkdir "${BATS_TEST_TMPDIR}/bin" "${BATS_TEST_TMPDIR}/box-home"
    export PATH="${BATS_TEST_TMPDIR}/bin:${PATH}"
    export DOCKER_CALLS="${BATS_TEST_TMPDIR}/docker-calls"
    export HELPER_DOCKERFILE="${BATS_TEST_TMPDIR}/Dockerfile"
    cat >"${BATS_TEST_TMPDIR}/bin/id" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' 1000
STUB
    cat >"${BATS_TEST_TMPDIR}/bin/docker" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$@" >>"${DOCKER_CALLS}"
if [[ "$1" == build ]]; then
    cat >"${HELPER_DOCKERFILE}"
    printf 'sha256:%064d\n' 1
fi
STUB
    chmod +x "${BATS_TEST_TMPDIR}/bin/"{id,docker}
    # shellcheck source=lib/rootless_home.sh
    source "${REPO_ROOT}/lib/rootless_home.sh"
}

@test "rootless HOME grant runs offline by an image ID built from a digest-pinned base" {
    run rootless_home_grant "${BATS_TEST_TMPDIR}/box-home"
    assert_success
    run cat "${DOCKER_CALLS}"
    assert_line 'none'
    refute_output --partial 'apk add'
    assert_line --regexp '^sha256:[0-9a-f]{64}$'
    run cat "${HELPER_DOCKERFILE}"
    assert_success
    assert_line --regexp '^FROM alpine@sha256:[0-9a-f]{64}$'
}
