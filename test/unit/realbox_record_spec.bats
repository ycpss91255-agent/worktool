#!/usr/bin/env bats
# shellcheck source-path=SCRIPTDIR  # resolve `source=` relative to this file's dir
# test/unit/realbox_record_spec.bats - lib/realbox_record.sh (issue #1102)
#
# Contract under test: a realbox item writes ONE self-contained,
# machine-generated record file (run id, full head SHA, item, the raw
# measured lines, tool versions, content checksum) without any GitHub
# access, and realbox_record_check refuses a record whose content no longer
# matches its checksum or whose own fields disagree.

load "${BATS_TEST_DIRNAME}/../helper/common"
bats_require_minimum_version 1.5.0

SHA=0123456789abcdef0123456789abcdef01234567
RID=m3-51-20261201T010203Z-4242

setup() {
    # shellcheck source=../../lib/guard.sh
    source "${LIB_DIR}/guard.sh"
    # shellcheck source=../../lib/realbox_record.sh
    source "${LIB_DIR}/realbox_record.sh"
    BIN="${BATS_TEST_TMPDIR}/bin"
    mkdir -p "${BIN}"
    printf '#!/usr/bin/env bash\nprintf "toolA 1.2.3\\nsecond line\\n"\n' >"${BIN}/toola"
    printf '#!/usr/bin/env bash\nprintf "toolB 9.9\\n"\n' >"${BIN}/toolb"
    chmod +x "${BIN}/toola" "${BIN}/toolb"
    PATH="${BIN}:${PATH}"
    PAYLOAD="${BATS_TEST_TMPDIR}/payload"
    printf '%s\n' 'enter: min=1.0 median=2.0 max=3.0 ms' 'shell: min=1.0 median=2.0 max=3.0 ms' \
        'inbox: min=1.0 median=2.0 max=3.0 ms' >"${PAYLOAD}"
    DIR="${BATS_TEST_TMPDIR}/records"
}

_write() {
    realbox_record_write "${DIR}" 5.1 'M3 5.1 real-machine bench' '' "${RID}" "${SHA}" \
        'Linux x86_64' "${PAYLOAD}" toola toolb
}

@test "#1102: a record is written without gh or any GitHub credential on PATH" {
    # A reachable gh would be a dependency: make any call visible.
    printf '#!/usr/bin/env bash\ntouch "%s/gh-called"\nexit 1\n' "${BATS_TEST_TMPDIR}" >"${BIN}/gh"
    chmod +x "${BIN}/gh"
    run --separate-stderr _write
    assert_success
    assert_output "${DIR}/${RID}.record"
    [ -f "${output}" ]
    [ ! -e "${BATS_TEST_TMPDIR}/gh-called" ]
}

@test "#1102: the record carries run id, full head SHA, item, raw lines and tool versions" {
    run --separate-stderr _write
    assert_success
    local f="${output}"
    run head -n 1 "${f}"
    assert_output "M3 5.1 real-machine bench (Linux x86_64, run ${RID}, head ${SHA})"
    grep -qFx 'item: 5.1' "${f}"
    grep -qFx "run: ${RID}" "${f}"
    grep -qFx "head: ${SHA}" "${f}"
    grep -qFx 'tool: toola toolA 1.2.3' "${f}"
    grep -qFx 'tool: toolb toolB 9.9' "${f}"
    grep -qFx 'enter: min=1.0 median=2.0 max=3.0 ms' "${f}"
    grep -qFx 'inbox: min=1.0 median=2.0 max=3.0 ms' "${f}"
}

@test "#1102: the checksum covers everything after the first line and is correct" {
    run --separate-stderr _write
    assert_success
    local f="${output}" want got
    want="$(sed -e '1d' -e '/^sha256: /,$d' "${f}" | sha256sum)"
    got="$(sed -n 's/^sha256: //p' "${f}")"
    [[ "${want%% *}" == "${got}" ]]
    [[ "${got}" =~ ^[0-9a-f]{64}$ ]]
    run realbox_record_check "${f}"
    assert_success
}

