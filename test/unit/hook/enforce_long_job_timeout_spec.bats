#!/usr/bin/env bats
# test/unit/hook/enforce_long_job_timeout_spec.bats - .agents/hook/enforce_long_job_timeout.sh
#
# A Claude long FOREGROUND job (a `just test` tier, script/test/test.sh, an image
# build, a compose service run) must be bounded: run_in_background, the Bash
# timeout param, or a self-wrapped timeout(1). Otherwise the hook blocks
# (exit 2) so a hung gate can never wedge the session. Words inside quoted
# text or a heredoc body (commit messages, PR bodies, files being written)
# are data, not launches.

load "${BATS_TEST_DIRNAME}/../../helper/common"
load "${BATS_TEST_DIRNAME}/../../helper/hook"

# _payload <command> [run_in_background] [timeout]  (JSON literals: null = unset)
_payload() {
    jq -n --arg c "$1" --argjson bg "${2:-null}" --argjson to "${3:-null}" \
        '{tool_name:"Bash", tool_input:({command:$c}
            + (if $bg == null then {} else {run_in_background:$bg} end)
            + (if $to == null then {} else {timeout:$to} end))}'
}

_check() { run_hook enforce_long_job_timeout "$(_payload "$@")"; }

# Implementer CLI rust-v0.160.0: unified_exec/exec_command.rs:520-531
# forwards only command in tool_input; PreToolUse also carries turn_id.
_implementer_payload() {
    jq -n --arg c "$1" --arg cwd "${BATS_TEST_TMPDIR}" '{
        session_id:"s", turn_id:"t", transcript_path:"/missing/transcript.jsonl",
        cwd:$cwd, hook_event_name:"PreToolUse", model:"m", tool_name:"Bash",
        tool_input:{command:$c}, tool_use_id:"exec-1"
    }'
}

@test "implementer without role allows standalone long jobs without a timeout field" {
    unset WORKTOOL_AGENT_ROLE
    local cmd
    for cmd in 'just test lint' 'just test accept-all'; do
        run_hook enforce_long_job_timeout "$(_implementer_payload "$cmd")"
        assert_success
    done
}

@test "implementer pr-loop still blocks long gates and waits without a timeout field" {
    local WORKTOOL_AGENT_ROLE=pr-loop
    export WORKTOOL_AGENT_ROLE
    local cmd
    for cmd in 'just test changed' 'tail --pid=1 -n 0 -f /dev/null'; do
        run_hook enforce_long_job_timeout "$(_implementer_payload "$cmd")"
        assert_failure 2
        assert_output --partial 'pr-loop: delegate'
    done
}

@test "Claude blocks 'just test accept-all' without a time bound" {
    unset WORKTOOL_AGENT_ROLE
    _check 'just test accept-all'
    assert_failure 2
    assert_output --partial 'long-running foreground command with no time bound'
}

@test "Claude blocks 'just test realbox' without a time bound" {
    unset WORKTOOL_AGENT_ROLE
    _check 'just test realbox'
    assert_failure 2
    assert_output --partial 'long-running foreground command with no time bound'
}

@test "Claude allows bounded acceptance commands" {
    unset WORKTOOL_AGENT_ROLE
    local cmd
    for cmd in 'just test accept-all' 'just test realbox'; do
        _check "$cmd" null 600000
        assert_success
        _check "$cmd" true
        assert_success
        _check "timeout 600 $cmd"
        assert_success
    done
}

@test "pr-loop delegates 'just test accept-all' even with a time bound" {
    local WORKTOOL_AGENT_ROLE=pr-loop
    export WORKTOOL_AGENT_ROLE
    _check 'just test accept-all' true 600000
    assert_failure 2
    assert_output --partial 'pr-loop: delegate long gates'
}

@test "pr-loop delegates 'just test realbox' even with a time bound" {
    local WORKTOOL_AGENT_ROLE=pr-loop
    export WORKTOOL_AGENT_ROLE
    _check 'just test realbox' true 600000
    assert_failure 2
    assert_output --partial 'pr-loop: delegate long gates'
}

