#!/usr/bin/env bash
# lib/link.sh - link user config into the box HOME (issue #199, ADR 0002
# decision 3).
#
# The box has its own HOME (ADR 0002), so the user config the in-box git,
# gh and ssh need is not there. It is brought in with SYMLINKS ONLY: the
# host copy stays the one and only copy - nothing is copied and no host
# file is ever modified. Each entry becomes
#   <box home>/<path> -> $HOME/<path>
# an ABSOLUTE link: distrobox mounts the host HOME at the same path inside
# the box, so the link resolves there too.
#
# Entries (HOME-relative paths):
#   default  .gitconfig .gnupg .config/gh and individual herdr settings
#            (no .ssh: ADR-0026 decision 4, issue #1130; `link=.ssh` opts in)
#   extra    one `link=<path>` line each in the state file
#            (lib/config.sh); `~/` and an absolute path
#            under $HOME are accepted, anything outside HOME or holding a
#            `..` component is warned about and skipped.
#
# Rules: an existing entry in the box HOME (file, directory or a foreign
# symlink, dangling or not) is NEVER overwritten - [WARN] and skip. Nothing
# is ever written outside the box HOME: the box HOME itself, or a parent
# directory of an entry in it, that is a symlink (or not a directory) is
# never followed - [WARN] and skip. A
# missing host source is skipped (no dangling link is made). Every entry is
# logged on stderr (lib/log.sh); stdout carries data only.
#
# The box HOME is the caller's: script/box/assemble.sh passes the one it
# resolved and recorded (lib/home.sh, issue #198), script/box/status.sh the
# recorded one. A box whose HOME is the host HOME already sees the user
# config, so there is nothing to link.
#
# Public API:
#   link_defaults                  -> the default entries, one per line
#   link_herdr_mount_sources       -> safe, existing shared herdr entries
#   link_normalize <entry>         -> the HOME-relative path, or return 1
#   link_entries                   -> defaults + `link=` entries, deduped
#   link_legacy <box_home>         -> old default links (.ssh) still in the box HOME
#   link_state <rel> <box_home>    -> linked | missing-source | unsafe-source | blocked | absent
#   link_check_herdr_home <box_home> -> 1 when an existing path would share runtime state
#   link_apply <box_home>          -> make the links; 1 when one could not be made
#
# This is a library: it defines functions and must be sourced, not executed.
# The caller sources lib/log.sh (for log_info / log_warn / log_error); this
# file sources lib/config.sh (same dir) to read the state file's link= lines.

# shellcheck source-path=SCRIPTDIR
_LINK_LIB_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck source=./config.sh
source "${_LINK_LIB_DIR}/config.sh"

# The default user config, one HOME-relative path per line.
link_defaults() {
    printf '%s\n' .gitconfig .gnupg .config/gh
    _link_herdr_defaults
}

_link_herdr_defaults() {
    printf '%s\n' .config/herdr/{config.toml,status.sh,lib_stat.sh,shell,plugins}
}

# Print each former default entry that is no longer an entry but still sits
# in box HOME $1 as OUR link ($HOME/<rel>): an old default link (issue #1130
# dropped .ssh from the defaults). It is reported, never removed.
link_legacy() {
    local _box_home="$1" _rel=.ssh _entries
    _entries="$(link_entries 2>/dev/null)"
    if ! grep -qxF -- "${_rel}" <<<"${_entries}" \
        && [[ -L "${_box_home}/${_rel}" && "$(readlink -- "${_box_home}/${_rel}")" == "${HOME}/${_rel}" ]]; then
        printf '%s\n' "${_rel}"
    fi
    return 0
}

# Print entry $1 as a clean HOME-relative path: a leading `~/` or `$HOME/`
# is removed, trailing slashes are dropped. Returns 1 (printing nothing)
# for an empty or blank path, one outside HOME, or one with a `..` component.
link_normalize() {
    local _e="$1"
    if [[ "${_e}" == \~/* ]]; then
        _e="${_e#\~/}"
    elif [[ "${_e}" == "${HOME}/"* ]]; then
        _e="${_e#"${HOME}/"}"
    fi
    while [[ "${_e}" == *//* ]]; do _e="${_e/\/\//\/}"; done
    while [[ "${_e}" == */ ]]; do _e="${_e%/}"; done
    [[ "${_e}" =~ [^[:space:]] && "${_e}" != \~ && "${_e}" != /* ]] || return 1
    case "/${_e}/" in
        */../*|*/./*) return 1 ;;
    esac
    printf '%s\n' "${_e}"
}

# The entries to link: the defaults, then each valid `link=` line of the
# state file, each once, in that order. An invalid line is warned about.
link_entries() {
    local _raw _rel
    local -A _seen=()
    while IFS= read -r _raw; do
        if ! _rel="$(link_normalize "${_raw}")"; then
            config_log warn "link: '${_raw}' in " " is not a path under \$HOME - skipped"
            continue
        fi
        case "${_rel}" in
            .config/herdr/config.toml|.config/herdr/status.sh|.config/herdr/lib_stat.sh|.config/herdr/shell|.config/herdr/plugins) ;;
            .config|.config/herdr|.config/herdr/*|.local|.local/state|.local/state/herdr|.local/state/herdr/*)
                config_log warn "link: '${_rel}' in " " would expose herdr state that is private to the box - skipped"
                continue ;;
        esac
        [[ -z "${_seen[${_rel}]:-}" ]] || continue
        _seen[${_rel}]=1
        printf '%s\n' "${_rel}"
    done < <(link_defaults; config_get_all link)
}

# Return 0, printing it, when box HOME $2 itself or a parent directory of
# entry $1 (HOME-relative) inside it is a symlink or exists as something
# other than a directory: following it could create the link outside the
# box HOME (mkdir -p and ln -s both follow a symlinked directory).
_link_parent_unsafe() {
    local _dir="$2" _part
    local -a _parts
    # A trailing slash would make -L test the symlink's target instead.
    while [[ "${_dir}" == ?*/ ]]; do _dir="${_dir%/}"; done
    IFS=/ read -r -a _parts <<<"$1"
    for _part in "" "${_parts[@]:0:${#_parts[@]}-1}"; do
        _dir="${_dir}${_part:+/${_part}}"
        if [[ -L "${_dir}" || (-e "${_dir}" && ! -d "${_dir}") ]]; then
            printf '%s\n' "${_dir}"
            return 0
        fi
    done
    return 1
}

