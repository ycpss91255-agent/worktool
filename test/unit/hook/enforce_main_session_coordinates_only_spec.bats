#!/usr/bin/env bats
load "${BATS_TEST_DIRNAME}/../../helper/common"
load "${BATS_TEST_DIRNAME}/../../helper/hook"

setup() {
    local root="${BATS_TEST_TMPDIR}/workspace"
    mkdir -p "${root}/src" "${root}/.worktree/x"
    git init -q "${root}/src"
    MAIN="${root}/src"
    WORK="${root}/.worktree/x"
    mkdir -p "${MAIN}/.agents/hook"
    cp "${HOOK_DIR}/enforce_main_session_coordinates_only.sh" "${MAIN}/.agents/hook/"
    cp -R "${HOOK_DIR}/lib" "${MAIN}/.agents/hook/"
    HOOK_DIR="${MAIN}/.agents/hook"
}

_check() {
    run_hook enforce_main_session_coordinates_only "$(jq -n \
        --arg c "$1" --arg cwd "${WORK}" --arg agent "${2:-}" \
        '{cwd:$cwd,agent_id:$agent,tool_name:"Bash",tool_input:{command:$c}}')"
}

_edit() {
    run_hook enforce_main_session_coordinates_only "$(jq -n \
        --arg p "$1" --arg cwd "${MAIN}" --arg agent "${2:-}" --arg tool "${3:-Write}" \
        '{cwd:$cwd,agent_id:$agent,tool_name:$tool,tool_input:{file_path:$p,notebook_path:$p}}')"
}

@test "Claude identity guard is not registered for Codex Bash calls" {
    run jq -e '[.hooks.PreToolUse[] | select(.matcher == "Bash")
        | .hooks[].command | select(contains("/enforce_main_session_coordinates_only.sh"))]
        | length == 0' "${REPO_ROOT}/.codex/hooks.json"
    assert_success

    run jq -e '[.hooks.PreToolUse[] | select(.matcher == "Bash")
        | .hooks[].command | select(contains("/enforce_main_session_coordinates_only.sh"))]
        | length == 1' "${REPO_ROOT}/.claude/settings.json"
    assert_success
}

@test "main session cannot commit merge or push from a worktree" {
    local command
    for command in 'git commit -m fix' 'git merge origin/main' 'git push origin topic'; do
        _check "${command}"
        assert_equal "${status}" 2
        assert_output --partial 'pr-loop'
        assert_output --partial 'milestone-fanout'
        assert_output --partial 'milestone-handover'
    done
}

@test "main session cannot run other git mutations or hide them behind options" {
    local command
    for command in 'git rebase main' 'git cherry-pick HEAD' 'git revert HEAD' \
        'git am patch' 'git reset --hard' 'git checkout -- file' 'git restore file' \
        'git stash list' 'git apply patch' 'git -C /tmp commit -m fix' \
        'git --git-dir=/tmp/repo merge main' 'git -c user.name=agent push' \
        'git pull' 'git pull --ff-only --no-ff'; do
        _check "${command}"
        assert_equal "${status}" 2
    done
}

@test "main session delegates just tests and Docker bats execution" {
    local command
    for command in 'just test unit' 'just test lint' 'just --justfile justfile test guards' \
        'just -d /tmp test unit' 'timeout 60 just test unit' \
        'docker run --rm image bats test/unit/x.bats' \
        'docker exec box /usr/bin/bats test/unit/x.bats' \
        "docker run image bash -c 'bats test/unit/x.bats'"; do
        _check "${command}"
        assert_equal "${status}" 2
    done
}

@test "main session permits developer commands without treating them as tests" {
    local command
    for command in 'just dev job wait gates --max-seconds 540' \
        'just dev worktree prune-merged' 'just dev agent codex -- exec hello'; do
        _check "${command}"
        assert_success
    done
}

@test "main session delegates acceptance execution including namespaces and leading options" {
    local command
    for command in 'just test accept-all' 'just test realbox box 5.1' \
        'just test::accept-all' 'just --justfile justfile test accept-all' \
        'just -d /tmp test accept-all' 'just --set box demo --quiet test accept-all' \
        'timeout 60 env just test accept-all'; do
        _check "${command}"
        assert_equal "${status}" 2
        assert_output --partial 'Workflow'
    done
}

@test "main session permits exact acceptance recipe listing" {
    local command
    for command in 'just --list test' 'just --justfile justfile --list test' \
        'just -d /tmp --list test'; do
        _check "${command}"
        assert_success
    done
    for command in 'just test' 'just --list test unit' 'just test accept-all --help' \
        'just test::accept-all --help'; do
        _check "${command}"
        assert_failure 2
    done
}