@test "pr-loop permits individual short acceptance checks" {
    local cmd
    local WORKTOOL_AGENT_ROLE=pr-loop
    export WORKTOOL_AGENT_ROLE
    for cmd in 'just test diagram' 'just test ui' 'just test setup' \
        'just test evidence' 'just test gate' 'just test publish'; do
        _check "$cmd"
        assert_success
    done
}

@test "Claude input without turn_id still blocks lint without a timeout" {
    unset WORKTOOL_AGENT_ROLE
    # Claude Code hooks reference: common input fields, with no turn_id.
    run_hook enforce_long_job_timeout "$(jq -n --arg cwd "${BATS_TEST_TMPDIR}" '{
        session_id:"abc123", transcript_path:"/missing/transcript.jsonl",
        cwd:$cwd, permission_mode:"default", hook_event_name:"PreToolUse",
        tool_name:"Bash", tool_use_id:"toolu_01ABC123",
        tool_input:{command:"just test lint", description:"Run lint"}
    }')"
    assert_failure 2
    assert_output --partial 'long-running foreground command with no time bound'
}

@test "implementer without role still blocks foreground polling" {
    unset WORKTOOL_AGENT_ROLE
    local cmd
    for cmd in 'tail --pid=1 -n 0 -f /dev/null' 'while kill -0 1; do sleep 1; done'; do
        run_hook enforce_long_job_timeout "$(_implementer_payload "$cmd")"
        assert_failure 2
        assert_output --partial 'foreground'
    done
}

# --- blocked -----------------------------------------------------------------

@test "blocks 'just test unit' with no bound" {
    _check "just test unit"
    assert_failure 2
    assert_output --partial "BLOCKED"
    assert_output --partial "timeout"
}

@test "blocks a bare 'just test' (all seven gates)" {
    _check "just test"
    assert_failure 2
}

@test "blocks the test runner script called directly" {
    _check "./script/test/test.sh --system-real"
    assert_failure 2
}

@test "blocks 'docker build' with no bound" {
    _check "docker build -t x ."
    assert_failure 2
}

@test "blocks a docker compose service run with no bound" {
    _check "docker compose -f compose.yaml run --rm x"
    assert_failure 2
}

@test "blocks an env-prefixed long launch" {
    _check "TEST_IMAGE=x just test lint"
    assert_failure 2
}

@test "still blocks a real long launch after a cd prefix" {
    _check "cd /repo && just test system-real"
    assert_failure 2
}

@test "still blocks a long launch that follows a heredoc" {
    _check "$(printf 'cat > a.txt <<%s\nx\nEOF\njust test unit' "'EOF'")"
    assert_failure 2
}

@test "an unrelated timeout text elsewhere does not bound a long launch" {
    _check "echo timeout 1; just test unit"
    assert_failure 2
    _check "printf 'timeout 1'; docker build ."
    assert_failure 2
}

@test "a timeout(1) on another sub-command does not bound the long one" {
    _check "timeout 5 true && just test unit"
    assert_failure 2
}

# --- allowed -----------------------------------------------------------------

@test "allows 'just test unit' when the timeout param is set" {
    _check "just test unit" null 600000
    assert_success
}

@test "allows 'just test unit' when run_in_background is true" {
    _check "just test unit" true
    assert_success
}

@test "allows a self-wrapped timeout(1) command" {
    _check "timeout 600 just test unit"
    assert_success
}

@test "allows a self-wrapped timeout(1) launch after a cd prefix or a wrapper" {
    _check "cd /repo && timeout 600 just test unit"
    assert_success
    _check "sudo timeout --signal KILL 600 docker build ."
    assert_success
}

@test "allows the quick test help" {
    _check "just test help"
    assert_success
}

@test "allows a short box verb" {
    _check "just box status"
    assert_success
}

@test "blocks a real 'just box assemble' with no bound" {
    _check "just box assemble"
    assert_failure 2
}

