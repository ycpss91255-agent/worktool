#!/usr/bin/env bats

load "${BATS_TEST_DIRNAME}/../helper/common"
load "${BATS_TEST_DIRNAME}/../helper/realbox_window"

bats_require_minimum_version 1.5.0

setup() {
    _prepare_realbox_tools
}

_prepare_52_doc_tools() {
    _auto_window_tools
    cp "${STUBS}/just" "${STATE}/just"
    export DOC_ENTER="${REPO_ROOT}/script/box/enter.sh"
    export FAKE_JUST_BOX_SCRIPT_DIR="${REPO_ROOT}/script/box"
    cat >"${STUBS}/just" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
if [[ "${2:-}" == enter ]]; then exec "${DOC_ENTER}" "${@:3}"; fi
exec "${FAKE_STATE_DIR}/just" "$@"
STUB
    cp "${STUBS}/docker" "${STATE}/docker"
    cat >"${STUBS}/docker" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
case "$1" in
    inspect)
        # enter.sh asks State.Running while the log follower may still be
        # catching up; answer it as a running box, not the StartedAt value.
        if [[ "$*" == *'.State.Running'* ]]; then printf 'true\n'
        else printf '0001-01-01T00:00:00Z\n'; fi ;;
    start) mkdir -p "${XDG_CACHE_HOME%/cache}/box-home/.config/herdr" ;;
    logs) printf 'container_setup_done\n' ;;
    *) exec "${FAKE_STATE_DIR}/docker" "$@" ;;
esac
STUB
}

_52_doc_stream() {
    awk -v stream="$2" '
        /^  - \[ \] 5\.2 開終端/ {section=1}
        /^  - \[ \] 5\.3 / {section=0}
        section && $0 == "      ````text " stream {block=1; next}
        block && /^      ````$/ {exit}
        block {sub(/^      /, ""); print}' "$1"
}