# A prior link= may already have linked runtime state. Check before create
# so assemble never reports success with such a HOME or removes user files.
link_check_herdr_home() {
    local _box_home="$1" _path _unsafe
    if _unsafe="$(_link_parent_unsafe .config/herdr/sessions/herdr.sock "${_box_home}")" \
        || _unsafe="$(_link_parent_unsafe .local/state/herdr/client/endpoints.json "${_box_home}")"; then
        log_error "link: private herdr directory required at ${_unsafe}; resolve the existing path before assembling"
        return 1
    fi
    for _path in .config/herdr/herdr.sock .config/herdr/herdr-client.sock .config/herdr/plugins.json; do
        if [[ -L "${_box_home}/${_path}" ]]; then
            log_error "link: private herdr state required at ${_box_home}/${_path}; resolve the existing symlink before assembling"
            return 1
        fi
    done
    for _path in .config/herdr/sessions .local/state/herdr/client; do
        [[ -d "${_box_home}/${_path}" ]] || continue
        if ! _unsafe="$(find "${_box_home}/${_path}" -type l -print -quit)"; then
            log_error "link: could not inspect private herdr state under ${_box_home}/${_path}"
            return 1
        fi
        if [[ -n "${_unsafe}" ]]; then
            log_error "link: private herdr state required at ${_unsafe}; resolve the existing symlink before assembling"
            return 1
        fi
    done
}

# Walk the path from host HOME, expanding links in place. A final canonical
# path inside HOME is insufficient: the box must resolve each intermediate hop.
_link_herdr_hops_in_home() {
    local _logical_home="$2" _home="$3" _dir="$3" _pending="${1#"$2"/}"
    local _part _target _hops=0
    while [[ -n "${_pending}" ]]; do
        _part="${_pending%%/*}"
        _pending="${_pending#"${_part}"}"
        _pending="${_pending#/}"
        case "${_part}" in
            ''|.) continue ;;
            ..)
                [[ "${_dir}" != "${_home}" ]] || return 1
                _dir="${_dir%/*}"
                continue ;;
        esac
        if [[ ! -L "${_dir}/${_part}" ]]; then
            _dir="${_dir}/${_part}"
            continue
        fi
        _hops=$((_hops + 1))
        [[ "${_hops}" -le 40 ]] || return 1
        _target="$(readlink -- "${_dir}/${_part}")" || return 1
        case "${_target}" in
            "${_logical_home}"/*) _dir="${_home}"; _target="${_target#"${_logical_home}"/}" ;;
            "${_home}"/*) _dir="${_home}"; _target="${_target#"${_home}"/}" ;;
            /*) return 1 ;;
        esac
        _pending="${_target}/${_pending}"
    done
}

_link_herdr_target_usable() {
    local _path="$1" _src="$2" _logical_home="$3" _home="$4" _config="$5" _state="$6" _resolved
    [[ ! -S "${_path}" ]] || return 1
    if [[ "${_path}" != "${_src}" && ! -L "${_path}" ]]; then
        return 0
    fi
    _resolved="$(readlink -e -- "${_path}")" || return 1
    [[ "${_resolved}" == "${_home}/"* ]] || return 1
    case "${_config}" in "${_resolved}"|"${_resolved}"/*) return 1 ;; esac
    case "${_state}" in "${_resolved}"|"${_resolved}"/*) return 1 ;; esac
    case "${_resolved}" in
        "${_config}"/config.toml|"${_config}"/status.sh|"${_config}"/lib_stat.sh) ;;
        "${_config}"/shell|"${_config}"/shell/*|"${_config}"/plugins|"${_config}"/plugins/*) ;;
        "${_config}"/*|"${_state}"/*) return 1 ;;
    esac
    _link_herdr_hops_in_home "${_path}" "${_logical_home}" "${_home}"
}

# Check directory contents too, including symlinked subdirectories. Stop
# at the first unusable path, before descending into it.
_link_herdr_source_unsafe() (
    local _src="$1" _host_home _host_config _host_state _invalid
    [[ -e "${_src}" || -L "${_src}" ]] || return 1
    _host_home="$(readlink -e -- "${HOME}")" || return 0
    _host_config="$(readlink -e -- "${HOME}/.config/herdr")" || return 0
    _host_state="$(readlink -m -- "${HOME}/.local/state/herdr")" || return 0
    export -f _link_herdr_target_usable _link_herdr_hops_in_home
    _invalid="$(find -L "${_src}" -exec bash -c '_link_herdr_target_usable "$@"' bash '{}' \
        "${_src}" "${HOME%/}" "${_host_home}" "${_host_config}" "${_host_state}" \; -o -print -quit)" || return 0
    [[ -n "${_invalid}" ]]
)

# The engine only receives real files and directories from the same allowlist
# and under the same symlink rules as the box HOME links.
link_herdr_mount_sources() {
    local _rel _source
    while IFS= read -r _rel; do
        _source="${HOME%/}/${_rel}"
        case "${_rel##*/}" in
            shell|plugins) [[ -d "${_source}" ]] || continue ;;
            *) [[ -f "${_source}" ]] || continue ;;
        esac
        if ! _link_herdr_source_unsafe "${_source}"; then
            printf '%s\n' "${_rel}"
        fi
    done < <(_link_herdr_defaults)
}

