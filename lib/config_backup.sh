#!/usr/bin/env bash
# lib/config_backup.sh - back up, re-validate and restore the user config
# files that `just box setup` rewrites, behind a manifest that is published
# atomically.
#
# Extracted from acceptance item 5.2 (doc/acceptance.md), whose three pasted
# blocks this backs. The shape matters:
#
#   step 1  copies each config and writes $B/manifest.partial, then renames it
#           to $B/manifest. Until that rename nothing has been applied, so a
#           step 1 that dies can delete its own half-written backup.
#   step 2  trusts ONLY the published manifest on disk - never a variable left
#           over from step 1 - and re-hashes everything before applying.
#   step 3  restores from the manifest and can run alone in a fresh shell,
#           which makes it the recovery path after an interrupt.
#
# `cp -a` is `-dR --preserve=all`: mode and mtime survive and symlinks are NOT
# dereferenced, so a link is backed up as a link AND the file behind it is
# backed up too (setup replaces the link today, but a future one could write
# through it).
#
# Every comparison here reads each side into a variable and checks its status
# first. Compared raw, two failed reads both yield "" and "match" - which is
# how an unreadable backup would certify itself as intact.
#
# Public API (all return 0 on success, 1 with a `[FAIL]` reason on stderr):
#   cfgbk_paths                 set CFGBK_C / CFGBK_H / CFGBK_B from the env
#   cfgbk_file_of <name>        the live path of one managed config
#   cfgbk_dir_of <name>         the directory worktool would create for it,
#                               empty when the file sits in one worktool does
#                               not own ($HOME)
#   cfgbk_label_of <name>       the name the printed lines use
#   cfgbk_preflight             print `backup-covers=N/M`; refuse unless N == M
#   cfgbk_dir_create            create $CFGBK_B, refusing one we did not make
#   cfgbk_abort                 delete a half-written backup, print ok=0
#   cfgbk_backup_body           write and publish the manifest, print ok=1
#   cfgbk_states_ok             exactly one valid state line per name
#   cfgbk_revalidate            re-check disk against the published manifest
#   cfgbk_restore_preflight     validate the entire backup before any restore
#   cfgbk_restore_one <name>    put one config back the way it was
#   cfgbk_restore_dirs          restore existing parent mtimes after ALL files
#   cfgbk_dirs_ok               verify every recorded directory mtime
#   cfgbk_user_lines <file>     the lines outside every managed block
#   cfgbk_report_user_content <when>
#                               print `user-content <when>: <n>=<state> ...`,
#                               fail unless every one is `intact`
#   cfgbk_report_blocks         print `blocks=N`, fail if the count cannot be read
#   cfgbk_report_leftover_dirs  print `leftover-dirs=N`, fail if N is not 0
#
# Requires lib/guard.sh to be sourced first.
#
# This is a library: it defines functions and must be sourced, not executed.

# Default names for standalone library callers, including the library specs.
# Keep the tmux-conf manifest key so those callers can restore historical
# backups of the user's ~/.tmux.conf. Setup leaves that file untouched.
# Acceptance 5.2 sources script/verify/config_backup_paths.sh, which owns
# its names and path mappings and overrides these defaults: ghostty,
# ghostty-modern, worktool, distrobox-conf, init-log. The first four cover
# setup's writes; init-log also covers the terminal's first box entry.
CFGBK_NAMES=(ghostty worktool tmux-conf)

# The default subset checked for user content outside managed blocks.
# Acceptance overrides it alongside CFGBK_NAMES. The worktool state file
# has no managed block: it is a key=value file shared through lib/config.sh,
# so the "lines outside every managed block" check does not apply. Setup
# changes only its own keys; item 3.2 covers preservation of non-setup lines
# such as home= and link=.
CFGBK_USER_NAMES=(ghostty tmux-conf)

# Acceptance can opt individual files into absent parent-chain tracking.
CFGBK_PARENT_CHAIN_NAMES=()

CFGBK_C=""
CFGBK_H=""
CFGBK_B=""
CFGBK_RESTORE_INIT_LOG=""
declare -gA CFGBK_RESTORE_PATHS=()

# The managed-block markers, spelled out here rather than sourced from
# lib/enter.sh: enter.sh is the code 5.2 is accepting, so a degraded
# stripper must not get to answer the question "what did the user have?".
CFGBK_BLOCK_BEGIN='# BEGIN worktool managed block (just box setup; do not edit)'
CFGBK_BLOCK_END='# END worktool managed block'

# The backup path carries the uid so a shared host cannot collide. `id -u` is
# status-checked: interpolated raw, a broken `id` would silently hand every
# user on the machine the SAME backup directory.
cfgbk_paths() {
    local _uid
    CFGBK_RESTORE_INIT_LOG=""
    CFGBK_RESTORE_PATHS=()
    [[ -n "${HOME:-}" ]] \
        || { guard_fail "HOME is unset, so the files just box setup writes cannot be located"; return 1; }
    CFGBK_H="${HOME}"
    CFGBK_C="${XDG_CONFIG_HOME:-${HOME}/.config}"
    _uid="$(id -u)" || { guard_fail "id -u failed"; return 1; }
    [[ "${_uid}" =~ ^[0-9]+$ ]] \
        || { guard_fail "id -u printed '${_uid}', which is not a uid"; return 1; }
    CFGBK_B="${TMPDIR:-/tmp}/worktool-m3-52-backup.${_uid}"
    return 0
}

# --- What each name means ----------------------------------------------------
#
# The two shapes are deliberately kept apart. A config under
# $XDG_CONFIG_HOME lives in a directory worktool itself creates, so an
# `absent-dir` backup has a directory to remove again on restore;
# the historical `~/.tmux.conf` case lives in $HOME, which is never ours to
# create or to remove, so it has no directory of its own and its absent
# state is always `absent-file`. Acceptance overrides these path mappings.

cfgbk_file_of() {
    if [[ -n "${CFGBK_RESTORE_PATHS[$1]:-}" ]]; then
        printf '%s\n' "${CFGBK_RESTORE_PATHS[$1]}"
        return 0
    fi
    case "$1" in
        ghostty | worktool) printf '%s/%s/config\n' "${CFGBK_C}" "$1" ;;
        tmux-conf) printf '%s/.tmux.conf\n' "${CFGBK_H}" ;;
        *) guard_fail "unknown config name '$1'"; return 1 ;;
    esac
}

cfgbk_dir_of() {
    case "$1" in
        ghostty | worktool) printf '%s/%s\n' "${CFGBK_C}" "$1" ;;
        tmux-conf) printf '\n' ;;
        *) guard_fail "unknown config name '$1'"; return 1 ;;
    esac
}

# The label the printed lines use. `tmux-conf` is a manifest key (one word,
# no dot, so `tmux-conf.sha=` stays unambiguous); `tmux.conf` is what the
# maintainer reads, and what item 3 already prints.
cfgbk_label_of() {
    case "$1" in
        tmux-conf) printf 'tmux.conf\n' ;;
        *) printf '%s\n' "$1" ;;
    esac
}

# --- Preflight: refuse before a backup directory even exists -----------------

