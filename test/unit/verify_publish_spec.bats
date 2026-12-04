#!/usr/bin/env bats
# shellcheck source-path=SCRIPTDIR  # resolve `source=` relative to this file's dir
# test/unit/verify_publish_spec.bats - script/verify/publish.sh (issue #1102)
#
# `just test publish <record>` runs on the DEVELOPMENT machine: it posts a
# record written by a realbox item to the acceptance issue, re-reads that
# comment by id and compares it with the record byte for byte. Anything that
# does not match, and any gh failure, fails closed (non-zero).

load "${BATS_TEST_DIRNAME}/../helper/common"
bats_require_minimum_version 1.5.0

SHA=0123456789abcdef0123456789abcdef01234567
RID=m3-51-20261201T010203Z-4242

setup() {
    PUBLISH="${REPO_ROOT}/script/verify/publish.sh"
    BIN="${BATS_TEST_TMPDIR}/bin"
    FAKE_GH_STATE="${BATS_TEST_TMPDIR}/gh"
    export FAKE_GH_STATE
    mkdir -p "${BIN}" "${FAKE_GH_STATE}"
    cat >"${BIN}/gh" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$*" >>"${FAKE_GH_STATE}/calls"
if [[ "$1 $2" == 'issue comment' ]]; then
    [[ "${FAKE_GH_COMMENT_RC:-0}" -eq 0 ]] || exit "${FAKE_GH_COMMENT_RC}"
    cp -- "$7" "${FAKE_GH_STATE}/posted"
    printf '%s\n' "${FAKE_GH_URL:-https://github.com/ycpss91255/worktool/issues/$3#issuecomment-9001}"
elif [[ "$1" == api ]]; then
    [[ "${FAKE_GH_API_RC:-0}" -eq 0 ]] || exit "${FAKE_GH_API_RC}"
    case "${FAKE_GH_READBACK_FAILURE:-}" in
        issue) exit 0 ;;
        save) mkdir -- "$(dirname "$(readlink "/proc/$$/fd/1")")/read.md" ;;
    esac
    sed -e "${FAKE_GH_TAMPER:-}" "${FAKE_GH_STATE}/posted" >"${FAKE_GH_STATE}/read"
    # GitHub stores a comment body without its trailing newlines.
    if [[ "${FAKE_GH_TRIM:-0}" -eq 1 ]]; then
        printf '%s' "$(<"${FAKE_GH_STATE}/read")" >"${FAKE_GH_STATE}/read.trim"
        mv -- "${FAKE_GH_STATE}/read.trim" "${FAKE_GH_STATE}/read"
    fi
    if [[ "$*" == *'--jq .issue_url, .body'* ]]; then
        # gh's built-in jq: a string result is printed raw, one result per line.
        printf '%s\n' "${FAKE_GH_ISSUE_URL:-https://api.github.com/repos/ycpss91255/worktool/issues/22}"
        cat -- "${FAKE_GH_STATE}/read"
        printf '\n'
        exit 0
    fi
    jq -n --rawfile body "${FAKE_GH_STATE}/read" --arg url "${FAKE_GH_ISSUE_URL:-https://api.github.com/repos/ycpss91255/worktool/issues/22}" \
        '{issue_url: $url, body: $body}'
else
    exit 1
fi
STUB
    chmod +x "${BIN}/gh"
    cat >"${BIN}/cat" <<'STUB'
#!/usr/bin/env bash
if [[ "$#" -eq 0 && "${FAKE_GH_READBACK_FAILURE:-}" == body ]]; then
    exit 1
fi
exec /bin/cat "$@"
STUB
    chmod +x "${BIN}/cat"
    PATH="${BIN}:${PATH}"
    # shellcheck source=../../lib/guard.sh
    source "${LIB_DIR}/guard.sh"
    # shellcheck source=../../lib/realbox_record.sh
    source "${LIB_DIR}/realbox_record.sh"
    printf '%s\n' 'enter: min=1.0 median=2.0 max=3.0 ms' 'shell: min=1.0 median=2.0 max=3.0 ms' \
        'inbox: min=1.0 median=2.0 max=3.0 ms' >"${BATS_TEST_TMPDIR}/payload"
    REC="$(realbox_record_write "${BATS_TEST_TMPDIR}/rec" 5.1 'M3 5.1 real-machine bench' '' "${RID}" "${SHA}" \
        'Linux x86_64' "${BATS_TEST_TMPDIR}/payload")"
}

@test "#1102: publish posts the record and verifies the read-back byte for byte" {
    run --separate-stderr "${PUBLISH}" "${REC}"
    assert_success
    assert_line "publish: posted=1 comment=9001 item=5.1 run=${RID} head=${SHA}"
    run cmp -- "${REC}" "${FAKE_GH_STATE}/posted"
    assert_success
    run cat "${FAKE_GH_STATE}/calls"
    assert_line --index 0 "issue comment 22 --repo ycpss91255/worktool --body-file ${REC}"
    assert_line --index 1 'api repos/ycpss91255/worktool/issues/comments/9001 --jq .issue_url, .body'
}