@test "main session delegates literal bash and sh scripts mentioning acceptance or test" {
    local body command
    mkdir -p "${WORK}/scripts"
    for body in 'just test accept-all' 'just test unit' '# just test accept-all --help'; do
        printf '%s\n' "${body}" >"${WORK}/scripts/run checks.sh"
        for command in "bash 'scripts/run checks.sh'" \
            "sh '${WORK}/scripts/run checks.sh'" \
            "timeout 60 env bash -eu -- 'scripts/run checks.sh'" \
            "bash -o errexit 'scripts/run checks.sh'"; do
            _check "${command}"
            assert_equal "${status}" 2
            assert_output --partial 'Workflow'
        done
    done
    printf 'echo ready\n' >"${WORK}/safe.sh"
    _check 'sh safe.sh'
    assert_success
    _check "bash -c 'echo ready'"
    assert_success
}

@test "main session delegates literal scripts with just options or multiple spaces" {
    local body command
    for body in 'just -q test accept-all' 'just --justfile x test unit' \
        'just   test accept-all' 'just   test unit'; do
        printf '%s\n' "${body}" >"${WORK}/checks.sh"
        for command in 'bash checks.sh' 'sh checks.sh'; do
            _check "${command}"
            assert_equal "${status}" 2
            assert_output --partial 'script tests or verification'
            _check "${command}" agent-workflow
            assert_success
        done
    done
}

@test "main session fails closed on expanded shell script paths and options" {
    printf 'echo ready\n' >"${WORK}/safe.sh"
    local command
    for command in "bash \"\$X/run.sh\"" "sh \"\$X/run.sh\"" \
        "bash \"\$OPTIONS\" safe.sh" "bash -o \"\$OPTION\" safe.sh" \
        "bash --rcfile \"\$CONFIG\" safe.sh"; do
        _check "${command}"
        assert_equal "${status}" 2
        assert_output --partial 'Expanded shell script arguments cannot be checked.'
        _check "${command}" agent-workflow
        assert_success
    done
}

@test "main session fails closed when literal script files cannot be read" {
    local command
    for command in 'bash missing.sh' 'sh missing.sh' 'bash .' \
        'bash --rcfile config missing.sh' 'sh -- missing.sh'; do
        _check "${command}"
        assert_equal "${status}" 2
        assert_output --partial 'cannot be read'
        assert_output --partial 'Workflow'
    done
}

@test "raw indirect execution mentioning acceptance is delegated with workflow exemption" {
    local command
    for command in "eval \"\$CMD\" # just --quiet test accept-all" \
        "python3 -c 'print(\"just -d /tmp test::accept-all\")'" \
        $'sh <<SCRIPT\njust --justfile justfile test accept-all\nSCRIPT' \
        "bash -c 'echo ready' # just test accept-all"; do
        _check "${command}"
        assert_equal "${status}" 2
        _check "${command}" agent-workflow
        assert_success
    done
    printf 'just test accept-all\njust test unit\n' >"${WORK}/checks.sh"
    for command in 'just test accept-all' 'just test::accept-all' 'bash checks.sh' \
        'sh missing.sh'; do
        _check "${command}" agent-workflow
        assert_success
    done
}

@test "shell startup flags cannot hide a literal script execution" {
    printf 'just test accept-all\n' >"${WORK}/checks.sh"
    local command
    for command in 'bash --norc checks.sh' 'bash --posix checks.sh' \
        'bash --noprofile --verbose checks.sh' 'bash +x checks.sh' \
        'bash --rcfile config checks.sh'; do
        _check "${command}"
        assert_equal "${status}" 2
        assert_output --partial 'script tests or verification'
    done
}

@test "main session file tools cannot edit the sibling worktree directory" {
    local tool path
    for tool in Write Edit MultiEdit NotebookEdit; do
        for path in "../worktree/x/file" "${WORK}/file" '../.worktree/x/file' '../.worktree/new/file'; do
            _edit "${path}" '' "${tool}"
            assert_equal "${status}" 2
        done
    done
    # The current checkout can itself be a linked worktree.
    git -C "${MAIN}" -c user.name=Test -c user.email=test@users.noreply.github.com \
        commit -q --allow-empty -m fixture
    git -C "${MAIN}" worktree add -q "${WORK}" -b fixture
    MAIN="${WORK}"
    _edit 'file'
    assert_equal "${status}" 2
}