@test "allows 'just box assemble --dry-run'" {
    _check "just box assemble --dry-run"
    assert_success
}

@test "allows a git commit whose message contains trigger words" {
    _check "git commit -m 'just test unit; docker build wording'"
    assert_success
}

@test "allows a multi-line cd + git commit with trigger words in the body" {
    _check "$(printf 'cd /repo\ngit add x\ngit commit -m "ran just test and docker build"')"
    assert_success
}

@test "allows a heredoc whose body carries trigger words" {
    _check "$(printf 'cat > spec.bats <<%s\n_check \"just test unit\"\ndocker build -t x .\nEOF' "'EOF'")"
    assert_success
}

@test "allows a short ordinary command" {
    _check "git status"
    assert_success
}

# --- nested launches (codex round 1 on #193) ----------------------------------

@test "blocks a long launch inside a command substitution" {
    local d='$'
    _check "x=${d}(just test unit)"
    assert_failure 2
}

@test "blocks a long launch run through bash -c" {
    _check "bash -c 'just test unit'"
    assert_failure 2
}

@test "allows a timeout(1) that wraps bash -c" {
    _check "timeout 600 bash -c 'cd /r && just test unit'"
    assert_success
}

# --- compound commands (codex round 2 on #193) ---------------------------------

@test "blocks a long launch inside a subshell, a group or an if body" {
    _check "(just test unit)"
    assert_failure 2
    _check "{ just test unit; }"
    assert_failure 2
    _check "if true; then just test unit; fi"
    assert_failure 2
}

@test "allows a timeout(1) launch inside a subshell" {
    _check "(cd /r && timeout 600 just test unit)"
    assert_success
}

@test "blocks real 541 foreground polling for every agent even with a tool timeout" {
    local cmd
    for cmd in \
        'tail --pid=2070005 -n 0 -f .agents/state/541-review-r1-changed-direct.log' \
        'tail -F .agents/state/541-review-r1-changed-direct.log' \
        'watch gh pr checks 541 -R ycpss91255/worktool' \
        'sleep 60' \
        'while kill -0 2070005; do sleep 1; done' \
        'until test -f result; do sleep 1; done'; do
        _check "$cmd" null 600000
        assert_failure 2
        assert_output --partial 'job.sh wait'
    done
}

@test "pr-loop rejects gates and any wait while standalone acceptance remains allowed" {
    local cmd
    local WORKTOOL_AGENT_ROLE=pr-loop
    export WORKTOOL_AGENT_ROLE
    for cmd in 'just test changed' 'just test' 'just test unit' 'just box assemble' 'just box bench' '.agents/script/job.sh wait gates' 'just dev job wait gates' 'just dev job start gates -- just test changed' 'sleep 1' 'timeout 1800 gh pr checks 541 -R ycpss91255/worktool --watch'; do
        _check "$cmd" true 600000
        assert_failure 2
    done
    for cmd in 'just test lint' 'just test unit test/unit/script/job_spec.bats' 'just box assemble --dry-run' 'just dev job start lint -- just test lint' 'just dev job status gates'; do
        _check "$cmd" null 600000
        assert_success
    done
    unset WORKTOOL_AGENT_ROLE
    for cmd in 'just test' 'just test unit' '.agents/script/job.sh wait gates' 'just dev job wait gates' 'sleep 1' 'timeout 1800 gh pr checks 541 -R ycpss91255/worktool --watch'; do
        _check "$cmd" null 600000
        assert_success
    done
    _check 'tail --pid=2070005 -n 0 -f .agents/state/541-review-r1-changed-direct.log' true
    assert_success
    _check "echo 'while true; do sleep 60; done'"
    assert_success
}

@test "fractional short retry sleeps remain allowed while cumulative long sleeps are blocked" {
    _check 'sleep 0.1'
    assert_success
    _check 'sleep 1.5s 1'
    assert_success
    _check 'sleep 5 5' null 600000
    assert_failure 2
}