_normalize_52_doc() {
    sed -E 's@[a-f0-9]{64}@<sha>@g;
        s@/(tmp|source)/[^ '"'"']+@<path>@g;
        s/after [0-9]+s/after <elapsed>/g;
        s/pid=[0-9]+/pid=<pid>/g;
        s/mnt:\[[0-9]+\]/mnt:[<ns>]/g'
}

_normalize_52_doc_stderr() {
    _normalize_52_doc
}

_assert_52_doc() {
    local output="" stderr=""
    run --separate-stderr "${REALBOX}" --allow-real-box 5.2 </dev/null
    if ! assert_success; then printf '%s\n' "${stderr}"; return 1; fi
    DOC_52_OUTPUT="${output}" DOC_52_STDERR="${stderr}"
    _compare_52_doc "$1" "${output}" "${stderr}"
}

_compare_52_doc() {
    local expected section output="$2" stderr="$3"
    section="$(sed -n '/^  - \[ \] 5\.2 開終端/,/^  - \[ \] 5\.3 /p' "$1")"
    [[ "${section}" == *'box-state before-cleanup: home=1 herdr=1'* ]] || return 1
    expected="$(_52_doc_stream "$1" stdout)"
    assert_equal "$(printf '%s\n' "${output}" | _normalize_52_doc)" \
        "$(printf '%s\n' "${expected}" | _normalize_52_doc)" || return 1
    expected="$(_52_doc_stream "$1" stderr)"
    assert_equal "$(printf '%s\n' "${stderr}" | _normalize_52_doc_stderr)" \
        "$(printf '%s\n' "${expected}" | _normalize_52_doc_stderr)"
}

@test "#691: acceptance 5.2 compares first-start stdout and stderr bidirectionally" {
    _prepare_52_doc_tools
    local doc="${REPO_ROOT}/doc/acceptance.md" mutant="${BATS_TEST_TMPDIR}/mutant.md"
    _assert_52_doc "${doc}"
    run printf '%s\n' "${DOC_52_OUTPUT}"
    assert_output --partial 'doc/m3-human-review.md'
    assert_output --partial '手動進盒與 Ghostty 新視窗'
    assert_output --partial '在本次 checkout 內的 host herdr pane'
    assert_output --partial "確認 \`HERDR_SOCKET_PATH\` 指向盒 HOME 下的 \`.config/herdr/herdr.sock\`"
    sed '/^      phase=first-start$/d' "${doc}" >"${mutant}"
    run _compare_52_doc "${mutant}" "${DOC_52_OUTPUT}" "${DOC_52_STDERR}"
    assert_failure
    sed '/^      backup-covers=5\/5$/d' "${doc}" >"${mutant}"
    run _compare_52_doc "${mutant}" "${DOC_52_OUTPUT}" "${DOC_52_STDERR}"
    assert_failure
    sed '/^      ````text stderr$/a\      unexpected=1' "${doc}" >"${mutant}"
    run _compare_52_doc "${mutant}" "${DOC_52_OUTPUT}" "${DOC_52_STDERR}"
    assert_failure
    sed '/^      ````text stdout$/a\      unexpected=1' "${doc}" >"${mutant}"
    run _compare_52_doc "${mutant}" "${DOC_52_OUTPUT}" "${DOC_52_STDERR}"
    assert_failure
    sed 's/box-state before-cleanup: home=1 herdr=1/box-state before-cleanup: home=1 herdr=0/g' "${doc}" >"${mutant}"
    run _compare_52_doc "${mutant}" "${DOC_52_OUTPUT}" "${DOC_52_STDERR}"
    assert_failure
    run _compare_52_doc "${doc}" "${DOC_52_OUTPUT}"$'\nunexpected=1' "${DOC_52_STDERR}"
    assert_failure
    run _compare_52_doc "${doc}" "${DOC_52_OUTPUT}" "${DOC_52_STDERR}"$'\n[INFO] wrote: unexpected'
    assert_failure
    run _compare_52_doc "${doc}" "${DOC_52_OUTPUT}" "${DOC_52_STDERR/phase=first-start/}"
    assert_failure
}

@test "realbox acceptance links to the VM remote herdr evidence procedure" {
    run sed -n '/^  - \[ \] 5\.2 開終端/,/^  - \[ \] 5\.3 /p' "${REPO_ROOT}/doc/acceptance.md"
    assert_output --partial 'm3-human-review.md#vm-遠端實機證據'
}

@test "VM remote evidence checks the box socket before adding a machine" {
    local step
    step="$(sed -n '/^3\. /p' "${REPO_ROOT}/doc/m3-human-review.md")"
    run grep -E 'HERDR_SOCKET_PATH.*\.config/herdr/herdr\.sock.*herdr machine add ' <<<"${step}"
    assert_success
}

@test "#1216: human review explains where each 5.2 entry stops and how to retry" {
    local entry expected_state guidance
    while IFS='|' read -r entry expected_state guidance; do
        run grep -F -- "- \`${entry}\` " "${REPO_ROOT}/doc/m3-human-review.md"
        assert_output --partial '回 3'
        assert_output --partial "${expected_state}"
        assert_output --partial "${guidance}"
    done <<'CASES'
5.2|備份、建盒及改設定前|依 `cleanup-rc` 判斷
5.2.1|只建立備份|補齊工具後重跑 5.2.1
5.2.2|新盒、已套用的設定及備份均保留|先跑 5.2.3 完成還原，再從 5.2.1 重來
5.2.3|磁碟設定已還原、本輪盒子已清理、備份保留|排除原因後重跑 5.2.3
CASES
}

@test "#1216: human review ties recovery to apply and restore evidence" {
    local doc="${REPO_ROOT}/doc/m3-human-review.md"
    run grep -F -- "- \`5.2.2\` " "${doc}"
    assert_output --regexp '此時若回 3.*先跑 5[.]2[.]3.*再從 5[.]2[.]1'

    run grep -F -- "- \`5.2.3\` " "${doc}"
    assert_output --partial 'restore-files-ok=1'
    assert_output --partial 'restore-window-ok=0'
    assert_output --partial 'cleanup-rc=3'

    run grep -F -- "- \`5.2\` " "${doc}"
    assert_output --partial 'cleanup-rc=0'
    assert_output --partial 'cleanup-rc=3'
}

@test "#1216: acceptance 5.2 states what exit 3 means" {
    run sed -n '/^  - \[ \] 5\.2 開終端/,/^  - \[ \] 5\.3 /p' "${REPO_ROOT}/doc/acceptance.md"
    if [[ "${output}" != *'exit 3 代表未判定，不算通過或產品失敗。'* ]]; then
        printf '%s\n' '5.2 must state that exit 3 is neither a pass nor a product failure.'
        return 1
    fi
}

@test "#1273: acceptance and human review explain recovery after failed assemble" {
    local doc
    for doc in acceptance.md m3-human-review.md; do
        run grep -E '5[.]2[.]2.*assemble 失敗.*先跑 5[.]2[.]3.*再從 5[.]2[.]1 重來.*已確認的盒子 ID.*人工確認' \
            "${REPO_ROOT}/doc/${doc}"
        assert_success
    done
}

@test "#1275: acceptance lists sleep among 5.2.3 disk restore prerequisites" {
    run grep -F '5.2.3 磁碟還原前置檢查要求' "${REPO_ROOT}/doc/acceptance.md"
    assert_success
    assert_output --regexp "要求 \`[^\`]* sleep[ \`]"
}

@test "#1275: human review lists sleep among 5.2.3 disk restore prerequisites" {
    run grep -F '磁碟還原前置檢查要求' "${REPO_ROOT}/doc/m3-human-review.md"
    assert_success
    assert_output --regexp "要求 \`[^\`]* sleep[ \`]"
}

@test "#1275: realbox help lists sleep among 5.2.3 disk restore prerequisites" {
    run "${REALBOX}" --help
    assert_success
    run sed -n '/^  - Disk restore:/,/plus mktemp/p' <<<"${output}"
    assert_success
    assert_output --partial 'Disk restore:'
    assert_output --regexp '[[:space:]]sleep([[:space:],]|$)'
}
