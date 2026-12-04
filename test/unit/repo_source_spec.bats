#!/usr/bin/env bats
# test/unit/repo_source_spec.bats - single source of the GitHub repo name (issue #1147)
#
# WHAT THIS PROVES
#   - .agents/repo.env is the one place that spells the repo (WORKTOOL_REPO)
#   - no executable file (hooks, scripts, Dockerfiles, CI, justfile) spells
#     the owner/name literal; documentation, history and test fixtures are an
#     explicit allowlist
#   - the literal commands shown in AGENTS.md and the skills equal the source
#   - hooks and scripts follow the source value (WORKTOOL_REPO_FILE override)

load "${BATS_TEST_DIRNAME}/../helper/common"
load "${BATS_TEST_DIRNAME}/../helper/hook"

setup() {
    SRC="${REPO_ROOT}/.agents/repo.env"
}

src_value() {
    bash -c 'source "$1" && printf "%s" "${WORKTOOL_REPO}"' _ "$1"
}

@test "repo.env defines WORKTOOL_REPO as owner/name" {
    [ -f "${SRC}" ]
    run src_value "${SRC}"
    [ "${status}" -eq 0 ]
    [[ "${output}" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]]
}

scan_repo_name() {
    # Allowlist: the source itself, docs and history (doc/, README.md,
    # AGENTS.md, skill and memory text, workflow header comments) and test
    # inputs (test/). Everything else must read the source.
    git -c "safe.directory=$1" -C "$1" grep -IlF -e "$2" -- \
        ':(exclude,glob)**/test/**' ':(exclude,glob)**/doc/**' \
        ':(exclude,glob)**/memory/**' ':(exclude,glob)**/skills/**' \
        ':(exclude,glob)**/workflows/**' ':(exclude,glob)**/repo.env' \
        ':(exclude,glob)**/README.md' ':(exclude,glob)**/AGENTS.md'
}

@test "no file outside the allowlist hardcodes the repo name" {
    local _repo
    _repo="$(src_value "${SRC}")"
    run scan_repo_name "${REPO_ROOT}" "${_repo}"
    if [[ "${status}" -eq 0 ]]; then
        printf 'hardcoded %s in:\n%s\n' "${_repo}" "${output}" >&2
        return 1
    fi
    assert_failure 1
    assert_output ''
}

@test "repo-name scan ignores a gitignored state file" {
    local _checkout="${BATS_TEST_TMPDIR}" _repo
    _repo="$(src_value "${SRC}")"
    git -C "${_checkout}" init -q
    printf '/.agents/state/\n' >"${_checkout}/.gitignore"
    git -C "${_checkout}" add .gitignore
    mkdir -p "${_checkout}/.agents/state"
    printf '%s\n' "${_repo}" >"${_checkout}/.agents/state/handoff"
    git -C "${_checkout}" check-ignore -q .agents/state/handoff

    run scan_repo_name "${_checkout}" "${_repo}"
    assert_output ''
    assert_failure 1
}

@test "repo-name scan finds a tracked file outside the allowlist" {
    local _checkout="${BATS_TEST_TMPDIR}" _repo
    _repo="$(src_value "${SRC}")"
    git -C "${_checkout}" init -q
    mkdir -p "${_checkout}/nested/doc"
    printf '%s\n' "${_repo}" >"${_checkout}/nested/doc/example"
    touch "${_checkout}/tracked"
    git -C "${_checkout}" add tracked nested/doc/example
    printf '%s\n' "${_repo}" >"${_checkout}/tracked"

    run scan_repo_name "${_checkout}" "${_repo}"
    assert_success
    assert_output --regexp '^(\./)?tracked$'
}

@test "literal gh -R/--repo targets in AGENTS.md and skills equal the source" {
    local _repo _bad
    _repo="$(src_value "${SRC}")"
    _bad="$(cd "${REPO_ROOT}" && grep -rhoE -- '(-R|--repo) [A-Za-z0-9_.-]+/worktool' AGENTS.md .agents/skills doc/agent \
        | awk '{print $2}' | grep -vxF -- "${_repo}" || true)"
    [ -z "${_bad}" ] || {
        printf 'doc repo differs from source: %s\n' "${_bad}" >&2
        return 1
    }
}

@test "ready-evidence hook default repo follows the source value" {
    local _f="${BATS_TEST_TMPDIR}/repo.env" _bin="${BATS_TEST_TMPDIR}/bin"
    printf 'WORKTOOL_REPO=other-org/other-repo\n' >"${_f}"
    mkdir -p "${_bin}"
    printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >>"%s/calls"\nexit 1\n' "${BATS_TEST_TMPDIR}" >"${_bin}/gh"
    chmod +x "${_bin}/gh"
    printf '[claude] 就緒，請驗收\n' >"${BATS_TEST_TMPDIR}/body"
    export PATH="${_bin}:${PATH}" WORKTOOL_REPO_FILE="${_f}"
    run_hook enforce_milestone_ready_evidence "$(hook_json "gh pr comment 7 --body-file ${BATS_TEST_TMPDIR}/body")"
    grep -qF -- '--repo other-org/other-repo' "${BATS_TEST_TMPDIR}/calls"
}

@test "publish.sh default repo follows the source value" {
    local _f="${BATS_TEST_TMPDIR}/repo.env"
    printf 'WORKTOOL_REPO=other-org/other-repo\n' >"${_f}"
    run env WORKTOOL_REPO_FILE="${_f}" "${REPO_ROOT}/script/verify/publish.sh" --help
    [[ "${output}" == *'(default: other-org/other-repo)'* ]]
}

@test "scripts and hooks read the source file" {
    local _s
    for _s in script/verify/publish.sh script/verify/evidence.sh doc/evidence/tdd.sh .agents/hook/lib/ready_evidence.sh; do
        grep -q 'repo.env' "${REPO_ROOT}/${_s}" || { printf 'no repo.env in %s\n' "${_s}" >&2; return 1; }
    done
}