@test "job start detaches standalone gates but pr-loop rejects forbidden payloads" {
    _check 'just dev job start gate -- just test changed'
    assert_success
    local WORKTOOL_AGENT_ROLE=pr-loop
    export WORKTOOL_AGENT_ROLE
    local launcher payload
    for launcher in 'just dev job' '.agents/script/job.sh' 'bash .agents/script/job.sh'; do
        for payload in 'just test changed' 'just test unit' 'just test accept-all' \
            'just box assemble' 'just dev job wait gate' 'sleep 1' \
            'timeout 1800 just test changed' 'just dev job start nested -- just test changed'; do
            _check "$launcher start gate -- $payload" true 600000
            assert_failure 2
            assert_output --partial 'pr-loop: delegate'
        done
        _check "$launcher start slice -- just test unit test/unit/script/job_spec.bats"
        assert_success
    done
    unset WORKTOOL_AGENT_ROLE
    _check '.agents/script/job.sh start gate -- just test changed'
    assert_success
}

@test "pr-loop delegates shell wait and single blocking gh run watches even when bounded" {
    local WORKTOOL_AGENT_ROLE=pr-loop
    export WORKTOOL_AGENT_ROLE
    _check 'wait 2070005' null 600000
    assert_failure 2
    _check 'timeout 1800 gh run watch 541 -R ycpss91255/worktool' null 600000
    assert_failure 2
    unset WORKTOOL_AGENT_ROLE
    _check 'timeout 1800 gh run watch 541 -R ycpss91255/worktool' null 600000
    assert_success
}

@test "role checks wrapped gates in direct commands and job payloads (#552)" {
    local WORKTOOL_AGENT_ROLE=pr-loop
    export WORKTOOL_AGENT_ROLE
    local cmd wrapper
    for cmd in 'just test changed' 'script/test/test.sh changed'; do
        for wrapper in "$cmd" "env A=1 $cmd" "bash -c '$cmd'" "sh -c 'true; $cmd'"; do
            _check "$wrapper" null 600000
            assert_failure 2
            _check "just dev job start g -- $wrapper" null 600000
            assert_failure 2
        done
    done
    for cmd in "just dev job start g -- bash -c 'just test lint'" \
        "just dev job start g -- env A=1 just test unit test/unit/workflow_spec.bats"; do
        _check "$cmd" null 600000
        assert_success
    done
    unset WORKTOOL_AGENT_ROLE
    _check "just dev job start g -- bash -c 'just test changed'" null 600000
    assert_success
}

@test "shell wait is allowed without the pr-loop role (#552)" {
    local WORKTOOL_AGENT_ROLE=''
    export WORKTOOL_AGENT_ROLE
    _check 'a & b & wait'
    assert_success
    WORKTOOL_AGENT_ROLE=pr-loop
    _check 'a & b & wait' null 600000
    assert_failure 2
}

@test "role script selectors allow lint and slice specs but reject changed and whole tiers (#552)" {
    local WORKTOOL_AGENT_ROLE=pr-loop
    export WORKTOOL_AGENT_ROLE
    local args cmd
    for args in '--lint' '--unit test/unit/workflow_spec.bats' '--help'; do
        for cmd in "script/test/test.sh $args" "just dev job start g -- env A=1 script/test/test.sh $args"; do
            _check "$cmd" null 600000
            assert_success
        done
    done
    for args in '--changed' '--unit' '--lint --unit' '--lint --changed' ''; do
        _check "script/test/test.sh $args" null 600000
        assert_failure 2
    done
}

@test "role rejects script builds and guard gates combined with lint (#552)" {
    local WORKTOOL_AGENT_ROLE=pr-loop
    export WORKTOOL_AGENT_ROLE
    local gate
    for gate in --build --guards; do
        _check "script/test/test.sh --lint $gate" null 600000
        assert_failure 2
        _check "just dev job start g -- bash -c 'script/test/test.sh --lint $gate'" null 600000
        assert_failure 2
    done
}