# The state of entry $1 (HOME-relative) in box HOME $2:
#   linked          <box home>/<rel> is our link and the source exists
#   missing-source  the host source does not exist
#   unsafe-source   a shared herdr entry has an unusable symlink chain
#   blocked         something else already sits at <box home>/<rel>, or the
#                   box HOME or a parent of <rel> in it is a symlink or not
#                   a directory
#   absent          not linked yet, the source exists
link_state() {
    local _src="${HOME}/$1" _dst="$2/$1"
    if _link_parent_unsafe "$1" "$2" >/dev/null; then
        printf 'blocked\n'
    elif [[ "$1" == .config/herdr/* ]] && _link_herdr_source_unsafe "${_src}"; then
        printf 'unsafe-source\n'
    elif [[ -L "${_dst}" && "$(readlink -- "${_dst}")" == "${_src}" ]]; then
        [[ -e "${_src}" ]] && { printf 'linked\n'; return 0; }
        printf 'missing-source\n'
    elif [[ -e "${_dst}" || -L "${_dst}" ]]; then
        printf 'blocked\n'
    elif [[ ! -e "${_src}" ]]; then
        printf 'missing-source\n'
    else
        printf 'absent\n'
    fi
}

# Link one entry $1 into box HOME $2, logging what happened. Returns 1 only
# when a link that should be made could not be.
_link_one() {
    local _rel="$1" _src="${HOME}/$1" _dst="$2/$1" _parent
    case "$(link_state "${_rel}" "$2")" in
        linked)
            log_info "link: ${_dst} -> ${_src} (already linked)" ;;
        missing-source)
            log_info "link: ${_src} not found on the host - skipped" ;;
        unsafe-source)
            log_warn "link: ${_src} has a broken link, a target outside host HOME, or a target exposing herdr state; fix the host settings and reassemble - skipped" ;;
        blocked)
            if _parent="$(_link_parent_unsafe "${_rel}" "$2")"; then
                log_warn "link: ${_parent} (parent of ${_dst}) is a symlink or not a directory - not followed (skipped)"
            else
                log_warn "link: ${_dst} already exists and is not a link to ${_src} - left as is (skipped)"
            fi ;;
        absent)
            if ! mkdir -p -- "$(dirname -- "${_dst}")" \
                || ! ln -s -- "${_src}" "${_dst}"; then
                log_error "link: could not link ${_dst} -> ${_src}"
                return 1
            fi
            log_info "link: ${_dst} -> ${_src}" ;;
    esac
}

# Link every entry into box HOME $1. Every entry is tried and logged;
# returns 1 when any link could not be made. The entry list is read in full
# first, so its warnings (an invalid `link=`) come before the link log lines
# in one fixed order: a process substitution would run link_entries
# alongside the loop and interleave the two on stderr.
link_apply() {
    local _box_home="$1" _rel _rc=0 _entries
    _entries="$(link_entries)"
    if ! _link_parent_unsafe .config/herdr/herdr.sock "${_box_home}" >/dev/null \
        && ! mkdir -p -- "${_box_home}/.config/herdr"; then
        log_error "link: could not create the private herdr directory in ${_box_home}"
        _rc=1
    fi
    while IFS= read -r _rel; do
        [[ -n "${_rel}" ]] || continue
        log_warn "link: ${_box_home}/${_rel} is an old default link and is no longer managed (it stays as is); remove it, or add link=${_rel} to the state file to keep it"
    done < <(link_legacy "${_box_home}")
    while IFS= read -r _rel; do
        [[ -n "${_rel}" ]] || continue
        _link_one "${_rel}" "${_box_home}" || _rc=1
    done <<<"${_entries}"
    return "${_rc}"
}
