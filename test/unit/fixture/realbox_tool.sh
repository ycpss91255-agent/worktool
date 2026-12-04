#!/usr/bin/env bash
# test/unit/fixture/realbox_tool.sh - one fake for the tools that
# script/verify/realbox.sh drives: distrobox, just, gh, jq and git.
#
# test/unit/verify_realbox_spec.bats installs this file under these names
# in a stub directory placed first on PATH; it dispatches on $0's basename.
#
# Dispatch and output mostly use bash builtins (no basename, grep, cp, ...)
# because the spec also shims coreutils to fail. Side-effect models use
# mkdir for cache/data directories and mktemp/cat for temporary manifests.
#
# State lives under $FAKE_STATE_DIR:
#   boxes              one box name per line - what `distrobox list` reports
#   calls.log          `<tool> <argv>` for every call
#   last-comment-body  the body `gh issue comment` was handed
#
# Every fake can be told to print PLAUSIBLE output and STILL exit non-zero -
# that combination is the exact bug the spec exists to rule out.
#
# Env knobs:
#   distrobox  FAKE_DBX_LIST_RC / FAKE_DBX_LIST_OUT
#              FAKE_DBX_CREATE_RC / FAKE_DBX_CREATE_OUT / FAKE_DBX_CREATE_REGISTERS
#              FAKE_DBX_RM_RC / FAKE_DBX_RM_REMOVES
#   just       FAKE_JUST_<VERB>_RC / FAKE_JUST_<VERB>_OUT for assemble, bench,
#              setup, status; FAKE_JUST_ASSEMBLE_REGISTERS;
#              FAKE_JUST_BOX_SCRIPT_DIR runs the REAL script/box/<verb>.sh of
#              that directory for `box setup` / `box status` (the degraded-copy
#              family: a copy of the checkout is degraded and driven for real)
#   gh         FAKE_GH_COMMENT_RC / FAKE_GH_COMMENT_OUT / FAKE_GH_COMMENT_ID
#              FAKE_GH_API_RC / FAKE_GH_API_OUT
#   jq         FAKE_JQ_RC / FAKE_JQ_OUT
#   git        FAKE_GIT_HEAD / FAKE_GIT_HEAD_RC for `rev-parse --verify HEAD`
#              FAKE_GIT_STATUS_OUT / FAKE_GIT_STATUS_RC for `status --porcelain`
#
# Exit-code-contract fixture: `set -uo pipefail`, no `-e` (doc/adr/0007).

set -uo pipefail

_DIR="${FAKE_STATE_DIR:?FAKE_STATE_DIR must be set}"
_ME="${0##*/}"
_BOX="${FAKE_BOX_NAME:-dev}"

_DEFAULT_BENCH='enter: min=136.1 median=171.1 max=197.0 ms
shell: min=143.8 median=176.9 max=215.5 ms
inbox: min=14.9 median=17.5 max=25.4 ms
[INFO] shell median 176.9 ms within --max-ms 300'

printf '%s %s\n' "${_ME}" "$*" >>"${_DIR}/calls.log"

# --- box bookkeeping (pure bash) ---------------------------------------------
_box_add() {
    printf '%s\n' "$1" >>"${_DIR}/boxes"
}

_box_drop() {
    local _line _kept=()
    while IFS= read -r _line; do
        [[ -z "${_line}" || "${_line}" == "$1" ]] && continue
        _kept+=("${_line}")
    done <"${_DIR}/boxes"
    : >"${_DIR}/boxes"
    local _k
    for _k in ${_kept[@]+"${_kept[@]}"}; do
        printf '%s\n' "${_k}" >>"${_DIR}/boxes"
    done
}

# --- distrobox ---------------------------------------------------------------
_fake_distrobox_list() {
    local _rc="${FAKE_DBX_LIST_RC:-0}" _n=0 _line
    # Count the list calls so a test can break the Nth one only: a
    # `distrobox list` that fails LATE (after the box was created) is how the
    # spec reaches the "still there" check of 5.3.
    printf 'x\n' >>"${_DIR}/list-calls"
    while IFS= read -r _line; do
        _n=$((_n + 1))
    done <"${_DIR}/list-calls"
    if [[ -n "${FAKE_DBX_LIST_FAIL_FROM-}" && "${_n}" -ge "${FAKE_DBX_LIST_FAIL_FROM}" ]]; then
        _rc=1
    fi
    if [[ -n "${FAKE_DBX_LIST_UNPARSABLE_FROM-}" && "${_n}" -ge "${FAKE_DBX_LIST_UNPARSABLE_FROM}" ]]; then
        printf 'not a distrobox table\n'
        return "${_rc}"
    fi
    # The table is printed either way: plausible output plus a non-zero exit
    # is exactly the shape an unguarded check would read as "no such box".
    if [[ -n "${FAKE_DBX_LIST_OUT+x}" ]]; then
        printf '%s\n' "${FAKE_DBX_LIST_OUT}"
    else
        printf 'ID | NAME | STATUS | IMAGE\n'
        while IFS= read -r _line; do
            [[ -n "${_line}" ]] || continue
            printf '%s | %s | Up | ubuntu:24.04\n' "${FAKE_DBX_LIST_ID:-0000}" "${_line}"
        done <"${_DIR}/boxes"
    fi
    return "${_rc}"
}