@test "#1102: a comment tag is part of the first line only" {
    run --separate-stderr realbox_record_write "${DIR}" 5.1 'M3 5.1 real-machine bench' '[claude]' \
        "${RID}" "${SHA}" 'Linux x86_64' "${PAYLOAD}" toola
    assert_success
    run head -n 1 "${output}"
    assert_output "[claude] M3 5.1 real-machine bench (Linux x86_64, run ${RID}, head ${SHA})"
    run realbox_record_check "${DIR}/${RID}.record"
    assert_success
}

@test "#1102: a record whose content was edited after writing is refused" {
    run --separate-stderr _write
    assert_success
    local f="${output}" t="${BATS_TEST_TMPDIR}/tampered" from
    for from in 's|median=2.0 max=3.0 ms|median=9.0 max=3.0 ms|' \
        "s|head: ${SHA}|head: fedcba9876543210fedcba9876543210fedcba98|" \
        "s|run: ${RID}|run: m3-51-20261201T010203Z-1|" \
        's|^item: 5.1|item: 5.3|' 's|^tool: toola.*|tool: toola 0.0|' \
        's|^sha256: [0-9a-f]|sha256: z|'; do
        sed -e "${from}" "${f}" >"${t}"
        ! cmp -s "${f}" "${t}" || { echo "case did not change the record: ${from}" >&3; false; }
        run --separate-stderr realbox_record_check "${t}"
        assert_failure 1
        [[ "${stderr:?}" == *'[FAIL]'* ]]
    done
}

@test "#1102: first line that disagrees with the footer is refused even with a matching checksum" {
    run --separate-stderr _write
    assert_success
    local f="${output}" t="${BATS_TEST_TMPDIR}/tampered" edit
    for edit in "1s|head ${SHA}|head fedcba9876543210fedcba9876543210fedcba98|" \
        "1s|run ${RID}|run m3-51-20261201T010203Z-1|"; do
        sed -e "${edit}" "${f}" >"${t}"
        run --separate-stderr realbox_record_check "${t}"
        assert_failure 1
        [[ "${stderr:?}" == *'first line names a different run or head'* ]]
    done
}

@test "#1242: a well-formed header still passes after editing the title or host" {
    run --separate-stderr _write
    assert_success
    local f="${output}" t="${BATS_TEST_TMPDIR}/edited" edit
    for edit in '1s/M3 5.1 real-machine bench/Edited title/' '1s/Linux x86_64/Edited host/'; do
        sed -e "${edit}" "${f}" >"${t}"
        ! cmp -s "${f}" "${t}" || { echo "case did not change the record: ${edit}" >&3; false; }
        run --separate-stderr realbox_record_check "${t}"
        assert_success
    done
}

@test "#1102: a head that is not a full SHA, or an empty payload, is never written" {
    run --separate-stderr realbox_record_write "${DIR}" 5.1 t '' "${RID}" 0123456 h "${PAYLOAD}"
    assert_failure 1
    : >"${BATS_TEST_TMPDIR}/empty"
    run --separate-stderr realbox_record_write "${DIR}" 5.1 t '' "${RID}" "${SHA}" h "${BATS_TEST_TMPDIR}/empty"
    assert_failure 1
    [ ! -e "${DIR}/${RID}.record" ]
}

@test "#1102: a tool whose --version fails refuses the record" {
    printf '#!/usr/bin/env bash\nprintf "toolC 1\\n"\nexit 1\n' >"${BIN}/toolc"
    chmod +x "${BIN}/toolc"
    run --separate-stderr realbox_record_write "${DIR}" 5.1 t '' "${RID}" "${SHA}" h "${PAYLOAD}" toolc
    assert_failure 1
    [ ! -e "${DIR}/${RID}.record" ]
}