@test "#1102: publish succeeds when GitHub trims the trailing newline of the stored body" {
    FAKE_GH_TRIM=1 run --separate-stderr "${PUBLISH}" "${REC}"
    assert_success
    assert_line "publish: posted=1 comment=9001 item=5.1 run=${RID} head=${SHA}"
}

@test "#1102: --repo and --issue choose the target" {
    FAKE_GH_ISSUE_URL=https://api.github.com/repos/o/r/issues/7 \
        run --separate-stderr "${PUBLISH}" --repo o/r --issue 7 "${REC}"
    assert_success
    run cat "${FAKE_GH_STATE}/calls"
    assert_line --index 0 "issue comment 7 --repo o/r --body-file ${REC}"
}

@test "#1102: --comment-tag prefixes the posted first line and the read-back is checked against it" {
    run --separate-stderr "${PUBLISH}" --comment-tag '[claude]' "${REC}"
    assert_success
    run head -n 1 "${FAKE_GH_STATE}/posted"
    assert_output "[claude] M3 5.1 real-machine bench (Linux x86_64, run ${RID}, head ${SHA})"
    # Only the first line differs from the record.
    run diff <(sed '1d' "${REC}") <(sed '1d' "${FAKE_GH_STATE}/posted")
    assert_success
}

@test "#1102: a record already tagged with another tag is refused before gh" {
    local tagged
    tagged="$(realbox_record_write "${BATS_TEST_TMPDIR}/rec2" 5.1 t '[codex]' "${RID}" "${SHA}" h "${BATS_TEST_TMPDIR}/payload")"
    run --separate-stderr "${PUBLISH}" --comment-tag '[claude]' "${tagged}"
    assert_failure 1
    [ ! -e "${FAKE_GH_STATE}/calls" ]
}

@test "#1102: a record whose checksum no longer matches is refused before any gh call" {
    sed -i 's|median=2.0 max=3.0 ms|median=1.5 max=3.0 ms|' "${REC}"
    run --separate-stderr "${PUBLISH}" "${REC}"
    assert_failure 1
    [[ "${stderr:?}" == *'checksum mismatch'* ]]
    [ ! -e "${FAKE_GH_STATE}/calls" ]
}

@test "#1102: a read-back that differs from the record fails (SHA, run id, measured line, extra text)" {
    local tamper
    for tamper in "s|${SHA}|fedcba9876543210fedcba9876543210fedcba98|" \
        "s|${RID}|m3-51-20261201T010203Z-1|" 's|median=2.0 max=3.0|median=9.0 max=3.0|' "\$a\\extra"; do
        rm -f "${FAKE_GH_STATE}/calls"
        FAKE_GH_TAMPER="${tamper}" run --separate-stderr "${PUBLISH}" "${REC}"
        assert_failure 1
        assert_line "publish: posted=0 comment=9001 item=5.1 run=${RID} head=${SHA}"
        refute_line --partial 'posted=1'
    done
}

@test "#1102: a comment on another issue fails even when the body is identical" {
    FAKE_GH_ISSUE_URL=https://api.github.com/repos/ycpss91255/worktool/issues/23 \
        run --separate-stderr "${PUBLISH}" "${REC}"
    assert_failure 1
    assert_line --partial 'posted=0'
}

@test "#1102: gh failing to post or to read back fails closed" {
    FAKE_GH_COMMENT_RC=1 run --separate-stderr "${PUBLISH}" "${REC}"
    assert_failure 1
    [[ "${stderr:?}" == *'gh issue comment failed'* ]]
    refute_output --partial 'posted=1'
    FAKE_GH_API_RC=1 run --separate-stderr "${PUBLISH}" "${REC}"
    assert_failure 1
    [[ "${stderr:?}" == *'re-reading comment 9001 failed'* ]]
    [[ "${stderr}" == *'check the published comment at https://github.com/ycpss91255/worktool/issues/22#issuecomment-9001 before retrying'* ]]
    refute_output --partial 'posted=1'
    FAKE_GH_URL=https://github.com/ycpss91255/worktool/issues/22 run --separate-stderr "${PUBLISH}" "${REC}"
    assert_failure 1
    [[ "${stderr:?}" == *'cannot parse a comment id'* ]]
    [[ "${stderr}" == *'https://github.com/ycpss91255/worktool/issues/22'*'before retrying'* ]]
}

_assert_local_readback_failure() {
    local url='https://github.example/o/r/issues/7#issuecomment-9001'
    FAKE_GH_URL="${url}" FAKE_GH_READBACK_FAILURE="$1" run --separate-stderr "${PUBLISH}" --repo o/r --issue 7 "${REC}"
    assert_failure 1
    [[ "${stderr:?}" == *"$2"* ]]
    refute_output --partial 'posted=1'
    [[ "${stderr}" == *"check the published comment at ${url} before retrying"* ]]
}