_fake_distrobox_create() {
    _fake_init_cache create "$@" || return 1
    _fake_data_export || return 1
    local _name="" _prev=""
    local _a
    for _a in "$@"; do
        [[ "${_prev}" == "--name" ]] && _name="${_a}"
        _prev="${_a}"
    done
    if [[ "${FAKE_DBX_CREATE_RC:-0}" -ne 0 ]]; then
        [[ -n "${FAKE_DBX_CREATE_OUT-}" ]] && printf '%s\n' "${FAKE_DBX_CREATE_OUT}"
        return "${FAKE_DBX_CREATE_RC}"
    fi
    [[ "${FAKE_DBX_CREATE_REGISTERS:-1}" -eq 1 ]] && _box_add "${_name:-${_BOX}}"
    return 0
}

_fake_distrobox_rm() {
    local _name="" _a
    for _a in "$@"; do
        case "${_a}" in
            -f | --force | --yes) ;;
            *) _name="${_a}" ;;
        esac
    done
    [[ "${FAKE_DBX_RM_REMOVES:-1}" -eq 1 ]] && _box_drop "${_name:-${_BOX}}"
    return "${FAKE_DBX_RM_RC:-0}"
}

_record_distrobox_config() {
    [[ "${FAKE_DBX_RECORD_CONFIG:-0}" -eq 1 ]] || return 0
    local _conf="${XDG_CONFIG_HOME:-${HOME}/.config}/distrobox/distrobox.conf"
    local _line _manager=podman
    : >"${_DIR}/distrobox-config-$1"
    if [[ -f "${_conf}" ]]; then
        while IFS= read -r _line || [[ -n "${_line}" ]]; do
            printf '%s\n' "${_line}" >>"${_DIR}/distrobox-config-$1"
            case "${_line}" in container_manager=*) _manager="${_line#*=}" ;; esac
        done <"${_conf}"
    fi
    printf '%s manager=%s\n' "$1" "${_manager}" >>"${_DIR}/distrobox-managers"
}

_record_container_config() {
    [[ "${FAKE_DBX_RECORD_CONTAINER_CONFIG:-0}" -eq 1 ]] || return 0
    local _config="${XDG_CONFIG_HOME:-${HOME}/.config}" _file _line
    for _file in storage.conf containers.conf containers.conf.d/connection.conf; do
        local _record="${_DIR}/container-config-$1-${_file##*/}"
        : >"${_record}"
        if [[ -f "${_config}/containers/${_file}" ]]; then
            while IFS= read -r _line || [[ -n "${_line}" ]]; do
                printf '%s\n' "${_line}" >>"${_record}"
            done <"${_config}/containers/${_file}"
        fi
    done
}

_fake_distrobox() {
    local _verb="${1:-}"
    _record_distrobox_config "${_verb}" || return 1
    _record_container_config "${_verb}" || return 1
    if [[ $# -gt 0 ]]; then
        shift
    fi
    case "${_verb}" in
        list) _fake_distrobox_list ;;
        create) _fake_distrobox_create "$@" ;;
        rm) _fake_distrobox_rm "$@" ;;
        --version)
            printf 'distrobox: fake\n'
            return 0
            ;;
        *) return 0 ;;
    esac
}

# Opt-in adapter for assemble's real home/home.source state mutation.
_fake_assemble_state() {
    [[ "${FAKE_JUST_ASSEMBLE_WRITES_STATE:-0}" -eq 1 ]] || return 0
    local _previous="" _arg _home=""
    for _arg in "$@"; do
        [[ "${_previous}" != --home ]] || _home="${_arg}"
        _previous="${_arg}"
    done
    [[ -n "${_home}" ]] || return 1
    # shellcheck source=lib/config.sh
    source "${FAKE_WORKTOOL_LIB_DIR}/config.sh"
    config_set home "${_home}" home.source user || return 1
    config_get home >"${_DIR}/assemble-home" || return 1
    config_xdg_dir >"${_DIR}/assemble-config-dir"
}