@test "nonempty subagent identity allows git tests and file edits" {
    local command
    for command in 'git commit -m fix' 'git merge main' 'git push' 'just test unit' \
        'docker run image bats spec.bats'; do
        _check "${command}" 'agent-workflow'
        assert_success
    done
    _edit "${WORK}/file" 'agent-workflow'
    assert_success
    _edit "${WORK}/notebook" 'agent-workflow' NotebookEdit
    assert_success
    local identity
    for identity in 'null' '""' 'false' '123' '[]' '{}'; do
        run_hook enforce_main_session_coordinates_only "$(jq -n --argjson a "${identity}" \
            '{agent_id:$a,tool_name:"Bash",tool_input:{command:"git commit -m fix"}}')"
        assert_equal "${status}" 2
    done
}

@test "main session retains coordination reads synchronization and memory writes" {
    local command path
    for command in 'gh pr merge 1 --repo ycpss91255/worktool' \
        'gh pr comment 1 --repo ycpss91255/worktool --body-file /tmp/body' \
        'gh pr review 1 --repo ycpss91255/worktool --approve' \
        'gh issue view 416 --repo ycpss91255/worktool' \
        'git fetch' 'git log' 'git status --short' 'git diff' 'git -C /tmp log' \
        'git pull --ff-only' 'git worktree add ../.worktree/new' \
        'git worktree remove ../.worktree/old' 'git worktree prune' 'git worktree list' \
        'docker ps' 'just box status'; do
        _check "${command}"
        assert_success
    done
    for path in '.agents/memory/note.md' "${WORK}/.agents/memory/note.md" \
        "${BATS_TEST_TMPDIR}/body.md" '../worktree-other/body.md'; do
        _edit "${path}"
        assert_success
    done
}

@test "indirect shell execution fails closed when it mentions restricted actions" {
    local command
    for command in "bash -c 'git commit -m fix'" 'eval git push' \
        'printf x | xargs git commit' "bash -c \"\$CMD\" # git commit" \
        "eval \"\$CMD\" # just test unit" 'xargs just test unit' \
        $'sh <<\'SCRIPT\'\ngit merge main\nSCRIPT' \
        $'bash <<SCRIPT\njust test unit\nSCRIPT' \
        "sh <<< 'git push'" \
        "python3 -c 'import os; os.system(\"git commit -m fix\")'"; do
        _check "${command}"
        assert_equal "${status}" 2
    done
    for command in "bash -c 'git log'" 'printf x | xargs echo' "eval 'echo ready'" \
        $'cat <<EOF\ngit commit -m example\njust test unit\nEOF'; do
        _check "${command}"
        assert_success
    done
}

@test "quoted and expanded restricted launches cannot bypass the closed rule" {
    local command
    for command in "xargs 'git' 'commit'" "xargs -n 1 git -C '/tmp' 'push'" \
        "xargs 'just' 'test' unit" "git -C \"\$DIR\" commit -m fix" \
        'git -C/tmp commit -m fix'; do
        _check "${command}"
        assert_equal "${status}" 2
    done
    # Use valid JSON with agent_id omitted, as supplied for a main session.
    run_hook enforce_main_session_coordinates_only \
        '{"tool_name":"Bash","tool_input":{"command":"git commit -m fix"}}'
    assert_equal "${status}" 2
}

@test "main session limits worktree management to the approved operations" {
    local command
    for command in 'git worktree move old new' 'git worktree repair' \
        'git worktree lock old' 'git worktree unlock old'; do
        _check "${command}"
        assert_equal "${status}" 2
    done
}

@test "main session permits read-only git root flags" {
    local command
    for command in 'git --version' 'git --help' 'git -h' 'git -P log' 'git --bare log'; do
        _check "${command}"
        assert_success
    done
}

@test "file protection stays anchored to its repo despite external cwd or symlinks" {
    local outside="${BATS_TEST_TMPDIR}/other-repo"
    git init -q "${outside}"
    ln -s "${WORK}" "${outside}/alias"
    MAIN="${outside}"
    _edit "${WORK}/file"
    assert_equal "${status}" 2
    _edit 'alias/new-file'
    assert_equal "${status}" 2
    _edit "${outside}/body.md"
    assert_success
}

@test "launcher wrappers and namespace spellings cannot hide restricted actions" {
    local command
    for command in 'timeout 60 env git commit -m fix' \
        'timeout 60 timeout 30 command git push' \
        'timeout 60 env just test unit' 'just test::unit' 'just test::lint'; do
        _check "${command}"
        assert_equal "${status}" 2
    done
    _check 'timeout 60 env git log'
    assert_success
}

@test "known read-only git and fetch arguments can expand without hiding mutations" {
    local command
    for command in "git log --since=\"\$SINCE\"" "git diff \"\$REF\"" \
        "git show \"\$REF\"" "git fetch \"\$REMOTE\""; do
        _check "${command}"
        assert_success
    done
    for command in "git -c core.pager=\"\$PAGER\" log" \
        "git log \"\$(git commit -m fix)\""; do
        _check "${command}"
        assert_equal "${status}" 2
    done
}
