#!/usr/bin/env bash
# Main sessions coordinate; workflows perform implementation and tests.
# shellcheck source-path=SCRIPTDIR/lib
_HOOK_HERE="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck source=hook_bootstrap.sh
source "${_HOOK_HERE}/lib/hook_bootstrap.sh"
# shellcheck source=subcommand.sh
source "${_HOOK_HERE}/lib/subcommand.sh"
hook_bootstrap "enforce-main-session-coordinates-only"

refuse() {
    hook_block "$1" 'Use pr-loop / milestone-fanout / milestone-handover.'
}

check_git() {
    local word sub='' skip='' ff='' conflict=''
    local -a args=()
    for word in "$@"; do
        case "${sub}" in
            log|status|show|diff|rev-parse|rev-list|merge-base|ls-files|ls-tree|ls-remote|cat-file|blame|describe|shortlog|fetch) continue ;;
        esac
        hook_word_has_expansion "${word}" && refuse 'Expanded git arguments cannot be checked.'
        word="$(hook_word "${word}")"
        if [[ -n "${sub}" ]]; then
            args+=("${word}")
        elif [[ -n "${skip}" ]]; then
            skip=''
        else
            case "${word}" in
                -C|-c|--git-dir|--work-tree|--namespace|--config-env) skip=1 ;;
                -C?*|-c?*|--git-dir=*|--work-tree=*|--namespace=*|--config-env=*) ;;
                --no-pager|-P|--paginate|-p|--bare|--version|--help|-h|--literal-pathspecs|--no-optional-locks) ;;
                -*) refuse 'Unknown git root option cannot be checked.' ;;
                *) sub="${word}" ;;
            esac
        fi
    done
    case "${sub}" in
        commit|merge|rebase|push|cherry-pick|revert|am|reset|restore|stash|apply)
            refuse 'Main-session git mutation belongs in a Workflow.' ;;
        worktree)
            case "${args[0]:-}" in
                add|remove|prune|list) ;;
                *) refuse 'Only git worktree add/remove/prune/list is allowed.' ;;
            esac ;;
        checkout)
            for word in "${args[@]}"; do
                [[ "${word}" != -- ]] || refuse 'Main-session git path checkout belongs in a Workflow.'
            done ;;
        pull)
            for word in "${args[@]}"; do
                [[ "${word}" != --ff-only ]] || ff=1
                case "${word}" in --no-ff|--ff|--rebase*|--no-rebase) conflict=1 ;; esac
            done
            [[ -n "${ff}" && -z "${conflict}" ]] || refuse 'Only git pull --ff-only is allowed.' ;;
    esac
}

check_tests() {
    local tool="$1" word skip=0 listing=0 recipe='' text=''
    local -a args=()
    shift
    for word in "$@"; do
        text+=" $(hook_word "${word}")"
        [[ "${tool}" == just ]] || continue
        hook_word_has_expansion "${word}" && refuse 'Expanded just arguments cannot be checked.'
        word="$(hook_word "${word}")"
        if (( skip > 0 )); then
            skip=$((skip - 1))
            continue
        fi
        if [[ -n "${recipe}" ]]; then
            args+=("${word}")
            continue
        fi
        case "${word}" in
            -f|--justfile|-d|--working-directory|--chooser|--shell) skip=1 ;;
            --set) skip=2 ;;
            --list) listing=1 ;;
            --*=*|-f?*|-d?*|--quiet|-q|--verbose|-v|--dry-run|-n|--) ;;
            -*) refuse 'Unknown just option cannot be checked.' ;;
            *) recipe="${word}" ;;
        esac
    done
    if [[ "${tool}" == just && ( "${recipe}" == test || "${recipe}" == test::* ) ]]; then
        if [[ "${listing}" == 1 && "${recipe}" == test && "${#args[@]}" == 0 ]]; then
            return 0
        fi
        refuse 'Main-session tests belong in a Workflow.'
    fi
    if [[ "${tool}" == docker && "${text}" =~ (^|[[:space:]\"\'])([^[:space:]\"\']*/)?bats([[:space:]\"\']|$) ]]; then
        refuse 'Main-session Docker bats execution belongs in a Workflow.'
    fi
}

mentions_tests() {
    local tests='(^|[^[:alnum:]_.-])just[[:space:]][^;|&]*test([^[:alnum:]_.-]|$)'
    [[ "$1" =~ ${tests} ]]
}

check_script() {
    local word path='' cwd text skip='' options=1
    for word in "$@"; do
        hook_word_has_expansion "${word}" && refuse 'Expanded shell script arguments cannot be checked.'
        if [[ -n "${skip}" ]]; then
            skip=''
            continue
        fi
        word="$(hook_word "${word}")"
        if [[ "${options}" == 1 ]]; then
            case "${word}" in
                --) options=0; continue ;;
                -o|+o|-O|+O|--rcfile|--init-file) skip=1; continue ;;
                --help|--version) return 0 ;;
                --*) continue ;;
                -*c*|-*s*) return 0 ;;
                -*|+*) continue ;;
            esac
        fi
        path="${word}"
        break
    done
    [[ -n "${path}" && "${path}" != - ]] || return 0
    cwd="$(hook_field '.cwd')"
    [[ -n "${cwd}" ]] || cwd="${HOOK_REPO_ROOT}"
    [[ "${path}" == /* ]] || path="${cwd}/${path}"
    if [[ ! -f "${path}" || ! -r "${path}" ]]; then
        refuse 'Main-session script file cannot be read (fail closed); use a Workflow.'
    fi
    if ! text="$(cat -- "${path}")"; then
        refuse 'Main-session script file cannot be read (fail closed); use a Workflow.'
    fi
    if mentions_tests "${text}"; then
        refuse 'Main-session script tests or verification belong in a Workflow.'
    fi
}

check_launch() {
    local launch="$1" lead tool index
    local -a words=()
    while :; do
        launch="$(_hook_strip_wrappers "${launch}")"
        lead="$(hook_timeout_lead "${launch}")"
        [[ -n "${lead}" ]] || break
        launch="${launch#"${lead}"}"
    done
    read -r -a words <<<"${launch}"
    tool="$(hook_word "${words[0]:-}")"
    if [[ "${tool##*/}" == xargs ]]; then
        local _HOOK_LONG_VALUE_OPTS="${_HOOK_LONG_VALUE_OPTS} --arg-file --eof --replace --max-lines --max-args --max-procs --max-chars --delimiter --process-slot-var "
        index="$(_hook_after_opts 0 aEILnPsd "${words[@]}")"
        check_launch "${words[*]:index}"
    elif [[ "${tool##*/}" == git ]]; then
        check_git "${words[@]:1}"
    elif [[ "${tool##*/}" == just || "${tool##*/}" == docker ]]; then
        check_tests "${tool##*/}" "${words[@]:1}"
    elif [[ "${tool##*/}" == bash || "${tool##*/}" == sh ]]; then
        check_script "${words[@]:1}"
    fi
}