# Opt-in cache-writing collaborator: model enter.sh's host init log write.
_fake_init_cache() {
    [[ "${FAKE_CACHE_WRITE_PHASE:-}" == "$1" ]] || return 0
    local _phase="$1" _previous="" _arg _home=""
    shift
    for _arg in "$@"; do
        [[ "${_previous}" != --home ]] || _home="${_arg}"
        _previous="${_arg}"
    done
    local _cache="${XDG_CACHE_HOME:-${HOME}/.cache}"
    printf '%s\n' "${_cache}" >"${_DIR}/cache-path"
    printf '%s\n' "${_home}" >"${_DIR}/cache-box-home"
    mkdir -p "${_cache}/worktool" || return 1
    printf 'init from %s\n' "${_phase}" >"${_cache}/worktool/${_BOX}-init.log" || return 1
    printf 'written\n' >"${_DIR}/cache-written"
}

# --- just --------------------------------------------------------------------
# Model distrobox-generate-entry's XDG data writes at the tool seam.
_fake_data_export() {
    [[ "${FAKE_DATA_EXPORT:-0}" == 1 ]] || return 0
    local data="${XDG_DATA_HOME:-${HOME}/.local/share}"
    mkdir -p "${data}/applications" "${data}/icons/distrobox" || return 1
    printf 'exported icon\n' >"${data}/icons/distrobox/ubuntu.png" || return 1
    printf 'exported entry\n' >"${data}/applications/${_BOX}.desktop" || return 1
    printf '%s\n' "${data}" >"${_DIR}/data-path"
}

# Model upstream's expanded manifest, which its EXIT trap does not remove.
_fake_assemble_manifest() {
    [[ "${FAKE_ASSEMBLE_MANIFEST:-0}" == 1 ]] || return 0
    local manifest
    manifest="$(mktemp)" || return 1
    cat "${FAKE_MANIFEST_SOURCE}" >"${manifest}" || return 1
    printf '%s\n' "${manifest}" >"${_DIR}/temporary-manifest"
}

# argv always starts `box <verb>` (script/verify/realbox.sh only ever calls
# the box namespace).
_fake_just() {
    local _verb="${2:-}" _rc _out
    if [[ "${1:-}" == --version ]]; then
        printf 'just fake\n'
        return 0
    fi
    case "${_verb}" in
        assemble)
            if [[ "${FAKE_HOST_HERDR_MOUNT:-0}" == 1 ]]; then
                mkdir -p -- "${HOME}/.config/herdr" || return 1
            fi
            _fake_assemble_manifest || return 1
            if [[ "${FAKE_DBX_RECORD_CONFIG:-0}" -eq 1 || "${FAKE_DBX_RECORD_CONTAINER_CONFIG:-0}" -eq 1 ]]; then
                distrobox assemble create --file box/dev.ini || return 1
            fi
            _fake_init_cache assemble "$@" || return 1
            _fake_data_export || return 1
            _fake_assemble_state "$@" || return 1
            _rc="${FAKE_JUST_ASSEMBLE_RC:-0}"
            _out="${FAKE_JUST_ASSEMBLE_OUT-distrobox assemble create --file box/dev.ini}"
            [[ -n "${_out}" ]] && printf '%s\n' "${_out}"
            if [[ "${_rc}" -eq 0 && "${FAKE_JUST_ASSEMBLE_REGISTERS:-1}" -eq 1 ]] ||
                [[ "${FAKE_JUST_ASSEMBLE_REGISTERS_ON_FAILURE:-0}" -eq 1 ]]; then
                _box_add "${_BOX}"
            fi
            return "${_rc}"
            ;;
        bench)
            _fake_init_cache bench "$@" || return 1
            _out="${FAKE_JUST_BENCH_OUT-${_DEFAULT_BENCH}}"
            [[ -n "${_out}" ]] && printf '%s\n' "${_out}"
            return "${FAKE_JUST_BENCH_RC:-0}"
            ;;
        setup | status)
            # FAKE_JUST_BOX_SCRIPT_DIR runs the REAL product instead of
            # answering canned text, so a DEGRADED COPY of the checkout can
            # be driven through `just box <verb>`: that is the only way to
            # ask whether 5.2 catches a product that writes the files it
            # says it writes and destroys the user's content doing it.
            if [[ -n "${FAKE_JUST_BOX_SCRIPT_DIR-}" ]]; then
                "${FAKE_JUST_BOX_SCRIPT_DIR}/${_verb}.sh" "${@:3}"
                return $?
            fi
            if [[ "${_verb}" == setup ]]; then
                _out="${FAKE_JUST_SETUP_OUT-[INFO] auto-enter: yes (user)}"
                [[ -n "${_out}" ]] && printf '%s\n' "${_out}"
                return "${FAKE_JUST_SETUP_RC:-0}"
            fi
            _out="${FAKE_JUST_STATUS_OUT-auto-enter: yes (user)}"
            [[ -n "${_out}" ]] && printf '%s\n' "${_out}"
            return "${FAKE_JUST_STATUS_RC:-0}"
            ;;
        *) return 0 ;;
    esac
}

