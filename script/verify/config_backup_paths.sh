# Acceptance backup paths for the current setup contract (PR #232 / #351).
# The manifest and byte-preserving backup machinery remain shared, while
# the acceptance layer owns this file set. verify_realbox_spec.bats compares
# its config subset with files written by real setup in both Ghostty states.
# The real Ghostty window also writes the init log; preserve it separately.
# shellcheck source-path=.
# shellcheck source=lib/config_backup.sh
source "${REPO_ROOT}/lib/config_backup.sh"
CFGBK_NAMES=(ghostty ghostty-modern worktool distrobox-conf init-log)
CFGBK_USER_NAMES=(ghostty ghostty-modern distrobox-conf)
CFGBK_PARENT_CHAIN_NAMES=("${CFGBK_NAMES[@]}")

cfgbk_file_of() {
    if [[ -n "${CFGBK_RESTORE_PATHS[$1]:-}" ]]; then
        printf '%s\n' "${CFGBK_RESTORE_PATHS[$1]}"
        return 0
    fi
    case "$1" in
        ghostty) printf '%s/ghostty/config\n' "${CFGBK_C}" ;;
        ghostty-modern) printf '%s/ghostty/config.ghostty\n' "${CFGBK_C}" ;;
        worktool) printf '%s/worktool/config\n' "${CFGBK_C}" ;;
        distrobox-conf) printf '%s/distrobox/distrobox.conf\n' "${CFGBK_C}" ;;
        init-log)
            if [[ -n "${CFGBK_RESTORE_INIT_LOG:-}" ]]; then
                printf '%s\n' "${CFGBK_RESTORE_INIT_LOG}"
            else
                printf '%s/worktool/%s-init.log\n' "${XDG_CACHE_HOME:-${CFGBK_H}/.cache}" "${BOX}"
            fi
            ;;
        *) guard_fail "unknown config name '$1'"; return 1 ;;
    esac
}

cfgbk_dir_of() {
    case "$1" in
        ghostty | ghostty-modern) printf '%s/ghostty\n' "${CFGBK_C}" ;;
        worktool) printf '%s/worktool\n' "${CFGBK_C}" ;;
        distrobox-conf) printf '%s/distrobox\n' "${CFGBK_C}" ;;
        # Its whole absent parent chain is restored after all managed files.
        init-log) printf '\n' ;;
        *) guard_fail "unknown config name '$1'"; return 1 ;;
    esac
}

cfgbk_label_of() {
    case "$1" in
        ghostty-modern) printf 'config.ghostty\n' ;;
        distrobox-conf) printf 'distrobox.conf\n' ;;
        *) printf '%s\n' "$1" ;;
    esac
}

cfgbk_restore_all() {
    cfgbk_restore_all_with_cleanup :
}

# Both Ghostty files share a directory. Remove newly created files before
# restoring either absent directory, so the sibling cannot obstruct rmdir.
# Run the supplied cleanup before restoring parent directory mtimes.
cfgbk_restore_all_with_cleanup() {
    local _n _s _p _rc=0
    cfgbk_restore_preflight || return 1
    for _n in ghostty ghostty-modern; do
        _s="$(guard_field "${CFGBK_B}" "${_n}")" || return 1
        if [[ "${_s}" == absent-dir ]]; then
            _p="$(cfgbk_file_of "${_n}")" || return 1
            rm -f -- "${_p}" || return 1
        fi
    done
    for _n in "${CFGBK_NAMES[@]}"; do
        cfgbk_restore_one "${_n}" || _rc=1
    done
    "$@" || return 1
    cfgbk_restore_dirs || _rc=1
    return "${_rc}"
}