@test "#1242: an unreadable issue line identifies the published comment before retrying" {
    _assert_local_readback_failure issue 'reading the issue of comment 9001 failed'
}

@test "#1242: an unreadable body identifies the published comment before retrying" {
    _assert_local_readback_failure body 'reading the body of comment 9001 failed'
}

@test "#1242: an unsavable body identifies the published comment before retrying" {
    _assert_local_readback_failure save 'saving the body of comment 9001 failed'
}

@test "#1102: usage errors exit 2 without calling gh; --help exits 0" {
    run --separate-stderr "${PUBLISH}"
    assert_failure 2
    run --separate-stderr "${PUBLISH}" --bogus "${REC}"
    assert_failure 2
    [[ "${stderr:?}" == "publish.sh: unknown option '--bogus' (see --help)" ]]
    run --separate-stderr "${PUBLISH}" --comment-tag claude "${REC}"
    assert_failure 2
    run --separate-stderr "${PUBLISH}" "${REC}" "${REC}"
    assert_failure 2
    run --separate-stderr "${PUBLISH}" "${BATS_TEST_TMPDIR}/missing"
    assert_failure 1
    [ ! -e "${FAKE_GH_STATE}/calls" ]
    run --separate-stderr "${PUBLISH}" --help
    assert_success
}

@test "#1102: a missing gh is unavailable (exit 3)" {
    local p="${BATS_TEST_TMPDIR}/nogh" t
    mkdir -p "${p}"
    for t in bash dirname sha256sum cmp mktemp timeout rm cat mkdir mv sed; do
        ln -s "$(command -v "${t}")" "${p}/${t}"
    done
    run --separate-stderr env PATH="${p}" "${PUBLISH}" "${REC}"
    assert_failure 3
    [[ "${stderr:?}" == *'gh not found on PATH'* ]]
}

# ADR-0011: the development machine has docker, just, gh and git only. The
# fake gh below emulates `--jq` itself, so no jq exists anywhere on this PATH.
_path_without_jq() {
    local p="${BATS_TEST_TMPDIR}/nojq" t
    mkdir -p "${p}"
    for t in bash dirname sha256sum cmp mktemp timeout rm cat mkdir mv sed cp head tr date; do
        ln -sf "$(command -v "${t}")" "${p}/${t}"
    done
    ln -sf "${BIN}/gh" "${p}/gh"
    printf '%s' "${p}"
}

@test "#1122: publish succeeds with no jq on PATH (gh --jq supplies issue_url and body)" {
    local p
    p="$(_path_without_jq)"
    [ ! -e "${p}/jq" ]
    run --separate-stderr env PATH="${p}" "${PUBLISH}" "${REC}"
    assert_success
    assert_line "publish: posted=1 comment=9001 item=5.1 run=${RID} head=${SHA}"
    run cmp -- "${REC}" "${FAKE_GH_STATE}/posted"
    assert_success
}

@test "#1122: with no jq on PATH a trimmed body still succeeds and a differing read-back fails" {
    local p
    p="$(_path_without_jq)"
    FAKE_GH_TRIM=1 run --separate-stderr env PATH="${p}" FAKE_GH_TRIM=1 "${PUBLISH}" "${REC}"
    assert_success
    run --separate-stderr env PATH="${p}" FAKE_GH_TAMPER='s|median=2.0 max=3.0|median=9.0 max=3.0|' "${PUBLISH}" "${REC}"
    assert_failure 1
    assert_line "publish: posted=0 comment=9001 item=5.1 run=${RID} head=${SHA}"
    refute_line --partial 'posted=1'
    run --separate-stderr env PATH="${p}" FAKE_GH_ISSUE_URL=https://api.github.com/repos/ycpss91255/worktool/issues/23 "${PUBLISH}" "${REC}"
    assert_failure 1
    assert_line --partial 'posted=0'
}

@test "#1122: with no jq on PATH a gh failure fails closed" {
    local p
    p="$(_path_without_jq)"
    run --separate-stderr env PATH="${p}" FAKE_GH_COMMENT_RC=1 "${PUBLISH}" "${REC}"
    assert_failure 1
    [[ "${stderr:?}" == *'gh issue comment failed'* ]]
    run --separate-stderr env PATH="${p}" FAKE_GH_API_RC=1 "${PUBLISH}" "${REC}"
    assert_failure 1
    [[ "${stderr:?}" == *'re-reading comment 9001 failed'* ]]
    refute_output --partial 'posted=1'
}

@test "#1122: publish.sh and its record lib never call a host jq (gh --jq excepted)" {
    run grep -nE '(^|[^-[:alnum:]_])jq([^[:alnum:]_]|$)' "${REPO_ROOT}/script/verify/publish.sh" "${REPO_ROOT}/lib/realbox_record.sh"
    assert_failure 1
}