# --- gh ----------------------------------------------------------------------
_fake_gh_comment() {
    local _bf="" _prev="" _a _line
    for _a in "$@"; do
        [[ "${_prev}" == "--body-file" ]] && _bf="${_a}"
        _prev="${_a}"
    done
    if [[ -n "${_bf}" && -r "${_bf}" ]]; then
        : >"${_DIR}/last-comment-body"
        while IFS= read -r _line; do
            printf '%s\n' "${_line}" >>"${_DIR}/last-comment-body"
        done <"${_bf}"
    fi
    printf '%s\n' \
        "${FAKE_GH_COMMENT_OUT-https://github.com/ycpss91255/worktool/issues/22#issuecomment-${FAKE_GH_COMMENT_ID:-9001}}"
    return "${FAKE_GH_COMMENT_RC:-0}"
}

_fake_gh() {
    case "${1:-}" in
        issue)
            _fake_gh_comment "$@"
            ;;
        api)
            printf '%s\n' \
                "${FAKE_GH_API_OUT-{\"issue_url\":\"https://api.github.com/repos/ycpss91255/worktool/issues/22\",\"body\":\"fake\"\}}"
            return "${FAKE_GH_API_RC:-0}"
            ;;
        *) return 0 ;;
    esac
}

# --- jq ----------------------------------------------------------------------
# The verdict itself is injected: what this spec proves is that realbox.sh
# separates jq's ANSWER from jq's exit STATUS, not that the filter is right.
_fake_jq() {
    printf '%s\n' "${FAKE_JQ_OUT-1}"
    return "${FAKE_JQ_RC:-0}"
}

# --- git ---------------------------------------------------------------------
# realbox.sh only asks for the checkout's HEAD, whether it is clean and its
# version (for the record file); any
# other call is refused so a new git use cannot pass by accident.
_FAKE_GIT_SHA='0123456789abcdef0123456789abcdef01234567'

_fake_git() {
    case "$*" in
        --version)
            printf 'git version fake\n'
            return 0
            ;;
        *' rev-parse --verify HEAD')
            printf '%s\n' "${FAKE_GIT_HEAD-${_FAKE_GIT_SHA}}"
            return "${FAKE_GIT_HEAD_RC:-0}"
            ;;
        *' status --porcelain')
            [[ -z "${FAKE_GIT_STATUS_OUT:-}" ]] || printf '%s\n' "${FAKE_GIT_STATUS_OUT}"
            return "${FAKE_GIT_STATUS_RC:-0}"
            ;;
        *)
            printf 'realbox_tool.sh: unexpected git call: %s\n' "$*" >&2
            return 2
            ;;
    esac
}

# --- dispatch ----------------------------------------------------------------
case "${_ME}" in
    docker)
        if [[ "$1" == info ]]; then
            printf '%s\n' "${FAKE_DOCKER_SECURITY:-name=seccomp}"
            exit 0
        fi
        [[ "$*" == "inspect --type container --format {{.State.Pid}} ${_BOX}" ]] || exit 2
        printf '%s\n' "${FAKE_DEV_PID-4343}"
        exit "${FAKE_DEV_INSPECT_RC:-0}"
        ;;
    loginctl)
        case "$*" in
            'show-session graphical-test --property=LockedHint --value')
                printf '%s\n' "${FAKE_LOCKED_HINT-no}"
                exit "${FAKE_LOGINCTL_RC:-0}"
                ;;
            'show-session graphical-test --property=Active --property=State')
                printf 'Active=%s\nState=%s\n' "${FAKE_SESSION_ACTIVE:-yes}" "${FAKE_SESSION_STATE:-active}"
                exit "${FAKE_LOGINCTL_RC:-0}"
                ;;
            'list-sessions --no-legend --no-pager')
                printf '%s\n' "${FAKE_SESSIONS-71 ${UID} test seat0 tty1}"
                exit "${FAKE_SESSIONS_RC:-0}"
                ;;
            'show-session 71 --property=User --property=Type --property=Active --property=LockedHint')
                printf 'User=%s\nType=%s\nActive=%s\nLockedHint=%s\n' \
                    "${FAKE_SESSION_USER:-${UID}}" "${FAKE_SESSION_TYPE:-wayland}" \
                    "${FAKE_SESSION_ACTIVE:-yes}" "${FAKE_LOCKED_HINT:-no}"
                exit "${FAKE_SESSION_QUERY_RC:-0}"
                ;;
            *) exit 1 ;;
        esac
        ;;
    distrobox) _fake_distrobox "$@" ;;
    just) _fake_just "$@" ;;
    gh) _fake_gh "$@" ;;
    jq) _fake_jq "$@" ;;
    git) _fake_git "$@" ;;
    *)
        printf 'realbox_tool.sh: installed under an unknown name: %s\n' "${_ME}" >&2
        exit 127
        ;;
esac
