# Inject failures after cleanup has confirmed ownership. Only the copied
# realbox script sees these changes, and its actual stop checks still run.
_herdr_failure_fixture() {
    local script="$1" bin="$2" fixture="${BATS_TEST_TMPDIR}/herdr-stop-fixture"
    export DBX_CONTAINER_MANAGER=docker
    cat >"${bin}/docker" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
if [[ "${1:-}" == exec && "${*: -3}" == 'herdr server stop' ]]; then
    [[ "${HERDR_STOP_FAILURE}" == timeout ]]
    exit
fi
if [[ "${1:-}" == exec && "${*: -2}" == 'readlink /proc/self/ns/mnt' ]]; then
    printf 'mnt:[200]\n'
    exit
fi
exit 2
STUB
    chmod +x "${bin}/docker"
    cat >"${fixture}" <<'STUB'
    local fixture_config="$1/box-home/.config/herdr" TIMEOUT_SHORT=1
    mkdir -p -- "${fixture_config}" || return 1
    case "${HERDR_STOP_FAILURE}" in
        symlink) ln -s /dev/null "${fixture_config}/herdr.sock" || return 1 ;;
        regular) touch "${fixture_config}/herdr.sock" || return 1 ;;
        *)
            (
                cd "${fixture_config}" || exit 1
                node -e 'require("net").createServer().listen("herdr.sock", () => process.exit(0))'
            ) || return 1
            ;;
    esac
    if [[ "${HERDR_STOP_FAILURE}" == identity ]]; then
        printf 'deadbeef\n' >"$1/created-box" || return 1
    fi
STUB
    sed -i "/^_stop_owned_herdr() {/r ${fixture}" "${script}"
}
