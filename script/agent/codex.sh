#!/usr/bin/env bash
# Launch Codex inside a docker container without the caller's GitHub
# authentication (issues #242, #1163). The host needs only docker, git and
# just: the container (dockerfile/Dockerfile.agent) carries bash, jq, git,
# just, the docker CLI and a pinned Codex.
set -euo pipefail

# global: the EXIT trap runs after main returns
_scratch=""

main() {
    local _help=0 _root _rc=0 _image _codex_home _sock _docker_host _common _user _gid _workdir
    local -a _args=() _mounts=() _tty=() _group=()
    while [[ $# -gt 0 ]]; do
        case "$1" in
            -h|--help) _help=1; shift ;;
            --) shift; _args=("$@"); break ;;
            *) printf "codex.sh: unknown option '%s' (see --help)\n" "$1" >&2; return 2 ;;
        esac
    done
    if [[ "${_help}" -eq 1 ]]; then
        printf 'Usage: just agent codex [--help] -- <codex arguments...>\n'
        printf 'Run Codex in a docker container (dockerfile/Dockerfile.agent) without\n'
        printf 'GitHub tokens or the caller gh config. The worktree is mounted at the\n'
        printf 'same path, the caller uid:gid is used, the host docker socket and\n'
        printf 'CODEX_HOME are mounted. The host needs only docker, git and just.\n'
        return 0
    fi
    command -v docker >/dev/null 2>&1 \
        || { printf 'codex.sh: docker not found on host - required (codex runs in a container)\n' >&2; return 1; }
    _root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
    _image="${WORKTOOL_AGENT_IMAGE:-worktool-agent:local}"
    _codex_home="${CODEX_HOME:-${HOME}/.codex}"
    mkdir -p "${_codex_home}"
    _docker_host="${DOCKER_HOST:-unix:///var/run/docker.sock}"
    case "${_docker_host}" in
        unix://*) _sock="${_docker_host#unix://}" ;;
        *) printf 'codex.sh: DOCKER_HOST must be a unix:// socket, got %s\n' "${_docker_host}" >&2; return 1 ;;
    esac
    docker build -q -t "${_image}" -f "${_root}/dockerfile/Dockerfile.agent" "${_root}/dockerfile" >/dev/null \
        || { printf 'codex.sh: docker build of the agent image failed\n' >&2; return 1; }
    mkdir -p "${_root}/.agents/state"
    _scratch="$(mktemp -d "${_root}/.agents/state/codex-no-gh.XXXXXX")"
    trap 'rm -rf -- "${_scratch:-}"' EXIT
    _mounts=(-v "${_root}:${_root}" -v "${_codex_home}:${_codex_home}" -v "${_sock}:${_sock}")
    # A linked worktree keeps its git data in the main clone: mount it at the
    # same path too so git inside the container resolves the same repository.
    if ! _common="$(git -c "safe.directory=${_root}" -C "${_root}" rev-parse --path-format=absolute --git-common-dir)"; then
        printf 'codex.sh: cannot resolve the git dir of %s (git rev-parse failed)\n' "${_root}" >&2
        return 1
    fi
    if [[ -d "${_common}" && "${_common}" != "${_root}"/* ]]; then
        _mounts+=(-v "${_common}:${_common}")
    fi
    [[ -t 0 && -t 1 ]] && _tty=(-t)
    # Rootless engine: the caller maps to container root, so 0:0 is what makes
    # created files belong to the caller on the host. Rootful: use uid:gid.
    _user="$(id -u):$(id -g)"
    if docker info --format '{{.SecurityOptions}}' 2>/dev/null | grep -q 'name=rootless'; then
        _user="0:0"
    else
        # Rootful: the socket is group-owned (e.g. docker); the caller uid:gid
        # needs that group inside the container to reach the daemon.
        if ! _gid="$(stat -c %g -- "${_sock}")"; then
            printf 'codex.sh: cannot stat the docker socket %s\n' "${_sock}" >&2
            return 1
        fi
        _group=(--group-add "${_gid}")
    fi
    # -w must be a mounted path: the caller PWD only when it is under the root.
    _workdir="${_root}"
    if [[ "${PWD}" == "${_root}" || "${PWD}" == "${_root}"/* ]]; then
        _workdir="${PWD}"
    fi
    docker run --rm -i "${_tty[@]}" \
        --user "${_user}" "${_group[@]}" \
        "${_mounts[@]}" -w "${_workdir}" \
        -e "HOME=${_scratch}" -e "CODEX_HOME=${_codex_home}" -e "DOCKER_HOST=unix://${_sock}" \
        -e "GH_CONFIG_DIR=${_scratch}/gh" -e "XDG_CONFIG_HOME=${_scratch}/config" \
        "${_image}" codex "${_args[@]}" || _rc=$?
    rm -rf -- "${_scratch}"
    trap - EXIT
    return "${_rc}"
}

main "$@"