check_indirect() {
    local text="$1"
    local indirect='(^|[^[:alnum:]_.-])(eval|xargs|bash|sh|dash|zsh|ksh|fish|python[0-9.]*|perl|ruby|node|php|awk)([^[:alnum:]_.-]|$)'
    local git_write='(^|[^[:alnum:]_.-])git[[:space:]]+([^;|&]*[[:space:]])?(commit|merge|rebase|push|cherry-pick|revert|am|reset|restore|stash|apply)([^[:alnum:]_.-]|$)'
    local checkout='(^|[^[:alnum:]_.-])git[[:space:]][^;|&]*checkout[[:space:]][^;|&]*--([[:space:]]|$)'
    local docker='(^|[^[:alnum:]_.-])docker[[:space:]][^;|&]*bats([^[:alnum:]_.-]|$)'
    if [[ "${text}" =~ ${indirect} ]] && \
        { [[ "${text}" =~ ${git_write} || "${text}" =~ ${checkout} || "${text}" =~ ${docker} ]] || mentions_tests "${text}"; }; then
        refuse 'Indirect execution mentions a restricted main-session action.'
    fi
}

check_edit() {
    local cwd path common main root relative
    cwd="$(hook_field '.cwd')"
    [[ -n "${cwd}" ]] || cwd="${HOOK_REPO_ROOT}"
    path="$(hook_field '.tool_input.file_path // .tool_input.notebook_path')"
    [[ -n "${path}" ]] || return 0
    [[ "${path}" == /* ]] || path="${cwd}/${path}"
    path="$(realpath -m -- "${path}")"
    common="$(git -C "${HOOK_REPO_ROOT}" rev-parse --path-format=absolute --git-common-dir)"
    main="$(dirname -- "${common}")"
    for root in "$(hook_worktree_root "${main}")" "$(dirname -- "${main}")/worktree"; do
        root="$(realpath -m -- "${root}")"
        [[ "${path}" == "${root}" || "${path}" == "${root}/"* ]] || continue
        relative="${path#"${root}/"}"
        [[ ! "${relative}" =~ ^[^/]+/\.agents/memory(/|$) ]] || return 0
        refuse 'Main-session file edits in sibling worktrees belong in a Workflow.'
    done
}

main() {
    hook_read_input
    hook_subagent_call && hook_allow
    local launch command
    if [[ "$(hook_field '.tool_name')" == Bash ]]; then
        command="$(hook_command)"
        check_indirect "${command}"
        while IFS= read -r launch; do
            check_launch "${launch}"
        done < <(hook_subcommands_raw "${command}")
    elif [[ "$(hook_field '.tool_name')" =~ ^(Edit|Write|MultiEdit|NotebookEdit)$ ]]; then
        check_edit
    fi
    hook_allow
}

main "$@"