# Every file `just box setup` can write must be one this library can copy,
# or item 5.2 must not start at all.
#
# 5.2 applies the managed blocks to the maintainer's REAL configuration and
# undoes them from the backup. A file the product can write and the backup
# cannot copy - a directory where a config should be, a socket, a file we
# cannot read - would leave step 3 with nothing to restore from, so the run
# stops HERE: before `cfgbk_dir_create`, and long before anything is applied.
# The count is printed either way, so `backup-covers=N/M` says how much of
# the set was actually coverable rather than only that something failed.
cfgbk_preflight() {
    local _n _p _t _ok=0 _bad=0 _total="${#CFGBK_NAMES[@]}"
    for _n in "${CFGBK_NAMES[@]}"; do
        if ! _p="$(cfgbk_file_of "${_n}")"; then
            _bad=1
            continue
        fi
        _t="$(guard_path_type "${_p}")"
        case "${_t}" in
            regular)
                if [[ -r "${_p}" ]]; then
                    _ok=$((_ok + 1))
                else
                    guard_fail "${_n}: ${_p} cannot be read, so it cannot be backed up"
                    _bad=1
                fi
                ;;
            symlink)
                if _cfgbk_preflight_symlink "${_n}" "${_p}"; then
                    _ok=$((_ok + 1))
                else
                    _bad=1
                fi
                ;;
            absent) _ok=$((_ok + 1)) ;;
            *)
                guard_fail "${_n}: ${_p} is neither a regular file nor a symlink (${_t}) -- it cannot be backed up; handle it by hand"
                _bad=1
                ;;
        esac
    done
    printf 'backup-covers=%s/%s\n' "${_ok}" "${_total}"
    { [[ "${_bad}" -eq 0 ]] && [[ "${_ok}" -eq "${_total}" ]]; } \
        || { guard_fail "at least one file 'just box setup' can write cannot be backed up -- refusing to apply anything"; return 1; }
    return 0
}

_cfgbk_preflight_symlink() {
    local _n="$1" _p="$2" _tp
    # A dangling link is copied as a link; there is nothing behind it to lose.
    [[ -e "${_p}" ]] || return 0
    _tp="$(readlink -f -- "${_p}")" \
        || { guard_fail "${_n}: cannot resolve the link ${_p}"; return 1; }
    [[ -n "${_tp}" ]] \
        || { guard_fail "${_n}: readlink -f printed nothing for ${_p}"; return 1; }
    [[ -f "${_tp}" ]] \
        || { guard_fail "${_n}: link target ${_tp} is not a regular file -- handle it by hand"; return 1; }
    [[ -r "${_tp}" ]] \
        || { guard_fail "${_n}: link target ${_tp} cannot be read, so it cannot be backed up"; return 1; }
    return 0
}

# Refuse a backup a previous run left behind, and never write into a directory
# (or through a symlink) we did not create ourselves.
cfgbk_dir_create() {
    if ! mkdir -m 700 -- "${CFGBK_B}" 2>/dev/null; then
        printf 'backup=%s ok=0\n' "${CFGBK_B}"
        guard_fail "backup dir already exists: ${CFGBK_B} -- run 5.2.3 to restore from it, confirm clean, then re-run 5.2.1"
        return 1
    fi
    if ! { [[ -d "${CFGBK_B}" ]] && [[ ! -L "${CFGBK_B}" ]] && [[ -O "${CFGBK_B}" ]]; }; then
        guard_fail "${CFGBK_B} is not a directory we own"
        return 1
    fi
    return 0
}

cfgbk_abort() {
    rm -rf -- "${CFGBK_B}"
    printf 'backup=%s ok=0\n' "${CFGBK_B}"
    return 1
}

cfgbk_states_ok() {
    local _file="$1" _n _c
    for _n in "${CFGBK_NAMES[@]}"; do
        _c="$(guard_count_lines "${_file}" "^${_n}=(regular|symlink|absent-file|absent-dir)\$")" \
            || { guard_fail "${_n}: cannot count the manifest state lines"; return 1; }
        [[ "${_c}" -eq 1 ]] \
            || { guard_fail "${_n}: manifest does not have exactly one state line"; return 1; }
    done
    return 0
}

# --- step 1: back up ---------------------------------------------------------

# Append one manifest line per argument. Command substitution would strip the
# trailing newline, so the lines are passed as separate arguments instead.
_cfgbk_manifest_add() {
    local _l
    for _l in "$@"; do
        printf '%s\n' "${_l}" >>"${CFGBK_B}/manifest.partial" \
            || { guard_fail "writing the manifest failed"; return 1; }
    done
}

_cfgbk_backup_regular() {
    local _n="$1" _p="$2" _sha
    cp -a -- "${_p}" "${CFGBK_B}/${_n}.config" \
        || { guard_fail "${_n}: backup copy failed"; return 1; }
    _sha="$(guard_sha256 "${CFGBK_B}/${_n}.config")" \
        || { guard_fail "${_n}: hashing the backup failed"; return 1; }
    _cfgbk_manifest_add "${_n}=regular" "${_n}.sha=${_sha}"
}

