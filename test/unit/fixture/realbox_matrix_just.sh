#!/usr/bin/env bash
set -euo pipefail
matrix_resident() {
    local deadline=$((SECONDS + ${MATRIX_FIXTURE_TIMEOUT:-10}))
    while ((SECONDS < deadline)); do sleep 0.1; done
    printf 'matrix fixture %s: resident wait deadline exceeded\n' "${phase}" >&2
    return 1
}

phase="${2:-}"
if [[ "${phase}" == assemble ]]; then
    manifest="$(mktemp)"
    cat box/dev.ini >"${manifest}"
    box_home="${*: -1}"
    mkdir -p "${box_home}/.config/herdr" "${HOME}/.config/herdr"
    if [[ "${MATRIX_HERDR_SOCKET:-0}" == 1 ]]; then
        (
            cd "${box_home}/.config/herdr"
            setsid node -e '
                const server = require("net").createServer(client => {
                    client.end();
                    server.close();
                });
                const timeout = setTimeout(() => server.close(), 15_000);
                server.on("close", () => clearTimeout(timeout));
                server.listen("herdr.sock");
            ' </dev/null >/dev/null 2>&1 3>&- &
            for _ in {1..50}; do
                [[ ! -S herdr.sock ]] || exit 0
                sleep 0.02
            done
            exit 1
        )
    fi
    printf '%s\n' "${box_home}" >"${MATRIX_STATE}/home"
    if [[ "${TMPDIR}" == */assemble-INT/* || "${TMPDIR}" == */assemble-TERM/* || "${TMPDIR}" == */assemble-HUP/* ]]; then
        trap 'exit 130' INT
        trap 'exit 143' TERM
        trap 'exit 129' HUP
    fi
    # Publish the observed event only after state and signal handling are ready.
    printf 'dev\n' >"${MATRIX_STATE}/boxes"
    if [[ "${TMPDIR}" == */assemble-INT/* || "${TMPDIR}" == */assemble-TERM/* || "${TMPDIR}" == */assemble-HUP/* ]]; then
        matrix_resident
    fi
elif [[ "${phase}" == enter ]]; then
    printf '%s first-start-begin\n' "${TMPDIR}" >>"${MATRIX_STATE}/phases"
    sleep 0.1
    printf '%s first-start-end\n' "${TMPDIR}" >>"${MATRIX_STATE}/phases"
elif [[ "${phase}" == bench ]]; then
    printf '%s bench\n' "${TMPDIR}" >>"${MATRIX_STATE}/phases"
    if [[ -n "${MATRIX_BENCH_EXIT_CELL:-}" && "${TMPDIR}/" == *"/${MATRIX_BENCH_EXIT_CELL}/"* ]]; then
        exit "${MATRIX_BENCH_RC:-3}"
    fi
    trap 'exit 0' INT TERM HUP
    printf '[INFO] psi before enter run 1: /proc/pressure/cpu some avg10=0.00\n' >&2
    matrix_resident
fi
