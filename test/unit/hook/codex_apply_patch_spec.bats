#!/usr/bin/env bats
# test/unit/hook/codex_apply_patch_spec.bats - Codex apply_patch adapter.
#
# The adapter receives Codex's PreToolUse apply_patch JSON on stdin and
# delegates each affected file to the existing Claude Edit/Write hooks.

load "${BATS_TEST_DIRNAME}/../../helper/common"
load "${BATS_TEST_DIRNAME}/../../helper/hook"

setup() {
    TRANSCRIPT="${BATS_TEST_TMPDIR}/transcript.jsonl"
    printf '%s\n' '{"type":"user","message":{"role":"user","content":"make the change"}}' >"${TRANSCRIPT}"
}

_payload() {
    jq -n --arg tp "${TRANSCRIPT}" --arg command "$1" '{
        session_id:"s", turn_id:"t", transcript_path:$tp, cwd:"<dir>",
        hook_event_name:"PreToolUse", model:"m",
        permission_mode:"bypassPermissions", tool_name:"apply_patch",
        tool_input:{command:$command}, tool_use_id:"patch-1"
    }'
}

@test "an Add File introducing an unapproved ShellCheck disable is denied by the existing policy" {
    local _patch
    _patch="$(printf '*** Begin Patch\n*** Add File: script/new.sh\n+#!/usr/bin/env bash\n+%s\n*** End Patch' "$(disable_line SC1091)")"

    run_hook codex_apply_patch "$(_payload "${_patch}")"

    assert_failure 2
    assert_output --partial 'SC1091'
}

@test "an Update File introducing an unapproved ShellCheck disable is denied by the existing policy" {
    local _target _patch
    _target="${BATS_TEST_TMPDIR}/existing.sh"
    printf '#!/usr/bin/env bash\necho old\n' >"${_target}"
    _patch="$(printf '%s\n' \
        '*** Begin Patch' \
        "*** Update File: ${_target}" \
        '@@' \
        ' echo old' \
        "+$(disable_line SC2317)" \
        '*** End Patch')"

    run_hook codex_apply_patch "$(_payload "${_patch}")"

    assert_failure 2
    assert_output --partial 'SC2317'
}

@test "non-denying output for one file does not skip a later file denial" {
    local _repo _patch
    _repo="${BATS_TEST_TMPDIR}/adapter-repo"
    mkdir -p "${_repo}/.agents/hook/lib" "${_repo}/.claude"
    cp "${HOOK_DIR}/codex_apply_patch.sh" "${_repo}/.agents/hook/"
    cp "${HOOK_DIR}/lib/hook_bootstrap.sh" "${_repo}/.agents/hook/lib/"
    cat >"${_repo}/.agents/hook/check.sh" <<'HOOK'
#!/usr/bin/env bash
case "$(jq -r '.tool_input.file_path')" in
    first.sh)
        jq -n '{hookSpecificOutput:{additionalContext:"checked first file"}}'
        ;;
    second.sh)
        jq -n '{hookSpecificOutput:{permissionDecision:"deny",permissionDecisionReason:"SC1091 is not approved"}}'
        ;;
esac
HOOK
    chmod +x "${_repo}/.agents/hook/"*.sh
    cat >"${_repo}/.claude/settings.json" <<'JSON'
{"hooks":{"PreToolUse":[{"matcher":"Edit|Write|MultiEdit","hooks":[{"type":"command","command":"${CLAUDE_PROJECT_DIR}/.claude/hook/check.sh"}]}]}}
JSON
    _patch="$(printf '%s\n' \
        '*** Begin Patch' \
        '*** Add File: first.sh' \
        '+echo first' \
        '*** Add File: second.sh' \
        "+$(disable_line SC1091)" \
        '*** End Patch')"

    run bash -c 'printf "%s" "$1" | "$2"' _ \
        "$(_payload "${_patch}")" "${_repo}/.agents/hook/codex_apply_patch.sh"

    assert_failure 2
    assert_output --partial 'SC1091'
}