_cfgbk_backup_link_target() {
    local _n="$1" _p="$2" _tp _tsha
    if [[ ! -e "${_p}" ]]; then
        _cfgbk_missing_link_target "${_p}" \
            || { guard_fail "${_n}: cannot determine whether the link target is absent"; return 1; }
        _tp="$(readlink -m -- "${_p}")" \
            || { guard_fail "${_n}: cannot resolve the missing link target"; return 1; }
        [[ "${_tp}" == /* ]] \
            || { guard_fail "${_n}: missing link target did not resolve to an absolute path"; return 1; }
        # An empty checksum records absence separately from the target path.
        _cfgbk_manifest_add "${_n}.tpath=${_tp}" "${_n}.tsha="
        return
    fi
    _tp="$(readlink -f -- "${_p}")" \
        || { guard_fail "${_n}: cannot resolve the link target"; return 1; }
    [[ -n "${_tp}" ]] \
        || { guard_fail "${_n}: readlink -f printed nothing for ${_p}"; return 1; }
    [[ -f "${_tp}" ]] \
        || { guard_fail "${_n}: link target ${_tp} is not a regular file -- handle it by hand"; return 1; }
    cp -a -- "${_tp}" "${CFGBK_B}/${_n}.target" \
        || { guard_fail "${_n}: backing up the link target failed"; return 1; }
    _tsha="$(guard_sha256 "${CFGBK_B}/${_n}.target")" \
        || { guard_fail "${_n}: hashing the link target backup failed"; return 1; }
    _cfgbk_manifest_add "${_n}.tpath=${_tp}" "${_n}.tsha=${_tsha}"
}

_cfgbk_backup_symlink() {
    local _n="$1" _p="$2" _blink _plink
    cp -a -- "${_p}" "${CFGBK_B}/${_n}.config" \
        || { guard_fail "${_n}: backup copy failed"; return 1; }
    [[ "$(guard_path_type "${CFGBK_B}/${_n}.config")" == symlink ]] \
        || { guard_fail "${_n}: the backup is not a symlink -- refusing to continue"; return 1; }
    _blink="$(readlink -- "${CFGBK_B}/${_n}.config")" \
        || { guard_fail "${_n}: cannot read the backup link"; return 1; }
    _plink="$(readlink -- "${_p}")" \
        || { guard_fail "${_n}: cannot read the live link"; return 1; }
    [[ "${_blink}" == "${_plink}" ]] \
        || { guard_fail "${_n}: backup link target differs from the original"; return 1; }
    _cfgbk_manifest_add "${_n}=symlink" "${_n}.link=${_plink}" || return 1
    _cfgbk_backup_link_target "${_n}" "${_p}"
}

_cfgbk_backup_one() {
    local _n="$1" _p _d
    _p="$(cfgbk_file_of "${_n}")" || return 1
    _d="$(cfgbk_dir_of "${_n}")" || return 1
    case "$(guard_path_type "${_p}")" in
        regular) _cfgbk_backup_regular "${_n}" "${_p}" ;;
        symlink) _cfgbk_backup_symlink "${_n}" "${_p}" ;;
        absent)
            # `absent-dir` is only ever recorded for a directory worktool
            # itself would create; a name with none (~/.tmux.conf, which
            # lives in $HOME) is always `absent-file`.
            if [[ -z "${_d}" ]] || [[ -d "${_d}" ]]; then
                _cfgbk_manifest_add "${_n}=absent-file"
            else
                _cfgbk_manifest_add "${_n}=absent-dir"
            fi
            ;;
        *)
            guard_fail "${_n}: ${_p} is neither a regular file nor a symlink -- handle it by hand"
            return 1
            ;;
    esac
}

cfgbk_backup_body() {
    local _n _cwd _path _sha
    : >"${CFGBK_B}/manifest.partial" || { guard_fail "cannot start the manifest"; return 1; }
    _cfgbk_manifest_add "backup.version=2" || return 1
    if [[ -n "${XDG_CACHE_HOME:-}" && "${XDG_CACHE_HOME}" != /* ]]; then
        for _n in "${CFGBK_NAMES[@]}"; do
            [[ "${_n}" == init-log ]] || continue
            _cwd="$(pwd -P)" || return 1
            _path="$(cfgbk_file_of init-log)" || return 1
            _cwd="$(readlink -m -- "${_path%/*}")" || return 1
            _path="${_cwd}/${_path##*/}"
            _cwd="$(pwd -P)" || return 1
            _cfgbk_manifest_add "backup.cwd=${_cwd}" "init-log.root=${XDG_CACHE_HOME}" || return 1
        done
    fi
    for _n in "${CFGBK_NAMES[@]}"; do
        _path="$(cfgbk_file_of "${_n}")" || return 1
        _cwd="$(readlink -m -- "${_path%/*}")" || return 1
        _cfgbk_manifest_add "${_n}.path=${_cwd}/${_path##*/}" || return 1
        _cfgbk_backup_one "${_n}" || return 1
    done
    _cfgbk_backup_dirs || return 1
    for _n in directories absent-directories; do
        _sha="$(guard_sha256 "${CFGBK_B}/${_n}")" || return 1
        _cfgbk_manifest_add "${_n}.sha=${_sha}" || return 1
    done
    cfgbk_states_ok "${CFGBK_B}/manifest.partial" || return 1
    # Publishing is the atomic commit point: step 2 trusts this file and
    # nothing else, least of all a variable left over from this shell.
    mv -- "${CFGBK_B}/manifest.partial" "${CFGBK_B}/manifest" \
        || { guard_fail "publishing the manifest failed"; return 1; }
    cat -- "${CFGBK_B}/manifest" || { guard_fail "cannot read the published manifest"; return 1; }
    printf 'backup=%s ok=1\n' "${CFGBK_B}"
}

# Keep HOME's existing coverage. External managed paths stop at their XDG
# root; external link targets stop at their direct parent instead.
_cfgbk_parent_root() {
    local _p="$1" _target="$2" _root
    _root="$(readlink -m -- "${CFGBK_H}")" || return 1
    if [[ "${_p}" == "${_root}" || "${_p}" == "${_root}/"* ]]; then
        printf '%s\n' "${_root}"
        return 0
    fi
    if [[ "${_target}" == no ]]; then
        for _root in "${CFGBK_C}" "${_restore_cache_root:-${XDG_CACHE_HOME:-${CFGBK_H}/.cache}}"; do
            _root="$(readlink -m -- "${_root}")" || return 1
            if [[ "${_p}" == "${_root}" || "${_p}" == "${_root}/"* ]]; then
                printf '%s\n' "${_root}"
                return 0
            fi
        done
    fi
    printf '%s\n' "${_p}"
}

# NUL pairs preserve spaces and newlines in paths. Record existing parents
# within the selected root, including parents of originally absent files.
_cfgbk_backup_parent_dirs() {
    local _p _root _mtime
    _p="${1%/*}"
    _p="${_p:-/}"
    _p="$(readlink -m -- "${_p}")" || return 1
    _root="$(_cfgbk_parent_root "${_p}" "${2:-no}")" || return 1
    while [[ -n "${_p}" && "${_p}" != / ]]; do
        if [[ -d "${_p}" ]]; then
            _mtime="$(stat -L -c %y -- "${_p}")" || return 1
            printf '%s\0%s\0' "${_p}" "${_mtime}" >>"${CFGBK_B}/directories" || return 1
        fi
        [[ "${_p}" != "${_root}" ]] || break
        _p="${_p%/*}"
    done
}

_cfgbk_backup_dirs() {
    local _n _p
    : >"${CFGBK_B}/directories" || return 1
    : >"${CFGBK_B}/absent-directories" || return 1
    for _n in "${CFGBK_PARENT_CHAIN_NAMES[@]}"; do
        _p="$(cfgbk_file_of "${_n}")" || return 1
        _cfgbk_backup_missing_parents "${_p}" || return 1
    done
    # Canonical children sort before their parents, including overlapping roots.
    # sort -o may name its own input; no extra rename before the manifest.
    LC_ALL=C sort -zru -o "${CFGBK_B}/absent-directories" \
        -- "${CFGBK_B}/absent-directories" || return 1
    for _n in "${CFGBK_NAMES[@]}"; do
        _p="$(cfgbk_file_of "${_n}")" || return 1
        _cfgbk_backup_parent_dirs "${_p}" || return 1
        if [[ -L "${_p}" && -e "${_p}" ]]; then
            _p="$(readlink -f -- "${_p}")" || return 1
            _cfgbk_backup_parent_dirs "${_p}" yes || return 1
        fi
    done
}

# Keep deepest-first NUL paths so restore can use rmdir without recursion.
_cfgbk_backup_missing_parents() {
    local _p="${1%/*}" _missing=0 _mtime
    _p="$(readlink -m -- "${_p:-/}")" || return 1
    while [[ ! -e "${_p}" && ! -L "${_p}" ]]; do
        printf '%s\0' "${_p}" >>"${CFGBK_B}/absent-directories" || return 1
        _missing=1
        _p="${_p%/*}"
        _p="${_p:-/}"
    done
    [[ "${_missing}" -eq 1 ]] || return 0
    # Removing the new chain changes its first existing ancestor's mtime.
    [[ -d "${_p}" ]] || { guard_fail "config ancestor is not a directory: ${_p}"; return 1; }
    _mtime="$(stat -L -c %y -- "${_p}")" || return 1
    printf '%s\0%s\0' "${_p}" "${_mtime}" >>"${CFGBK_B}/directories"
}

_cfgbk_restore_missing_parents() {
    local _p _bad=0
    # Backups published before parent-chain tracking have no such record.
    [[ -e "${CFGBK_B}/absent-directories" ]] || return 0
    while IFS= read -r -d '' _p; do
        if [[ -d "${_p}" && ! -L "${_p}" ]]; then
            if ! rmdir -- "${_p}"; then _bad=1; fi
        fi
        if [[ -e "${_p}" || -L "${_p}" ]]; then
            guard_fail "originally absent directory still present: ${_p}"
            _bad=1
        fi
    done <"${CFGBK_B}/absent-directories" || return 1
    [[ -z "${_p}" ]] || return 1
    return "${_bad}"
}

# Called after all file restores: deleting a new directory can also change
# an existing ancestor. A failed timestamp restore must fail restore-ok.
cfgbk_restore_dirs() {
    local _p _mtime _got _bad=0
    _cfgbk_restore_missing_parents || _bad=1
    [[ -s "${CFGBK_B}/directories" ]] \
        || { guard_fail "directory mtime backup missing"; return 1; }
    while IFS= read -r -d '' _p; do
        IFS= read -r -d '' _mtime \
            || { guard_fail "incomplete directory mtime backup"; return 1; }
        [[ -d "${_p}" ]] \
            || { guard_fail "backed-up directory ${_p} is missing"; return 1; }
        _got="$(stat -L -c %y -- "${_p}")" || return 1
        if [[ "${_got}" != "${_mtime}" ]]; then
            touch -d "${_mtime}" -- "${_p}" \
                || { guard_fail "cannot restore directory mtime: ${_p}"; return 1; }
        fi
    done <"${CFGBK_B}/directories"
    [[ -z "${_p}" ]] || { guard_fail "incomplete directory mtime backup"; return 1; }
    cfgbk_dirs_ok || _bad=1
    return "${_bad}"
}

cfgbk_dirs_ok() {
    local _p _mtime _got
    [[ -s "${CFGBK_B}/directories" ]] \
        || { guard_fail "directory mtime backup missing"; return 1; }
    while IFS= read -r -d '' _p; do
        IFS= read -r -d '' _mtime \
            || { guard_fail "incomplete directory mtime backup"; return 1; }
        _got="$(stat -L -c %y -- "${_p}")" || return 1
        [[ -d "${_p}" && "${_got}" == "${_mtime}" ]] \
            || { guard_fail "directory mtime mismatch: ${_p}"; return 1; }
    done <"${CFGBK_B}/directories"
    [[ -z "${_p}" ]] || { guard_fail "incomplete directory mtime backup"; return 1; }
}

# --- step 2: re-validate the published backup --------------------------------

_cfgbk_revalidate_regular() {
    local _n="$1" _p="$2" _bp="$3" _bsha _psha _msha
    [[ "$(guard_path_type "${_bp}")" == regular ]] \
        || { guard_fail "${_n}: the backup is not a regular file"; return 1; }
    [[ "$(guard_path_type "${_p}")" == regular ]] \
        || { guard_fail "${_n}: live config is no longer a regular file"; return 1; }
    _bsha="$(guard_sha256 "${_bp}")" \
        || { guard_fail "${_n}: hashing the backup failed"; return 1; }
    _msha="$(guard_field "${CFGBK_B}" "${_n}.sha")" \
        || { guard_fail "${_n}: the manifest records no checksum"; return 1; }
    [[ "${_bsha}" == "${_msha}" ]] \
        || { guard_fail "${_n}: backup does not match its manifest checksum"; return 1; }
    _psha="$(guard_sha256 "${_p}")" \
        || { guard_fail "${_n}: hashing the live config failed"; return 1; }
    [[ "${_bsha}" == "${_psha}" ]] \
        || { guard_fail "${_n}: live config changed since step 1 -- run 5.2.3, then 5.2.1 again"; return 1; }
}

_cfgbk_revalidate_target() {
    local _n="$1" _tp="$2" _msha _tsha
    [[ "$(guard_path_type "${CFGBK_B}/${_n}.target")" == regular ]] \
        || { guard_fail "${_n}: the link target was not backed up"; return 1; }
    _msha="$(guard_field "${CFGBK_B}" "${_n}.tsha")" \
        || { guard_fail "${_n}: the manifest records no link-target checksum"; return 1; }
    _tsha="$(guard_sha256 "${CFGBK_B}/${_n}.target")" \
        || { guard_fail "${_n}: hashing the link-target backup failed"; return 1; }
    [[ "${_tsha}" == "${_msha}" ]] \
        || { guard_fail "${_n}: target backup does not match its manifest checksum"; return 1; }
    [[ -f "${_tp}" ]] \
        || { guard_fail "${_n}: link target ${_tp} disappeared since step 1"; return 1; }
    _tsha="$(guard_sha256 "${_tp}")" \
        || { guard_fail "${_n}: hashing the live link target failed"; return 1; }
    [[ "${_tsha}" == "${_msha}" ]] \
        || { guard_fail "${_n}: link target ${_tp} changed since step 1"; return 1; }
}

_cfgbk_revalidate_symlink() {
    local _n="$1" _p="$2" _bp="$3" _blink _plink _mlink _tp _tsha
    [[ "$(guard_path_type "${_bp}")" == symlink ]] \
        || { guard_fail "${_n}: the backup did not preserve the symlink"; return 1; }
    [[ "$(guard_path_type "${_p}")" == symlink ]] \
        || { guard_fail "${_n}: live config is no longer a symlink"; return 1; }
    _blink="$(readlink -- "${_bp}")" \
        || { guard_fail "${_n}: cannot read the backup link"; return 1; }
    _plink="$(readlink -- "${_p}")" \
        || { guard_fail "${_n}: cannot read the live link"; return 1; }
    _mlink="$(guard_field "${CFGBK_B}" "${_n}.link")" \
        || { guard_fail "${_n}: the manifest records no link target"; return 1; }
    [[ "${_blink}" == "${_mlink}" ]] \
        || { guard_fail "${_n}: backup link target differs from the manifest"; return 1; }
    [[ "${_plink}" == "${_mlink}" ]] \
        || { guard_fail "${_n}: live link target changed since step 1"; return 1; }
    _tp="$(guard_field "${CFGBK_B}" "${_n}.tpath")" \
        || { guard_fail "${_n}: the manifest records no link-target path"; return 1; }
    [[ -n "${_tp}" ]] \
        || { guard_fail "${_n}: the manifest records an empty link-target path"; return 1; }
    _tsha="$(guard_field "${CFGBK_B}" "${_n}.tsha")" || return 1
    if [[ -z "${_tsha}" ]]; then
        _cfgbk_missing_link_target "${_p}" \
            || { guard_fail "${_n}: manifest recorded a dangling link but it resolves now"; return 1; }
        return 0
    fi
    _cfgbk_revalidate_target "${_n}" "${_tp}"
}

_cfgbk_revalidate_absent() {
    local _n="$1" _p="$2" _bp="$3" _state="$4" _d
    _d="$(cfgbk_dir_of "${_n}")" || return 1
    { [[ ! -e "${_bp}" ]] && [[ ! -L "${_bp}" ]]; } \
        || { guard_fail "${_n}: manifest says ${_state} but a backup file exists"; return 1; }
    if [[ "${_state}" == absent-file ]]; then
        if [[ -n "${_d}" ]]; then
            [[ -d "${_d}" ]] \
                || { guard_fail "${_n}: config dir vanished since step 1"; return 1; }
        fi
        [[ "$(guard_path_type "${_p}")" == absent ]] \
            || { guard_fail "${_n}: a config appeared since step 1"; return 1; }
        return 0
    fi
    [[ -n "${_d}" ]] \
        || { guard_fail "${_n}: manifest says absent-dir, but ${_n} has no directory worktool owns"; return 1; }
    [[ ! -e "${_d}" ]] \
        || { guard_fail "${_n}: config dir appeared since step 1"; return 1; }
}

cfgbk_revalidate() {
    local _n _p _bp _s
    [[ -f "${CFGBK_B}/manifest" ]] \
        || { guard_fail "no published manifest at ${CFGBK_B}/manifest -- step 1 did not finish; nothing applied"; return 1; }
    [[ ! -e "${CFGBK_B}/manifest.partial" ]] \
        || { guard_fail "${CFGBK_B}/manifest.partial still present -- step 1 is half-done"; return 1; }
    cfgbk_states_ok "${CFGBK_B}/manifest" || return 1
    for _n in "${CFGBK_NAMES[@]}"; do
        _p="$(cfgbk_file_of "${_n}")" || return 1
        _bp="${CFGBK_B}/${_n}.config"
        _s="$(guard_field "${CFGBK_B}" "${_n}")" \
            || { guard_fail "${_n}: cannot read the manifest state"; return 1; }
        case "${_s}" in
            regular) _cfgbk_revalidate_regular "${_n}" "${_p}" "${_bp}" || return 1 ;;
            symlink) _cfgbk_revalidate_symlink "${_n}" "${_p}" "${_bp}" || return 1 ;;
            absent-file | absent-dir)
                _cfgbk_revalidate_absent "${_n}" "${_p}" "${_bp}" "${_s}" || return 1
                ;;
            *) guard_fail "${_n}: unknown manifest state '${_s}'"; return 1 ;;
        esac
    done
    return 0
}

