#!/usr/bin/env bash
# verify-all.sh - run `just test accept-all` in the acceptance container, as the
# CI verify-all job does (#1097). The checkout is mounted at the same
# absolute path inside and outside, so the Docker gates it starts through
# the host daemon see the same code; a linked worktree also gets its
# common Git directory mounted read-only (lib/git_common_dir.sh).
# shellcheck source-path=SCRIPTDIR/../../lib
set -euo pipefail
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
REPO_ROOT="$(cd -- "${SCRIPT_DIR}/../.." && pwd -P)"
# shellcheck source=log.sh
source "${REPO_ROOT}/lib/log.sh"
# shellcheck source=git_common_dir.sh
source "${REPO_ROOT}/lib/git_common_dir.sh"
HELP=0
for ARG in "$@"; do
    case "${ARG}" in
        --help|-h) HELP=1 ;;
        *) printf "verify-all.sh: unknown option '%s' (see --help)\n" "${ARG}" >&2; exit 2 ;;
    esac
done
if [[ "${HELP}" == 1 ]]; then
    printf 'Usage: just test verify-all [--help]\n'
    printf 'Run "just test accept-all" in worktool-verify:local as the CI verify-all job does\n'
    printf '(build the image first with "just test verify-env"). Works from a plain\n'
    printf 'clone and from a linked worktree (common Git directory mounted read-only).\n'
    exit 0
fi
GIT_MOUNT=()
if ! GIT_SPEC="$(git_common_dir_mount "${REPO_ROOT}")"; then
    log_error "verify-all.sh: cannot resolve the common Git directory of ${REPO_ROOT}"
    exit 1
fi
if [[ -n "${GIT_SPEC}" ]]; then
    GIT_MOUNT=(-v "${GIT_SPEC}")
fi
docker run --rm -e TEST_IMAGE_PREBUILT -e GH_TOKEN -e CI \
    -e WORKTOOL_VERIFY_GATE_RUN -e WORKTOOL_VERIFY_GATE_SHA -e WORKTOOL_VERIFY_GATE_REPO \
    -v /var/run/docker.sock:/var/run/docker.sock \
    -v "${REPO_ROOT}:${REPO_ROOT}" "${GIT_MOUNT[@]}" -w "${REPO_ROOT}" \
    worktool-verify:local -c 'just test accept-all'