@test "one patch delegates move, delete, and add as per-file Claude payloads" {
    local _repo _log _patch
    _repo="${BATS_TEST_TMPDIR}/adapter-repo"
    _log="${BATS_TEST_TMPDIR}/hook.log"
    mkdir -p "${_repo}/.agents/hook/lib" "${_repo}/.claude"
    cp "${HOOK_DIR}/codex_apply_patch.sh" "${_repo}/.agents/hook/"
    cp "${HOOK_DIR}/lib/hook_bootstrap.sh" "${_repo}/.agents/hook/lib/"
    cat >"${_repo}/.agents/hook/capture.sh" <<'HOOK'
#!/usr/bin/env bash
jq -c '{tool_name, tool_input}' >>"${CODEX_APPLY_PATCH_HOOK_LOG}"
HOOK
    chmod +x "${_repo}/.agents/hook/"*.sh
    cat >"${_repo}/.claude/settings.json" <<'JSON'
{"hooks":{"PreToolUse":[{"matcher":"Edit|Write|MultiEdit","hooks":[{"type":"command","command":"${CLAUDE_PROJECT_DIR}/.claude/hook/capture.sh"}]}]}}
JSON
    _patch="$(printf '%s\n' \
        '*** Begin Patch' \
        '*** Update File: old.sh' \
        '*** Move to: moved.sh' \
        '@@' \
        '+echo moved' \
        '*** Delete File: gone.sh' \
        '*** Add File: fresh.sh' \
        '+echo fresh' \
        '*** End Patch')"

    run bash -c 'printf "%s" "$1" | CODEX_APPLY_PATCH_HOOK_LOG="$2" "$3"' _ \
        "$(_payload "${_patch}")" "${_log}" "${_repo}/.agents/hook/codex_apply_patch.sh"

    assert_success
    assert_output ''
    run jq -s -c '.' "${_log}"
    assert_output '[{"tool_name":"Edit","tool_input":{"file_path":"old.sh","new_string":""}},{"tool_name":"Write","tool_input":{"file_path":"moved.sh","content":"echo moved\n"}},{"tool_name":"Edit","tool_input":{"file_path":"gone.sh","new_string":""}},{"tool_name":"Write","tool_input":{"file_path":"fresh.sh","content":"echo fresh\n"}}]'
}

@test "an apply_patch into a main checkout is blocked by its Edit hook" {
    local _repo _patch _payload
    _repo="${BATS_TEST_TMPDIR}/main-repo"
    mkdir -p "${_repo}/.agents/hook/lib" "${_repo}/.claude"
    git -C "${_repo}" init -q
    cp "${HOOK_DIR}/codex_apply_patch.sh" "${HOOK_DIR}/enforce_main_checkout_readonly.sh" \
        "${_repo}/.agents/hook/"
    cp "${HOOK_DIR}/lib/hook_bootstrap.sh" "${HOOK_DIR}/lib/subcommand.sh" \
        "${_repo}/.agents/hook/lib/"
    chmod +x "${_repo}/.agents/hook/"*.sh
    printf '%s\n' "{\"hooks\":{\"PreToolUse\":[{\"matcher\":\"Edit|Write|MultiEdit|NotebookEdit\",\"hooks\":[{\"type\":\"command\",\"command\":\"\${CLAUDE_PROJECT_DIR}/.claude/hook/enforce_main_checkout_readonly.sh\"}]}]}}" \
        >"${_repo}/.claude/settings.json"
    _patch="$(printf '%s\n' '*** Begin Patch' '*** Add File: blocked.txt' '+blocked' '*** End Patch')"
    _payload="$(jq -n --arg command "${_patch}" --arg cwd "${_repo}" '{
        cwd:$cwd, tool_name:"apply_patch", tool_input:{command:$command}
    }')"

    run bash -c 'cd "$1" && printf "%s" "$2" | "$3"' _ \
        "${_repo}" "${_payload}" "${_repo}/.agents/hook/codex_apply_patch.sh"

    assert_failure 2
    assert_output --partial 'main checkout'
}

@test "a Codex apply_patch without agent_id can edit the sibling worktree directory" {
    local _repo _work _patch _payload
    _repo="${BATS_TEST_TMPDIR}/adapter/src"
    _work="${BATS_TEST_TMPDIR}/adapter/.worktree/mainhook416"
    mkdir -p "${_repo}/.agents/hook/lib" "${_repo}/.claude" "${_work}"
    git -C "${_repo}" init -q
    cp "${HOOK_DIR}/codex_apply_patch.sh" \
        "${HOOK_DIR}/enforce_main_session_coordinates_only.sh" \
        "${HOOK_DIR}/enforce_main_checkout_readonly.sh" \
        "${HOOK_DIR}/enforce_shellcheck_disable_approval.sh" "${_repo}/.agents/hook/"
    cp "${HOOK_DIR}/lib/hook_bootstrap.sh" "${HOOK_DIR}/lib/subcommand.sh" \
        "${_repo}/.agents/hook/lib/"
    cp "${REPO_ROOT}/.claude/settings.json" "${_repo}/.claude/"
    _patch="$(printf '%s\n' '*** Begin Patch' \
        "*** Update File: ${_work}/README.md" '@@' '-old' '+new' '*** End Patch')"
    _payload="$(printf '%s' "$(_payload "${_patch}")" | jq --arg cwd "${_work}" '.cwd = $cwd')"

    run bash -c 'printf "%s" "$1" | "$2"' _ \
        "${_payload}" "${_repo}/.agents/hook/codex_apply_patch.sh"

    assert_success
    assert_output ''
}