# Check the complete backup before restore touches any live path. Unlike
# cfgbk_revalidate, live files may legitimately differ after acceptance.
# The backup must not be modified concurrently between this check and restore.
_cfgbk_restore_field() {
    local _key="$1" _count _pattern
    _pattern="${_key//./\\.}"
    _count="$(guard_count_lines "${CFGBK_B}/manifest" "^${_pattern}=")" || return 1
    [[ "${_count}" -eq 1 ]] || { guard_fail "${_key}: manifest field is missing or duplicated"; return 1; }
    guard_field "${CFGBK_B}" "${_pattern}"
}

# Only paths the backup traversal could record are eligible for restore.
_cfgbk_recorded_absent_dir() {
    local _entry
    while IFS= read -r -d '' _entry; do
        [[ "${_entry}" == "$1" ]] && return 0
    done <"${CFGBK_B}/absent-directories"
    return 1
}

_cfgbk_restore_dir_allowed() {
    local _dir="$1" _path _parent _root _kind _i
    [[ "${_dir}" == /* && "${_dir}" != / ]] || return 1
    for _i in "${!_restore_paths[@]}"; do
        _path="${_restore_paths[${_i}]}"
        _kind="${_restore_kinds[${_i}]}"
        _parent="${_path%/*}"
        _root="$(_cfgbk_parent_root "${_parent}" "${_kind}")" || return 1
        while [[ -n "${_parent}" && "${_parent}" != / ]]; do
            [[ "${_dir}" == "${_parent}" ]] && return 0
            if [[ "${_parent}" == "${_root}" ]]; then
                # Missing config chains may include the first existing parent
                # above the root. External link targets never record these.
                [[ "${_kind}" == no ]] || break
                while _cfgbk_recorded_absent_dir "${_parent}"; do
                    _parent="${_parent%/*}"
                    [[ -n "${_parent}" && "${_parent}" != / ]] || break
                    [[ "${_dir}" == "${_parent}" ]] && return 0
                done
                break
            fi
            _parent="${_parent%/*}"
        done
    done
    return 1
}

_cfgbk_restore_dirs_preflight() {
    local _p="" _mtime _previous="" _seen_path _seen_time _i _n _sha _expected
    local LC_ALL=C
    local -a _absent=() _recorded_dirs=() _recorded_times=()
    [[ -f "${CFGBK_B}/directories" && ! -L "${CFGBK_B}/directories" && -s "${CFGBK_B}/directories" ]] || return 1
    [[ -f "${CFGBK_B}/absent-directories" && ! -L "${CFGBK_B}/absent-directories" ]] || return 1
    for _n in directories absent-directories; do
        _expected="$(_cfgbk_restore_field "${_n}.sha")" || return 1
        _sha="$(guard_sha256 "${CFGBK_B}/${_n}")" || return 1
        [[ "${_sha}" == "${_expected}" ]] || return 1
    done
    while IFS= read -r -d '' _p; do
        _cfgbk_restore_dir_allowed "${_p}" || return 1
        if [[ -n "${_previous}" ]]; then
            [[ "${_previous}" > "${_p}" ]] || return 1
        fi
        _previous="${_p}"
        _absent+=("${_p}")
    done <"${CFGBK_B}/absent-directories"
    [[ -z "${_p}" ]] || return 1
    _p=""
    while IFS= read -r -d '' _p; do
        IFS= read -r -d '' _mtime || return 1
        _cfgbk_restore_dir_allowed "${_p}" || return 1
        [[ -d "${_p}" && -n "${_mtime}" ]] || return 1
        date -d "${_mtime}" +%s >/dev/null 2>&1 || return 1
        for _seen_path in "${_absent[@]}"; do [[ "${_p}" != "${_seen_path}" ]] || return 1; done
        for _i in "${!_recorded_dirs[@]}"; do
            _seen_path="${_recorded_dirs[${_i}]}"; _seen_time="${_recorded_times[${_i}]}"
            [[ "${_p}" != "${_seen_path}" || "${_mtime}" == "${_seen_time}" ]] || return 1
        done
        _recorded_dirs+=("${_p}"); _recorded_times+=("${_mtime}")
    done <"${CFGBK_B}/directories"
    [[ -z "${_p}" ]] || return 1
}

_cfgbk_restore_metadata_ok() {
    local _mode _mtime
    _mode="$(stat -c %a -- "$1")" || return 1
    [[ "${_mode}" =~ ^[0-7]{3,4}$ ]] || return 1
    _mtime="$(stat -c %y -- "$1")" || return 1
    [[ -n "${_mtime}" ]] || return 1
    date -d "${_mtime}" +%s >/dev/null 2>&1
}

cfgbk_restore_preflight() {
    local _n _s _bp _sha _expected _link _target _live _resolved _dir _cwd _root _count _init_path="" _restore_cache_root=""
    local -a _restore_paths=() _restore_kinds=()
    local -A _validated_paths=()
    CFGBK_RESTORE_INIT_LOG=""
    CFGBK_RESTORE_PATHS=()
    [[ -f "${CFGBK_B}/manifest" && ! -L "${CFGBK_B}/manifest" ]] \
        || { guard_fail "no trustworthy published manifest"; return 1; }
    [[ ! -e "${CFGBK_B}/manifest.partial" && ! -L "${CFGBK_B}/manifest.partial" ]] \
        || { guard_fail "backup manifest is incomplete"; return 1; }
    _expected="$(_cfgbk_restore_field backup.version)" || { guard_fail "backup lacks path metadata; preserve it and inspect or restore manually"; return 1; }
    [[ "${_expected}" == 2 ]] || { guard_fail "unsupported backup version; preserve it and inspect or restore manually"; return 1; }
    cfgbk_states_ok "${CFGBK_B}/manifest" || return 1
    for _n in "${CFGBK_NAMES[@]}"; do
        _s="$(_cfgbk_restore_field "${_n}")" || return 1
        _bp="${CFGBK_B}/${_n}.config"
        _live="$(cfgbk_file_of "${_n}")" || return 1
        _count="$(guard_count_lines "${CFGBK_B}/manifest" "^${_n}\.path=")" || return 1
        [[ "${_count}" -eq 1 ]] || { guard_fail "${_n}: backup lacks path metadata; preserve it and inspect or restore manually"; return 1; }
        if [[ "${_n}" != init-log ]]; then
            _expected="$(_cfgbk_restore_field "${_n}.path")" || return 1
            _resolved="$(readlink -m -- "${_live%/*}")" || return 1
            [[ "${_resolved}/${_live##*/}" == "${_expected}" ]] || { guard_fail "${_n}: live path changed since backup"; return 1; }
        fi
        if [[ "${_n}" == init-log ]]; then
            _count="$(guard_count_lines "${CFGBK_B}/manifest" '^backup\.cwd=')" || return 1
            if [[ "${_count}" -gt 0 ]]; then
                _cwd="$(_cfgbk_restore_field backup.cwd)" || return 1
                _root="$(_cfgbk_restore_field init-log.root)" || return 1
                _init_path="$(_cfgbk_restore_field init-log.path)" || return 1
                [[ "${_cwd}" == /* && -n "${_root}" && "${_root}" != /* ]] || { guard_fail "invalid recorded cache root"; return 1; }
                _restore_cache_root="$(readlink -m -- "${_cwd}/${_root}")" || return 1
                _resolved="$(readlink -m -- "${_restore_cache_root}/worktool")" || return 1
                _resolved="${_resolved}/${BOX}-init.log"
                [[ "${_resolved}" == "${_init_path}" ]] || { guard_fail "init-log backup path mismatch"; return 1; }
                _live="${_init_path}"
            elif [[ -n "${XDG_CACHE_HOME:-}" && "${XDG_CACHE_HOME}" != /* ]]; then
                guard_fail "relative cache backup lacks its original working directory"
                return 1
            else
                _count="$(guard_count_lines "${CFGBK_B}/manifest" '^init-log\.path=')" || return 1
                if [[ "${_count}" -gt 0 ]]; then
                    _expected="$(_cfgbk_restore_field init-log.path)" || return 1
                    _resolved="$(readlink -m -- "${_live%/*}")" || return 1
                    [[ "${_resolved}/${_live##*/}" == "${_expected}" ]] || { guard_fail "init-log: live path changed since backup"; return 1; }
                fi
            fi
        fi
        _resolved="$(readlink -m -- "${_live%/*}")" || return 1
        _restore_paths+=("${_resolved}/${_live##*/}")
        _validated_paths["${_n}"]="${_resolved}/${_live##*/}"
        _restore_kinds+=(no)
        case "${_s}" in
            regular)
                [[ "$(guard_path_type "${_bp}")" == regular ]] || { guard_fail "${_n}: invalid backup file"; return 1; }
                _cfgbk_restore_metadata_ok "${_bp}" || { guard_fail "${_n}: invalid backup metadata"; return 1; }
                _expected="$(_cfgbk_restore_field "${_n}.sha")" || return 1
                _sha="$(guard_sha256 "${_bp}")" || return 1
                [[ "${_sha}" == "${_expected}" ]] || { guard_fail "${_n}: backup checksum mismatch"; return 1; }
                ;;
            symlink)
                [[ "$(guard_path_type "${_bp}")" == symlink ]] || { guard_fail "${_n}: invalid backup link"; return 1; }
                _cfgbk_restore_metadata_ok "${_bp}" || { guard_fail "${_n}: invalid link metadata"; return 1; }
                _link="$(readlink -- "${_bp}")" || return 1
                _expected="$(_cfgbk_restore_field "${_n}.link")" || return 1
                [[ "${_link}" == "${_expected}" ]] || { guard_fail "${_n}: backup link mismatch"; return 1; }
                _target="$(_cfgbk_restore_field "${_n}.tpath")" || return 1
                [[ "${_target}" == /* ]] || { guard_fail "${_n}: invalid link target path"; return 1; }
                if [[ "${_link}" == /* ]]; then
                    _resolved="$(readlink -m -- "${_link}")" || return 1
                else
                    _resolved="$(readlink -m -- "${_live%/*}/${_link}")" || return 1
                fi
                [[ "${_resolved}" == "${_target}" ]] || { guard_fail "${_n}: link target path mismatch"; return 1; }
                _restore_paths+=("${_target}")
                _restore_kinds+=(yes)
                _expected="$(_cfgbk_restore_field "${_n}.tsha")" || return 1
                if [[ -n "${_expected}" ]]; then
                    [[ "$(guard_path_type "${CFGBK_B}/${_n}.target")" == regular ]] || { guard_fail "${_n}: invalid backup target"; return 1; }
                    _cfgbk_restore_metadata_ok "${CFGBK_B}/${_n}.target" || { guard_fail "${_n}: invalid target metadata"; return 1; }
                    _sha="$(guard_sha256 "${CFGBK_B}/${_n}.target")" || return 1
                    [[ "${_sha}" == "${_expected}" ]] || { guard_fail "${_n}: backup target checksum mismatch"; return 1; }
                else
                    [[ ! -e "${CFGBK_B}/${_n}.target" && ! -L "${CFGBK_B}/${_n}.target" ]] \
                        || { guard_fail "${_n}: unexpected backup target"; return 1; }
                fi
                ;;
            absent-file | absent-dir)
                if [[ "${_s}" == absent-dir ]]; then
                    _dir="$(cfgbk_dir_of "${_n}")" || return 1
                    [[ -n "${_dir}" ]] || { guard_fail "${_n}: no owned directory"; return 1; }
                fi
                [[ ! -e "${_bp}" && ! -L "${_bp}" ]] || { guard_fail "${_n}: unexpected backup file"; return 1; }
                ;;
            *) guard_fail "${_n}: invalid manifest state"; return 1 ;;
        esac
    done
    _cfgbk_restore_dirs_preflight || { guard_fail "invalid backup directory metadata"; return 1; }
    for _n in "${CFGBK_NAMES[@]}"; do
        CFGBK_RESTORE_PATHS["${_n}"]="${_validated_paths[${_n}]}"
    done
    export CFGBK_RESTORE_INIT_LOG="${_init_path}"
}

# --- step 3: restore ---------------------------------------------------------

_cfgbk_same_file() {
    local _p="$1" _bp="$2" _mode _bmode _type _link _blink
    _type="$(guard_path_type "${_bp}")"
    [[ "$(guard_path_type "${_p}")" == "${_type}" ]] || return 1
    _mode="$(stat -c %a -- "${_p}")" || return 1
    _bmode="$(stat -c %a -- "${_bp}")" || return 1
    [[ "${_mode}" == "${_bmode}" ]] || return 1
    case "${_type}" in
        regular) cmp -s -- "${_p}" "${_bp}" ;;
        symlink)
            _link="$(readlink -- "${_p}" || exit 1; printf '.')" || return 1
            _blink="$(readlink -- "${_bp}" || exit 1; printf '.')" || return 1
            [[ "${_link}" == "${_blink}" ]]
            ;;
        *) return 1 ;;
    esac
}

_cfgbk_restore_mtime() {
    local _p="$1" _bp="$2" _mtime _got
    # stat and touch -h operate on the link itself, including dangling links.
    _mtime="$(stat -c %y -- "${_bp}")" \
        || { guard_fail "cannot read backup mtime: ${_bp}"; return 1; }
    _got="$(stat -c %y -- "${_p}")" \
        || { guard_fail "cannot read restored mtime: ${_p}"; return 1; }
    if [[ "${_got}" != "${_mtime}" ]]; then
        touch -h -m -d "${_mtime}" -- "${_p}" \
            || { guard_fail "cannot restore file mtime: ${_p}"; return 1; }
        _got="$(stat -c %y -- "${_p}")" \
            || { guard_fail "cannot verify restored mtime: ${_p}"; return 1; }
    fi
    [[ "${_got}" == "${_mtime}" ]] \
        || { guard_fail "restored file mtime mismatch: ${_p}"; return 1; }
}

_cfgbk_restore_copy() {
    local _p="$1" _bp="$2"
    if _cfgbk_same_file "${_p}" "${_bp}"; then
        _cfgbk_restore_mtime "${_p}" "${_bp}"
        return
    fi
    # Clear first: never write through a live symlink, including target paths.
    rm -f -- "${_p}" || { guard_fail "cannot clear ${_p}"; return 1; }
    cp -a -- "${_bp}" "${_p}" || { guard_fail "restore copy failed: ${_p}"; return 1; }
    _cfgbk_same_file "${_p}" "${_bp}" \
        || { guard_fail "restored type, content, mode or link mismatch: ${_p}"; return 1; }
    _cfgbk_restore_mtime "${_p}" "${_bp}"
}

_cfgbk_restore_link() {
    local _n="$1" _p="$2" _plink _mlink _tp _sha _msha
    _plink="$(readlink -- "${_p}")" \
        || { guard_fail "${_n}: cannot read the restored link"; return 1; }
    _mlink="$(guard_field "${CFGBK_B}" "${_n}.link")" \
        || { guard_fail "${_n}: the manifest records no link target"; return 1; }
    [[ "${_plink}" == "${_mlink}" ]] \
        || { guard_fail "${_n}: restored link points at ${_plink}"; return 1; }
    _tp="$(guard_field "${CFGBK_B}" "${_n}.tpath")" \
        || { guard_fail "${_n}: the manifest records no link-target path"; return 1; }
    [[ -n "${_tp}" ]] \
        || { guard_fail "${_n}: the manifest records an empty link-target path"; return 1; }
    _msha="$(guard_field "${CFGBK_B}" "${_n}.tsha")" \
        || { guard_fail "${_n}: the manifest records no link-target checksum"; return 1; }
    if [[ -z "${_msha}" ]]; then
        rm -f -- "${_tp}" \
            || { guard_fail "${_n}: cannot remove originally absent link target ${_tp}"; return 1; }
        _cfgbk_missing_link_target "${_p}" \
            || { guard_fail "${_n}: cannot verify the restored link is dangling"; return 1; }
        [[ ! -e "${_tp}" && ! -L "${_tp}" ]] \
            || { guard_fail "${_n}: originally absent link target ${_tp} still present"; return 1; }
        return 0
    fi
    _cfgbk_restore_copy "${_tp}" "${CFGBK_B}/${_n}.target" || return 1
    _sha="$(guard_sha256 "${_tp}")" \
        || { guard_fail "${_n}: hashing the restored link target failed"; return 1; }
    [[ "${_sha}" == "${_msha}" ]] \
        || { guard_fail "${_n}: link target ${_tp} not restored byte for byte"; return 1; }
}

_cfgbk_restore_file() {
    local _n="$1" _p="$2" _bp="$3" _s="$4" _d="$5" _t _sha _msha
    if [[ -n "${_d}" ]]; then
        mkdir -p -- "${_d}" \
            || { guard_fail "${_n}: cannot recreate ${_d}"; return 1; }
    fi
    _cfgbk_restore_copy "${_p}" "${_bp}" || return 1
    _t="$(guard_path_type "${_p}")"
    [[ "${_t}" == "${_s}" ]] \
        || { guard_fail "${_n}: restored as ${_t}, expected ${_s}"; return 1; }
    if [[ "${_s}" == symlink ]]; then
        _cfgbk_restore_link "${_n}" "${_p}"
        return
    fi
    _sha="$(guard_sha256 "${_p}")" \
        || { guard_fail "${_n}: hashing the restored config failed"; return 1; }
    _msha="$(guard_field "${CFGBK_B}" "${_n}.sha")" \
        || { guard_fail "${_n}: the manifest records no checksum"; return 1; }
    [[ "${_sha}" == "${_msha}" ]] \
        || { guard_fail "${_n}: restored content checksum mismatch"; return 1; }
}

cfgbk_restore_one() {
    local _n="$1" _p _bp="${CFGBK_B}/$1.config" _s _d
    _p="$(cfgbk_file_of "${_n}")" || return 1
    _d="$(cfgbk_dir_of "${_n}")" || return 1
    _s="$(guard_field "${CFGBK_B}" "${_n}")" \
        || { guard_fail "${_n}: cannot read the manifest state"; return 1; }
    case "${_s}" in
        regular | symlink) _cfgbk_restore_file "${_n}" "${_p}" "${_bp}" "${_s}" "${_d}" ;;
        absent-file)
            rm -f -- "${_p}" || { guard_fail "${_n}: cannot remove ${_p}"; return 1; }
            [[ "$(guard_path_type "${_p}")" == absent ]] \
                || { guard_fail "${_n}: ${_p} still present"; return 1; }
            ;;
        absent-dir)
            [[ -n "${_d}" ]] \
                || { guard_fail "${_n}: manifest says absent-dir, but ${_n} has no directory worktool owns"; return 1; }
            rm -f -- "${_p}" || { guard_fail "${_n}: cannot remove ${_p}"; return 1; }
            if ! rmdir -- "${_d}" 2>/dev/null; then
                : # Already absent is valid; the path check below decides.
            fi
            [[ ! -e "${_d}" ]] \
                || { guard_fail "${_n}: ${_d} still present (not empty?)"; return 1; }
            ;;
        *) guard_fail "${_n}: unknown manifest state '${_s}'"; return 1 ;;
    esac
}

# --- The user's own content --------------------------------------------------
#
# A managed file belongs to the USER; `just box setup` only rents a block
# inside it. Nothing else in 5.2 can tell "replaced the managed block in
# place" from "overwrote the whole file with the managed block": the block is
# there either way, `status` says `present` either way, every exit code is 0
# either way - and the second one has just deleted the configuration the
# maintainer came with. On the real machine there is no seeding to compare
# against, so the reference is the BACKUP step 1 published: what the file
# held outside every managed block before anything was applied.

# Print the lines of file $1 that lie OUTSIDE every managed block, preserving
# whether the final line has a newline. Returns 1
# when the file cannot be read - never an empty answer, which would certify
# an unreadable file as "the user had nothing".
cfgbk_user_lines() {
    local _f="$1" _line _newline _skip=0
    [[ -f "${_f}" && -r "${_f}" ]] || return 1
    while :; do
        _newline=$'\n'
        if ! IFS= read -r _line; then
            [[ -n "${_line}" ]] || break
            _newline=""
        fi
        if [[ "${_line}" == "${CFGBK_BLOCK_BEGIN}" ]]; then
            _skip=1
            continue
        fi
        if [[ "${_line}" == "${CFGBK_BLOCK_END}" ]]; then
            _skip=0
            continue
        fi
        [[ "${_skip}" -eq 1 ]] && continue
        printf '%s%s' "${_line}" "${_newline}"
    done <"${_f}"
    return 0
}

# What the user's own lines of $1 were when step 1 ran, read from the backup.
# A symlinked config is judged by the file BEHIND it, which is the copy that
# holds the content; the absent states had no content at all.
_cfgbk_user_reference() {
    local _n="$1" _s _tsha
    _s="$(guard_field "${CFGBK_B}" "${_n}")" || return 1
    case "${_s}" in
        regular) cfgbk_user_lines "${CFGBK_B}/${_n}.config" ;;
        symlink)
            _tsha="$(guard_field "${CFGBK_B}" "${_n}.tsha")" || return 1
            [[ -n "${_tsha}" ]] || return 0
            cfgbk_user_lines "${CFGBK_B}/${_n}.target"
            ;;
        absent-file | absent-dir) return 0 ;;
        *) return 1 ;;
    esac
}

# The user's own lines of live path $1 now. A file the product created where
# there was none holds no user content, which is what an absent path answers.
_cfgbk_user_live() {
    [[ -e "$1" ]] || return 0
    cfgbk_user_lines "$1"
}

CFGBK_USER_STATE=""
# Once compose has run, a gained final newline is product-caused, not loss
# of user content: compose prints every user line, wherever the block sits.
# A live managed block permits only that gain; other byte changes still fail.
_cfgbk_user_has_managed_block() {
    awk -v b="${CFGBK_BLOCK_BEGIN}" -v e="${CFGBK_BLOCK_END}" '
        $0 == b { inside = 1; next }
        $0 == e && inside { found = 1 }
        END { exit !found }
    ' "$1"
}

_cfgbk_user_state() {
    local _n="$1" _p _want _got
    CFGBK_USER_STATE="UNREADABLE"
    _p="$(cfgbk_file_of "${_n}")" || return 1
    # A sentinel keeps command substitution from stripping trailing newlines.
    # Preserve read failures before printing it, even when errexit is disabled.
    _want="$(_cfgbk_user_reference "${_n}" || exit 1; printf '.')" \
        || { guard_fail "${_n}: cannot read what the backup recorded of the user's own content"; return 1; }
    _got="$(_cfgbk_user_live "${_p}" || exit 1; printf '.')" \
        || { guard_fail "${_n}: cannot read ${_p} to check the user's own content survived"; return 1; }
    _want="${_want%.}" _got="${_got%.}"
    if [[ "${_got}" == "${_want}" ]]; then
        CFGBK_USER_STATE="intact"
        return 0
    fi
    if [[ -n "${_want}" && "${_want}" != *$'\n' && "${_got}" == "${_want}"$'\n' ]] \
        && _cfgbk_user_has_managed_block "${_p}"; then
        CFGBK_USER_STATE="intact"
        return 0
    fi
    CFGBK_USER_STATE="LOST"
    # Shell-escaped content makes blank lines and final newlines visible.
    printf -v _want '%q' "${_want}"
    printf -v _got '%q' "${_got}"
    guard_fail "${_n}: ${_p} lost content the user had before this run.
Outside the managed block it must still hold exactly what the backup recorded:
${_want}
--- it holds ---
${_got}
---"
    return 1
}

# Print `user-content <when>: <label>=<state> ...` for every user-owned
# managed file and fail unless each is `intact`.
cfgbk_report_user_content() {
    local _when="$1" _n _bad=0 _out="" _label
    for _n in "${CFGBK_USER_NAMES[@]}"; do
        _cfgbk_user_state "${_n}" || _bad=1
        _label="$(cfgbk_label_of "${_n}")" || return 1
        _out="${_out} ${_label}=${CFGBK_USER_STATE}"
    done
    printf 'user-content %s:%s\n' "${_when}" "${_out}"
    return "${_bad}"
}

# Confirm a missing link target through its deepest existing ancestor.
# Stop at symlinks too: unresolved loops must remain read failures.
_cfgbk_missing_link_target() {
    local _target _ancestor
    _target="$(readlink -m -- "$1")" || return 1
    [[ "${_target}" == /* ]] || return 1
    [[ ! -e "${_target}" && ! -L "${_target}" ]] || return 1
    _ancestor="${_target%/*}"
    _ancestor="${_ancestor:-/}"
    while [[ ! -e "${_ancestor}" && ! -L "${_ancestor}" ]]; do
        _ancestor="${_ancestor%/*}"
        _ancestor="${_ancestor:-/}"
    done
    # Resolving with -e also checks traversal through all earlier ancestors.
    readlink -e -- "${_ancestor}" >/dev/null || return 1
    [[ -d "${_ancestor}" && -x "${_ancestor}" ]]
}

# Report managed blocks in every user-owned managed file. Existing blocks
# belong to the pre-run baseline; cfgbk_restore_one verifies its checksum.
# A failed read is not a zero count and must still fail the item.
# Absent paths and dangling symlinks have no content to count.
cfgbk_report_blocks() {
    local _n _f _c _b=0
    for _n in "${CFGBK_USER_NAMES[@]}"; do
        if ! _f="$(cfgbk_file_of "${_n}")"; then
            printf 'blocks=-1\n'
            return 1
        fi
        if [[ ! -e "${_f}" ]]; then
            [[ -L "${_f}" ]] || continue
            # A failed stat can mean EACCES, not just missing directories.
            if _cfgbk_missing_link_target "${_f}"; then continue; fi
        fi
        _c="$(guard_count_lines "${_f}" 'BEGIN worktool managed block')" || {
            printf 'blocks=-1\n'
            guard_fail "cannot read ${_f} -- blocks= is not trustworthy"
            return 1
        }
        _b=$((_b + _c))
    done
    printf 'blocks=%s\n' "${_b}"
    return 0
}

_cfgbk_count_leftover_dirs() {
    local _p _n _d _rc _count=0
    local -A _dirs=()
    if [[ -e "${CFGBK_B}/absent-directories" ]]; then
        while IFS= read -r -d '' _p; do
            _dirs["${_p}"]=1
        done <"${CFGBK_B}/absent-directories" || return 1
        [[ -z "${_p}" ]] || return 1
    fi
    # Include legacy absent-dir manifests, counting shared paths only once.
    for _n in "${CFGBK_NAMES[@]}"; do
        _d="$(cfgbk_dir_of "${_n}")" || return 1
        [[ -n "${_d}" ]] || continue
        _rc=0
        grep -qx -- "${_n}=absent-dir" "${CFGBK_B}/manifest" || _rc=$?
        [[ "${_rc}" -le 1 ]] \
            || { guard_fail "cannot read ${CFGBK_B}/manifest -- leftover-dirs= is not trustworthy"; return 1; }
        [[ "${_rc}" -eq 0 ]] || continue
        _d="$(readlink -m -- "${_d}")" || return 1
        _dirs["${_d}"]=1
    done
    for _p in "${!_dirs[@]}"; do
        if [[ -e "${_p}" || -L "${_p}" ]]; then _count=$((_count + 1)); fi
    done
    printf '%s\n' "${_count}"
}

# Print `leftover-dirs=N` and fail unless N is 0. Missing parent chains and
# legacy absent-dir entries describe a set of paths, even for shared dirs.
cfgbk_report_leftover_dirs() {
    local _lo
    _lo="$(_cfgbk_count_leftover_dirs)" \
        || { guard_fail "cannot read directory backup -- leftover-dirs= is not trustworthy"; return 1; }
    printf 'leftover-dirs=%s\n' "${_lo}"
    [[ "${_lo}" -eq 0 ]] \
        || { guard_fail "directories that did not exist before are still there"; return 1; }
}
