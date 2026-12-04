#!/usr/bin/env bash
# test/helper/config_mutation.bash - the table, mutants and checks of the
# config mutation specs (issue #199 rounds 5-8; split in issue #839).
#
# Loaded by test/unit/config_mutation_spec.bats (drift guards, controls and
# the first third of the generated mutant cases) and by
# config_mutation_part2_spec.bats / config_mutation_part3_spec.bats (the
# other thirds), after helper/common and helper/graph. The cases are
# generated from the rows by config_mutation_register; splitting them over
# three files lets the CI unit shards (issue #831) balance a tier whose
# single heaviest file this used to be. Together the three files register
# every case exactly once.


# Every property's element at once: a comment, a blank and a
# whitespace-only line, an own key (home) not in last place and repeated,
# known foreign keys (link, box) with a duplicate and a CRLF line, an
# unknown key, several foreign lines in order, trailing blank lines and a
# final line without a terminator.
ALL='# c\n\n  \nhome=/old\nlink=.a\nfuture=x\nlink=.a\nbox=dev\r\nhome=/old2\nlink=.z\n\n  '

_rows() {
    local _ip='unit/config_spec.bats@config_set replaces its keys in place, drops their duplicates'
    local _s4='unit/setup_spec.bats@#199 r4: every setup run'
    local _s5='unit/setup_spec.bats@#199 r5: every setup run'
    local _a4='integration/assemble_spec.bats@#199 r4: a recorded home'
    local _pres="${_ip};${_s4};${_a4}"
    local _own="${_ip};${_s5};${_a4}"
    local _cs='unit/config_spec.bats@'
    printf '%s\n' \
        "get-first|behave|get_first|=|=|${_cs}config_get reads the first occurrence" \
        "get-bare|behave|get_bare|=|=|${_cs}config_get reads the first occurrence" \
        "get-lf|behave|get_lf|=|=|${_cs}config_get reads the first occurrence" \
        "get-all|behave|get_all|=|=|${_cs}config_get_all reads every occurrence" \
        "get-all-bare|behave|get_all_bare|=|=|${_cs}config_get_all reads every occurrence;unit/config_validate_spec.bats@bare key = empty value: link" \
        "bare-validate|behave|bare_validate|=|=|unit/config_validate_spec.bats@bare key = empty value: every judged key.* via enter_config_check$" \
        "each-args|behave|each_args|=|=|${_cs}config_each passes line number" \
        "each-skip|behave|each_skip|=|=|${_cs}config_each passes line number" \
        "each-stop|behave|each_stop|=|=|${_cs}config_each stops at the first failing callback" \
        "exists|behave|exists|=|=|${_cs}the state file is" \
        "location|behave|location|=|=|${_cs}the state file is" \
        "log|behave|log|=|=|${_cs}config_log / config_say / config_fill" \
        "say|behave|say|=|=|${_cs}config_log / config_say / config_fill" \
        "fill|behave|fill|=|=|${_cs}config_log / config_say / config_fill" \
        "eof|render|eof|# c\n\n  \nhome=/new\nlink=.a\nfuture=x\nlink=.a\nbox=dev\r\nlink=.z\n\n  \n|=|${_cs}config_set replace-only keeps;${_s5};${_a4}" \
        "blank|render|blank|# c\nhome=/new\nlink=.a\nfuture=x\nlink=.a\nbox=dev\r\nlink=.z|# c\nhome=/new\nlink=.a\nfuture=x\nlink=.a\nbox=dev\r\nlink=.z\nzz=1\nyy=2\n|${_pres}" \
        "comments|render|comments|\n  \nhome=/new\nlink=.a\nfuture=x\nlink=.a\nbox=dev\r\nlink=.z\n\n  |\n  \nhome=/new\nlink=.a\nfuture=x\nlink=.a\nbox=dev\r\nlink=.z\n\n  \nzz=1\nyy=2\n|${_pres}" \
        "crlf|render|crlf|# c\n\n  \nhome=/new\nlink=.a\nfuture=x\nlink=.a\nbox=dev\nlink=.z\n\n  |# c\n\n  \nhome=/new\nlink=.a\nfuture=x\nlink=.a\nbox=dev\nlink=.z\n\n  \nzz=1\nyy=2\n|${_pres}" \
        "foreign-known|render|foreign_known|# c\n\n  \nhome=/new\nfuture=x\n\n  |# c\n\n  \nhome=/new\nfuture=x\n\n  \nzz=1\nyy=2\n|${_pres}" \
        "unknown|render|unknown|# c\n\n  \nhome=/new\nlink=.a\nlink=.a\nbox=dev\r\nlink=.z\n\n  |# c\n\n  \nhome=/new\nlink=.a\nlink=.a\nbox=dev\r\nlink=.z\n\n  \nzz=1\nyy=2\n|${_pres}" \
        "dup-foreign|render|dup_foreign|# c\n\n  \nhome=/new\nlink=.a\nfuture=x\nbox=dev\r\nlink=.z\n\n  |# c\n\n  \nhome=/new\nlink=.a\nfuture=x\nbox=dev\r\nlink=.z\n\n  \nzz=1\nyy=2\n|${_pres}" \
        "order|render|order|# c\n\n  \nhome=/new\nlink=.z\nbox=dev\r\nlink=.a\nfuture=x\nlink=.a\n\n  |# c\n\n  \nhome=/new\nlink=.z\nbox=dev\r\nlink=.a\nfuture=x\nlink=.a\n\n  \nzz=1\nyy=2\n|${_pres}" \
        "in-place|render|in_place|# c\n\n  \nlink=.a\nfuture=x\nlink=.a\nbox=dev\r\nlink=.z\n\n  \nhome=/new|# c\n\n  \nlink=.a\nfuture=x\nlink=.a\nbox=dev\r\nlink=.z\n\n  \nhome=/new\nzz=1\nyy=2\n|${_own}" \
        "dup-owned|render|dup_owned|# c\n\n  \nhome=/new\nhome=/new\nlink=.a\nfuture=x\nlink=.a\nbox=dev\r\nlink=.z\n\n  |# c\n\n  \nhome=/new\nhome=/new\nlink=.a\nfuture=x\nlink=.a\nbox=dev\r\nlink=.z\n\n  \nzz=1\nyy=2\n|${_own}" \
        "append-order|render|append_order|=|# c\n\n  \nhome=/new\nlink=.a\nfuture=x\nlink=.a\nbox=dev\r\nlink=.z\n\n  \nyy=2\nzz=1\n|${_ip};${_s4}" \
        "append-sep|render|append_sep|=|# c\n\n  \nhome=/new\nlink=.a\nfuture=x\nlink=.a\nbox=dev\r\nlink=.z\n\n  zz=1\nyy=2\n|${_cs}config_set appending keeps every EOF framing;${_s4}" \
        "new-header|render|new_header|=|=|${_cs}config_set creates a missing file" \
        "odd-args|behave|odd_args|=|=|${_cs}config_set with an odd number of arguments" \
        "fail-nothing|behave|fail_nothing|=|=|${_cs}a failing render writes nothing" \
        "atomic|behave|atomic|=|=|${_cs}config_set replaces the file by rename" \
        "mode|behave|mode|=|=|${_cs}config_set keeps the file.s mode;unit/setup_spec.bats@r3: setup keeps the state file.s mode;integration/assemble_spec.bats@r3: assemble keeps the state file.s mode" \
        "lock|behave|lock|=|=|${_cs}two concurrent config_set calls both land" \
        "no-flock|behave|no_flock|=|=|${_cs}without flock" \
        "wa-atomic|behave|wa_atomic|=|=|${_cs}config_write_atomic replaces by rename" \
        "wa-mode|behave|wa_mode|=|=|${_cs}config_write_atomic replaces the file with stdin" \
        "owner|behave|@owner|=|=|-"
}

# The owner property, per module: module | mutant | cases. One row for every
# module of the source graph (test/helper/graph.bash, from every script
# under script/ whose graph reaches lib/config.sh) that names a public config_* function or XDG_CONFIG_HOME in
# a non-comment line; a guard fails on such a module without a row, or a row
# without such a module. Modules that name neither are not checked.
_owner_rows() {
    local _ow='unit/config_owner_spec.bats@owner: every'
    printf '%s\n' \
        "lib/link.sh|owner_link|${_ow} assemble row" \
        "lib/enter.sh|owner_enter|${_ow} setup row;${_ow} status row" \
        "lib/home.sh|owner_home|${_ow} assemble row" \
        "script/box/setup.sh|owner_setup_restore|${_ow} setup row" \
        "script/box/assemble.sh|owner_assemble_existing|${_ow} assemble row" \
        "script/box/status.sh|owner_status|${_ow} status row" \
        "script/box/bench.sh|owner_bench|${_ow} bench row" \
        "script/box/enter.sh|owner_enter_first_launch|${_ow} enter row"
}

# --- mutants: each prints the code to add, first line `#> <file>` (append)
# or `#^ <file>` (insert before the script's run guard) ----------------------

# The render frame the render mutants share: the real renderer's output is
# read WITH each line's terminator into L[] / E[], _mut_transform edits them
# (seeing OWN[] - the keys being set - and SRC, the file being rendered),
# and they are printed back byte for byte.
_frame() {
    cat <<'EOF'
eval "$(declare -f _config_render | sed '1s/^_config_render /_config_render_real /')"
_config_render() { _config_render_real "$@" | _mut_filter "$@"; }
_mut_filter() {
    local -a L=() E=() OWN=()
    local SRC="$1" _line _eol _i
    shift
    while (( $# )); do OWN+=("$1"); shift 2; done
    while :; do
        _eol=$'\n'
        if ! IFS= read -r _line; then
            [[ -n "${_line}" ]] || break
            _eol=''
        fi
        L+=("${_line}"); E+=("${_eol}")
        [[ -n "${_eol}" ]] || break
    done
    _mut_transform
    for _i in "${!L[@]}"; do printf '%s%s' "${L[_i]}" "${E[_i]}"; done
}
_mut_key() { printf '%s' "${1%%=*}"; }
_mut_meta() { [[ "$1" =~ ^[[:space:]]*(#|$) ]]; }
_mut_own() { local _k; for _k in "${OWN[@]}"; do [[ "$(_mut_key "$1")" == "${_k}" ]] && return 0; done; return 1; }
_mut_known() { [[ "$(_mut_key "$1")" =~ ^(auto-enter|terminal|tmux|box|home|link)(\.source)?$ ]]; }
_mut_foreign() { ! _mut_meta "$1" && ! _mut_own "$1"; }
_mut_in_src() { local _l; while IFS= read -r _l || [[ -n "${_l}" ]]; do [[ "$(_mut_key "${_l}")" == "$1" ]] && return 0; done <"${SRC}"; return 1; }
# Keep only the lines for which "$@" <line> succeeds; the file keeps its
# final terminator (a dropped last line hands it to the new last line).
_mut_keep() {
    local -a _l=() _e=(); local _i _fin="${E[${#E[@]}-1]:-}"
    for _i in "${!L[@]}"; do
        if "$@" "${L[_i]}"; then _l+=("${L[_i]}"); _e+=("${E[_i]}"); fi
    done
    L=("${_l[@]}"); E=("${_e[@]}")
    _mut_final "${_fin}"
}
# Give every line but the last a newline and the last one terminator $1.
_mut_final() {
    local _i _n=${#L[@]}
    for (( _i = 0; _i < _n - 1; _i++ )); do [[ -n "${E[_i]}" ]] || E[_i]=$'\n'; done
    (( _n == 0 )) || E[_n - 1]="$1"
}
EOF
}

_mut_get_first() {
    printf '#> lib/config.sh\n'
    cat <<'EOF'
# Returns the LAST occurrence.
config_get() {
    local _v="" _f=0 _l
    while IFS= read -r _l || [[ -n "${_l}" ]]; do
        if [[ "${_l}" == "$1" ]]; then _v=""; _f=1
        elif [[ "${_l}" == "$1="* ]]; then _v="${_l#"$1="}"; _f=1; fi
    done < <(cat -- "$(_config_file)" 2>/dev/null)
    (( _f == 0 )) || printf '%s\n' "${_v}"
}
EOF
}
_mut_get_bare() {
    printf '#> lib/config.sh\n'
    cat <<'EOF'
# A bare `<key>` line does not count as an occurrence.
_config_get_line() { [[ "$3" == "$1="* ]] || return 0; printf '%s\n' "${3#"$1="}"; return 10; }
EOF
}
# A bare key prints nothing (key= prints LF): one byte differs.
_mut_get_lf() {
    printf '#> lib/config.sh\n'
    cat <<'EOF'
eval "$(declare -f _config_get_line | sed '1s/^_config_get_line /_mut_cgl_real /')"
_config_get_line() { [[ "$3" != "$1" ]] || return 10; _mut_cgl_real "$@"; }
EOF
}
_mut_get_all() {
    printf '#> lib/config.sh\n'
    cat <<'EOF'
_config_get_all_line() { [[ "$3" == "$1="* ]] || return 0; printf '%s\n' "${3#"$1="}"; return 10; }
config_get_all() { local _r=0; _config_lines "$(_config_file)" _config_get_all_line "$1" || _r=$?; return 0; }
EOF
}
# A bare `<key>` line is not an occurrence for config_get_all.
_mut_get_all_bare() {
    printf '#> lib/config.sh\n'
    cat <<'EOF'
_config_get_all_line() { [[ "$3" != "$1="* ]] || printf '%s\n' "${3#"$1="}"; }
EOF
}
# The round-10 bug: the decision validator skips a bare key.
_mut_bare_validate() {
    printf '#> lib/enter.sh\n'
    cat <<'EOF'
eval "$(declare -f _enter_check_entry | sed '1s/^_enter_check_entry /_mut_ece_real /')"
_enter_check_entry() { [[ "$3" -eq 1 ]] || return 0; _mut_ece_real "$@"; }
EOF
}
_mut_each_args() {
    printf '#> lib/config.sh\n'
    cat <<'EOF'
_config_each_line() {
    local _line="${*: -1}" _n="${*: -2:1}"
    local -a _cb=("${@:1:$#-2}")
    [[ "${_line}" =~ ^[[:space:]]*(#|$) ]] && return 0
    "${_cb[@]}" "${_n}" "${_line%%=*}" 1 "${_line#*=}"
}
EOF
}
_mut_each_skip() {
    printf '#> lib/config.sh\n'
    cat <<'EOF'
_config_each_line() {
    local _line="${*: -1}" _n="${*: -2:1}"
    local -a _cb=("${@:1:$#-2}")
    if [[ "${_line}" == *=* ]]; then "${_cb[@]}" "${_n}" "${_line%%=*}" 1 "${_line#*=}"
    else "${_cb[@]}" "${_n}" "${_line}" 0 ""; fi
}
EOF
}
_mut_each_stop() {
    printf '#> lib/config.sh\n'
    cat <<'EOF'
_mut_nostop() { _config_each_line "$@" || :; }
config_each() { _config_lines "$(_config_file)" _mut_nostop "$@"; }
EOF
}
_mut_exists() {
    printf '#> lib/config.sh\n'
    cat <<'EOF'
config_exists() { return 0; }
EOF
}
_mut_location() {
    printf '#> lib/config.sh\n'
    cat <<'EOF'
# The state file ignores XDG_CONFIG_HOME; config_xdg_dir (other XDG files)
# and the messages (which name whatever file is used) are left alone.
_config_file() {
    if [[ -n "${WORKTOOL_CONFIG_FILE:-}" ]]; then printf '%s\n' "${WORKTOOL_CONFIG_FILE}"
    else printf '%s/.config/worktool/config\n' "${HOME}"; fi
}
EOF
}
_mut_log() {
    printf '#> lib/config.sh\n'
    cat <<'EOF'
config_log() { "log_$1" "$2${3:-}"; }
EOF
}
_mut_say() {
    printf '#> lib/config.sh\n'
    cat <<'EOF'
config_say() { printf '%s%s\n' "$1" "${2:-}"; }
EOF
}
_mut_fill() {
    printf '#> lib/config.sh\n'
    cat <<'EOF'
config_fill() { cat; }
EOF
}

_mut_eof() {
    printf '#> lib/config.sh\n'; _frame
    cat <<'EOF'
_mut_transform() { (( ${#L[@]} == 0 )) || E[${#L[@]} - 1]=$'\n'; }
EOF
}
_mut_blank() {
    printf '#> lib/config.sh\n'; _frame
    cat <<'EOF'
_mut_nb() { [[ ! "$1" =~ ^[[:space:]]*$ ]]; }
_mut_transform() { _mut_keep _mut_nb; }
EOF
}
_mut_comments() {
    printf '#> lib/config.sh\n'; _frame
    cat <<'EOF'
_mut_nc() { [[ ! "$1" =~ ^[[:space:]]*# ]]; }
_mut_transform() { _mut_keep _mut_nc; }
EOF
}
_mut_crlf() {
    printf '#> lib/config.sh\n'; _frame
    cat <<'EOF'
# Every line but the last loses a trailing CR.
_mut_transform() { local _i; for (( _i = 0; _i < ${#L[@]} - 1; _i++ )); do L[_i]="${L[_i]%$'\r'}"; done; }
EOF
}
_mut_foreign_known() {
    printf '#> lib/config.sh\n'; _frame
    cat <<'EOF'
_mut_nfk() { ! { _mut_foreign "$1" && _mut_known "$1"; }; }
_mut_transform() { _mut_keep _mut_nfk; }
EOF
}
_mut_unknown() {
    printf '#> lib/config.sh\n'; _frame
    cat <<'EOF'
_mut_nu() { ! { _mut_foreign "$1" && ! _mut_known "$1"; }; }
_mut_transform() { _mut_keep _mut_nu; }
EOF
}
_mut_dup_foreign() {
    printf '#> lib/config.sh\n'; _frame
    cat <<'EOF'
_mut_transform() {
    local -a _l=() _e=(); local _i _j _dup _fin="${E[${#E[@]}-1]:-}"
    for _i in "${!L[@]}"; do
        _dup=0
        if _mut_foreign "${L[_i]}"; then
            for (( _j = 0; _j < _i; _j++ )); do [[ "${L[_j]}" == "${L[_i]}" ]] && _dup=1; done
        fi
        (( _dup )) || { _l+=("${L[_i]}"); _e+=("${E[_i]}"); }
    done
    L=("${_l[@]}"); E=("${_e[@]}")
    _mut_final "${_fin}"
}
EOF
}
_mut_order() {
    printf '#> lib/config.sh\n'; _frame
    cat <<'EOF'
_mut_transform() {
    local -a _idx=() _txt=(); local _i _n
    for _i in "${!L[@]}"; do _mut_foreign "${L[_i]}" && { _idx+=("${_i}"); _txt+=("${L[_i]}"); }; done
    _n=${#_idx[@]}
    for (( _i = 0; _i < _n; _i++ )); do L[${_idx[_i]}]="${_txt[_n - 1 - _i]}"; done
}
EOF
}
_mut_in_place() {
    printf '#> lib/config.sh\n'; _frame
    cat <<'EOF'
# Own keys move to the end (the file keeps its final terminator).
_mut_transform() {
    local -a _l=() _e=() _ol=() _oe=(); local _i _fin="${E[${#E[@]}-1]:-}"
    for _i in "${!L[@]}"; do
        if _mut_own "${L[_i]}"; then _ol+=("${L[_i]}"); _oe+=("${E[_i]}")
        else _l+=("${L[_i]}"); _e+=("${E[_i]}"); fi
    done
    L=("${_l[@]}" "${_ol[@]}"); E=("${_e[@]}" "${_oe[@]}")
    _mut_final "${_fin}"
}
EOF
}
_mut_dup_owned() {
    printf '#> lib/config.sh\n'; _frame
    cat <<'EOF'
# Each own key keeps as many lines as the source had.
_mut_transform() {
    local -a _l=() _e=(); local _i _k _n _line
    for _i in "${!L[@]}"; do
        _l+=("${L[_i]}"); _e+=("${E[_i]}")
        _mut_own "${L[_i]}" || continue
        _k="$(_mut_key "${L[_i]}")"; _n=0
        while IFS= read -r _line || [[ -n "${_line}" ]]; do
            [[ "$(_mut_key "${_line}")" == "${_k}" ]] && _n=$(( _n + 1 ))
        done <"${SRC}"
        for (( ; _n > 1; _n-- )); do _l+=("${L[_i]}"); _e+=($'\n'); done
    done
    L=("${_l[@]}"); E=("${_e[@]}")
}
EOF
}
_mut_append_order() {
    printf '#> lib/config.sh\n'; _frame
    cat <<'EOF'
# The appended keys (own keys the source did not hold) come out reversed.
_mut_transform() {
    local -a _idx=() _txt=(); local _i _n
    [[ -f "${SRC}" ]] || return 0
    for _i in "${!L[@]}"; do
        if _mut_own "${L[_i]}" && ! _mut_in_src "$(_mut_key "${L[_i]}")"; then _idx+=("${_i}"); _txt+=("${L[_i]}"); fi
    done
    _n=${#_idx[@]}
    for (( _i = 0; _i < _n; _i++ )); do L[${_idx[_i]}]="${_txt[_n - 1 - _i]}"; done
}
EOF
}
_mut_append_sep() {
    printf '#> lib/config.sh\n'; _frame
    cat <<'EOF'
# No newline is added before the appended keys when the source's last
# line has none.
_mut_transform() {
    local _i _last=""
    [[ -f "${SRC}" && -s "${SRC}" ]] || return 0
    [[ "$(tail -c 1 -- "${SRC}" | od -An -c | tr -d ' ')" != '\n' ]] || return 0
    for _i in "${!L[@]}"; do
        if _mut_own "${L[_i]}" && ! _mut_in_src "$(_mut_key "${L[_i]}")"; then
            [[ -z "${_last}" ]] || E[_last]=''
            return 0
        fi
        _last="${_i}"
    done
}
EOF
}
_mut_new_header() {
    printf '#> lib/config.sh\n'; _frame
    cat <<'EOF'
_mut_transform() { [[ -e "${SRC}" ]] || { L=("${L[@]:1}"); E=("${E[@]:1}"); }; }
EOF
}
_mut_odd_args() {
    printf '#> lib/config.sh\n'
    cat <<'EOF'
eval "$(declare -f config_set | sed '1s/^config_set /_config_set_real /')"
config_set() { if (( $# % 2 )); then _config_set_real "$@" ""; else _config_set_real "$@"; fi; }
EOF
}
# A replace that ignores the render's status.
_mut_fail_nothing() {
    printf '#> lib/config.sh\n'
    cat <<'EOF'
_config_replace() {
    local _t="$1" _tmp
    shift
    mkdir -p -- "$(dirname -- "${_t}")" || return 1
    _tmp="$(mktemp "${_t}.XXXXXX")" || return 1
    "$@" >"${_tmp}"
    _config_copy_mode "${_t}" "${_tmp}"
    mv -f -- "${_tmp}" "${_t}"
}
EOF
}
# config_set writes INTO the existing file (same bytes, not atomic).
_mut_atomic() {
    printf '#> lib/config.sh\n'
    cat <<'EOF'
_mut_replace_inplace() {
    local _t="$1" _tmp
    shift
    _tmp="$(mktemp)" || return 1
    "$@" >"${_tmp}" || { rm -f -- "${_tmp}"; return 1; }
    cat -- "${_tmp}" >"${_t}"
    rm -f -- "${_tmp}"
}
eval "$(declare -f config_set | sed 's/_config_replace/_mut_replace_inplace/')"
EOF
}
# config_set renames without copying the mode.
_mut_mode() {
    printf '#> lib/config.sh\n'
    cat <<'EOF'
_mut_replace_nomode() {
    local _t="$1" _tmp
    shift
    _tmp="$(mktemp "${_t}.XXXXXX")" || return 1
    "$@" >"${_tmp}" || { rm -f -- "${_tmp}"; return 1; }
    mv -f -- "${_tmp}" "${_t}"
}
eval "$(declare -f config_set | sed 's/_config_replace/_mut_replace_nomode/')"
EOF
}
_mut_lock() {
    printf '#> lib/config.sh\n'
    cat <<'EOF'
eval "$(declare -f config_set | sed 's/_config_locked "${_file}" //')"
EOF
}
_mut_no_flock() {
    printf '#> lib/config.sh\n'
    cat <<'EOF'
eval "$(declare -f config_set | sed 's/! _config_have_flock/false/')"
EOF
}
_mut_wa_atomic() {
    printf '#> lib/config.sh\n'
    cat <<'EOF'
config_write_atomic() { mkdir -p -- "$(dirname -- "$1")" && cat >"$1"; }
EOF
}
_mut_wa_mode() {
    printf '#> lib/config.sh\n'
    cat <<'EOF'
config_write_atomic() {
    local _tmp
    mkdir -p -- "$(dirname -- "$1")" || return 1
    _tmp="$(mktemp "$1.XXXXXX")" || return 1
    cat >"${_tmp}" && mv -f -- "${_tmp}" "$1"
}
EOF
}

# --- owner mutants: a module that builds the path itself --------------------

_mut_owner_link() {
    printf '#> lib/link.sh\n'
    cat <<'EOF'
link_entries() {
    local _p=worktool _l
    link_defaults
    while IFS= read -r _l || [[ -n "${_l}" ]]; do
        [[ "${_l}" == link=* ]] && printf '%s\n' "${_l#link=}"
    done <"$(config_xdg_dir)/${_p}/config"
}
EOF
}
_mut_owner_enter() {
    printf '#> lib/enter.sh\n'
    cat <<'EOF'
eval "$(declare -f enter_config_check | sed '1s/^enter_config_check /_mut_ecc_real /')"
enter_config_check() { local _p=worktool; cat -- "$(config_xdg_dir)/${_p}/config" >&2; _mut_ecc_real "$@"; }
EOF
}
_mut_owner_home() {
    printf '#> lib/home.sh\n'
    cat <<'EOF'
eval "$(declare -f home_config_check | sed '1s/^home_config_check /_mut_hcc_real /')"
home_config_check() { local _p=worktool; printf 'home=/rogue\n' >>"$(config_xdg_dir)/${_p}/config"; _mut_hcc_real "$@"; }
EOF
}
# Only on setup's restore path (auto-enter no).
_mut_owner_setup_restore() {
    printf '#^ script/box/setup.sh\n'
    cat <<'EOF'
eval "$(declare -f _apply_disable | sed '1s/^_apply_disable /_mut_ad_real /')"
_apply_disable() { local _p=worktool; cat -- "$(config_xdg_dir)/${_p}/config" >&2; _mut_ad_real "$@"; }
EOF
}
# Only when the box already exists.
_mut_owner_assemble_existing() {
    printf '#^ script/box/assemble.sh\n'
    cat <<'EOF'
eval "$(declare -f _check_existing_box | sed '1s/^_check_existing_box /_mut_ceb_real /')"
_check_existing_box() {
    local _r=0 _p=worktool
    if home_of_box "${BOX_NAME}" >/dev/null 2>&1; then cat -- "$(config_xdg_dir)/${_p}/config" >&2; fi
    _mut_ceb_real "$@" || _r=$?
    return "${_r}"
}
EOF
}
_mut_owner_status() {
    printf '#^ script/box/status.sh\n'
    cat <<'EOF'
eval "$(declare -f _report_home | sed '1s/^_report_home /_mut_rh_real /')"
_report_home() { local _p=worktool; cat -- "$(config_xdg_dir)/${_p}/config"; _mut_rh_real "$@"; }
EOF
}

_mut_owner_bench() {
    printf '#^ script/box/bench.sh\n'
    cat <<'EOF'
eval "$(declare -f _managed_command | sed '1s/^_managed_command /_mut_mc_real /')"
_managed_command() {
    local _p=worktool
    cat -- "$(config_xdg_dir)/${_p}/config" >&2
    _mut_mc_real "$@"
}
EOF
}

_mut_owner_enter_first_launch() {
    printf '#^ script/box/enter.sh\n'
    cat <<'EOF'
eval "$(declare -f _first_launch | sed '1s/^_first_launch /_mut_first_launch_real /')"
_first_launch() {
    local _p=worktool
    cat -- "$(config_xdg_dir)/${_p}/config" >&2
    _mut_first_launch_real "$@"
}
EOF
}

# --- legacy mutants the purity check must reject ----------------------------

# Round 5: a grep pipeline (also adds a missing final newline).
_mut_legacy_grep() {
    printf '#> lib/config.sh\n'; _frame
    cat <<'EOF'
_config_render() {
    _config_render_real "$@" \
        | grep -E '^(#|[[:space:]]*$|(auto-enter|terminal|tmux|box|home|link)(\.source)?(=|$))'
}
EOF
}
# Round 7: `eof` that also deleted trailing blank lines.
_mut_legacy_eof() {
    printf '#> lib/config.sh\n'; _frame
    cat <<'EOF'
_mut_transform() {
    local _n=${#L[@]}
    (( _n > 0 )) && E[_n - 1]=$'\n'
    while (( ${#L[@]} > 0 )) && [[ "${L[${#L[@]} - 1]}" =~ ^[[:space:]]*$ ]]; do
        unset 'L[${#L[@]}-1]' 'E[${#E[@]}-1]'
        L=("${L[@]}"); E=("${E[@]}")
    done
}
EOF
}

# --- machinery ---------------------------------------------------------------

setup_file() {
    CLEAN="${BATS_FILE_TMPDIR}/clean"
    mkdir -p "${CLEAN}"
    cp -R "${REPO_ROOT}/lib" "${REPO_ROOT}/script" "${REPO_ROOT}/test" \
        "${REPO_ROOT}/box" "${CLEAN}/"
    export CLEAN
}

setup() {
    COPY="${BATS_TEST_TMPDIR}/repo"
    cp -R "${CLEAN}" "${COPY}"
}

# Add mutant $1 (a _mut_ suffix) to the copy.
_mutate() {
    local _code _head _target
    _code="$("_mut_$1")"
    _head="${_code%%$'\n'*}"
    _code="${_code#*$'\n'}"
    _target="${COPY}/${_head#?? }"
    case "${_head}" in
        '#> '*) printf '\n%s\n' "${_code}" >>"${_target}" ;;
        '#^ '*)
            # Before the run guard: `if [[ "${BASH_SOURCE[0]:-}" == ...`.
            awk -v c="${_code}" \
                '/^if \[\[/ && index($0, "BASH_SOURCE[0]") && !done { print c; done = 1 } { print }' \
                "${_target}" >"${_target}.new"
            grep -qF -- "${_code%%$'\n'*}" "${_target}.new" || return 1
            cat "${_target}.new" >"${_target}"
            rm -f "${_target}.new"
            ;;
    esac
}

# Run the cases of `<spec>@<regex>` $1 against tree $2: TAP in CASE_OUT,
# status in CASE_RC.
_run_case() {
    CASE_RC=0
    CASE_OUT="$(bats --filter "${1#*@}" "$2/test/${1%%@*}" 2>&1)" || CASE_RC=$?
}

# Every `<spec>@<regex>` the table names, deduplicated and sorted.
_table_refs() {
    { _rows | cut -d'|' -f6; _owner_rows | cut -d'|' -f3; } | tr ';' '\n' | grep -vx -- '-' | sort -u
}

# The cheap control case of spec file $1 (test/-relative): a case of that
# spec the copy tree must run (issue #860). Every spec file the table names
# needs one; a missing one fails the control.
_control_cheap() {
    case "$1" in
        unit/config_spec.bats) printf '%s\n' "$1@config_set creates a missing file" ;;
        unit/config_owner_spec.bats) printf '%s\n' "$1@owner: every status row" ;;
        unit/config_validate_spec.bats) printf '%s\n' "$1@bare key = empty value: every judged key.*: home.source via home_config_check$" ;;
        unit/setup_spec.bats) printf '%s\n' "$1@r3: setup keeps the state file.s mode" ;;
        integration/assemble_spec.bats) printf '%s\n' "$1@r3: assemble keeps the state file.s mode" ;;
        *) printf 'no cheap control case for %s (add one to _control_cheap)\n' "$1" >&2; return 1 ;;
    esac
}

# The control mode: pr when WORKTOOL_FULL_CHECK is unset or empty, full when
# it is 1; any other value returns 1 (fail closed).
_control_mode() {
    case "${WORKTOOL_FULL_CHECK:-}" in
        '') printf 'pr\n' ;;
        1) printf 'full\n' ;;
        *) return 1 ;;
    esac
}

# The control's cases for mode $1: full = the whole table (_table_refs), pr =
# one cheap case per spec file the table names.
_control_refs() {
    local _s
    case "$1" in
        full) _table_refs ;;
        pr)
            while IFS= read -r _s; do
                _control_cheap "${_s}" || return 1
            done < <(_table_refs | cut -d@ -f1 | sort -u)
            ;;
        *) return 1 ;;
    esac
}

# The row of mutant $1, from the property table.
_row() { _rows | awk -F'|' -v m="$1" '$3 == m'; }

# The cases of mutant $1: its property row's, or its owner row's.
_cases_of() {
    local _c
    _c="$(_row "$1" | cut -d'|' -f6)"
    [[ -n "${_c}" ]] || _c="$(_owner_rows | awk -F'|' -v m="$1" '$2 == m' | cut -d'|' -f3)"
    printf '%s\n' "${_c}"
}

_assert_caught() {
    local _cases _c
    _cases="$(_cases_of "$1")"
    [[ -n "${_cases}" && "${_cases}" != - ]] || fail "mutant $1 has no cases"
    _mutate "$1"
    IFS=';' read -r -a _c <<<"${_cases}"
    for _c in "${_c[@]}"; do
        _run_case "${_c}" "${COPY}"
        grep -qE '^not ok [0-9]+ ' <<<"${CASE_OUT}" \
            || fail "mutant $1 was not caught by ${_c}: ${CASE_OUT}"
        ! grep -qE '^ok [0-9]+ ' <<<"${CASE_OUT}" \
            || fail "mutant $1 survived a case of ${_c}: ${CASE_OUT}"
    done
}

# Render ALL with the library of tree $1 and config_set args $2..; prints
# the resulting file's path.
_render_all() {
    local _tree="$1" _f
    shift
    _f="$(mktemp -d "${BATS_TEST_TMPDIR}/all.XXXXXX")/state"
    printf '%b' "${ALL}" >"${_f}"
    WORKTOOL_CONFIG_FILE="${_f}" bash -c \
        'source "$1/lib/log.sh"; source "$1/lib/config.sh"; shift; config_set "$@"' _ "${_tree}" "$@" \
        || return 1
    printf '%s\n' "${_f}"
}

# 0 when mutant $1 writes exactly expected bytes $2 (replace) and $3
# (append) on ALL; `=` means the real library's bytes.
_pure() {
    local _m="$1" _er="$2" _ea="$3" _got _want
    _mutate "${_m}" || return 1
    _got="$(_render_all "${COPY}" home /new)" || return 1
    if [[ "${_er}" == = ]]; then _want="$(_render_all "${CLEAN}" home /new)"
    else _want="${BATS_TEST_TMPDIR}/want.r"; printf '%b' "${_er}" >"${_want}"; fi
    cmp -s -- "${_want}" "${_got}" || return 1
    _got="$(_render_all "${COPY}" home /new zz 1 yy 2)" || return 1
    if [[ "${_ea}" == = ]]; then _want="$(_render_all "${CLEAN}" home /new zz 1 yy 2)"
    else _want="${BATS_TEST_TMPDIR}/want.a"; printf '%b' "${_ea}" >"${_want}"; fi
    cmp -s -- "${_want}" "${_got}"
}

_assert_pure() {
    local _id _k _m _r _a _cases
    IFS='|' read -r _id _k _m _r _a _cases <<<"$(_row "$1")"
    _pure "$1" "${_r}" "${_a}" \
        || fail "renderer mutant $1 (${_id}) is not pure: on ALL it changes bytes outside its own element"
}

# The @prop drift of header file $1 against the table, one line per
# violation: an ID claimed twice, an ID with two rows, an ID claimed but
# not in the table or the other way round. One row per @prop line.
_drift_violations() {
    local _claimed _covered
    _claimed="$(sed -n 's/^#[[:space:]]*@prop[[:space:]]\{1,\}\([a-z-]\{1,\}\).*/\1/p' "$1")"
    _covered="$(_rows | cut -d'|' -f1)"
    [[ -n "${_claimed}" ]] || echo "no @prop line in $1"
    sort <<<"${_claimed}" | uniq -d | sed 's/^/claimed twice: /'
    sort <<<"${_covered}" | uniq -d | sed 's/^/two table rows: /'
    comm -23 <(sort <<<"${_claimed}") <(sort <<<"${_covered}") | sed 's/^/claimed, no row: /'
    comm -13 <(sort <<<"${_claimed}") <(sort <<<"${_covered}") | sed 's/^/row, not claimed: /'
    [[ "$(wc -l <<<"${_claimed}")" -eq "$(wc -l <<<"${_covered}")" ]] \
        || echo "$(wc -l <<<"${_claimed}") @prop lines, $(wc -l <<<"${_covered}") rows"
}

# The owner rows' drift in tree $1: every module of the source graph of
# every script under script/ whose graph reaches lib/config.sh that names a public config_* function or
# XDG_CONFIG_HOME in a non-comment line (graph_touches_config) needs an
# owner row, and every owner row names such a module; other modules are not
# checked. One line per violation.
_owner_module_violations() {
    local _tree="$1" _s _m _mods=""
    for _s in "${_tree}"/script/*/*.sh; do
        _s="${_s#"${_tree}"/}"
        _m="$(graph_modules "${_tree}" "${_s}")" || { echo "unresolved source graph of ${_s}"; continue; }
        grep -qx 'lib/config.sh' <<<"${_m}" || continue
        _mods+="${_m}"$'\n'
    done
    _mods="$(sort -u <<<"${_mods}" | while IFS= read -r _m; do
        [[ -n "${_m}" ]] && graph_touches_config "${_tree}" "${_m}" && printf '%s\n' "${_m}"
    done)"
    comm -23 <(printf '%s\n' "${_mods}" | sort -u) <(_owner_rows | cut -d'|' -f1 | sort -u) \
        | sed 's/^/module names the config API but has no owner row: /'
    comm -13 <(printf '%s\n' "${_mods}" | sort -u) <(_owner_rows | cut -d'|' -f1 | sort -u) \
        | sed 's/^/owner row for a module outside the graph: /'
}

# Register generated case number i (counted over every case the rows
# generate, in table order) when i % $2 == $1 - 1: every row is caught,
# renderer rows are also pure, and the owner row expands to one case per
# owner module.
config_mutation_register() {
    local _part="$1" _parts="$2" _i=0 _id _k _m _r _a _cases _mod _om _oc
    while IFS='|' read -r _id _k _m _r _a _cases; do
        if [[ "${_m}" == @owner ]]; then
            while IFS='|' read -r _mod _om _oc; do
                (( _i++ % _parts == _part - 1 )) \
                    && bats_test_function --description "mutant ${_om} (${_id}, ${_mod}) is caught" -- _assert_caught "${_om}"
            done < <(_owner_rows)
            continue
        fi
        (( _i++ % _parts == _part - 1 )) \
            && bats_test_function --description "mutant ${_m} (${_id}) is caught" -- _assert_caught "${_m}"
        if [[ "${_k}" == render ]]; then
            (( _i++ % _parts == _part - 1 )) \
                && bats_test_function --description "purity: renderer mutant ${_m} (${_id}) changes only its own element" -- _assert_pure "${_m}"
        fi
    done < <(_rows)
    return 0
}
