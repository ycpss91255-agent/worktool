#!/usr/bin/env bash
# lib/git_common_dir.sh - the extra Git mount a container needs for a
# linked worktree (#467, #1097).
#
# A linked worktree's .git is a FILE that points into the main checkout's
# common Git directory, outside the worktree. A container that bind-mounts
# only the worktree then fails every git command ("not a git repository").
# Mounting the common directory read-only at its own absolute path fixes
# that; a plain clone (.git is a directory) needs nothing extra.
#
# Public API:
#   git_common_dir_mount <repo_root>
#       stdout: "<dir>:<dir>:ro" for a linked worktree, nothing for a plain
#       clone. Returns 1 when the common directory cannot be resolved
#       (git's own diagnostic stays on stderr).
#
# This is a library: it defines functions and must be sourced, not executed.

git_common_dir_mount() {
    local _root="$1" _dir
    [[ -f "${_root}/.git" ]] || return 0
    _dir="$(git -c "safe.directory=${_root}" -C "${_root}" \
        rev-parse --path-format=absolute --git-common-dir)" || return 1
    [[ -n "${_dir}" ]] || return 1
    printf '%s:%s:ro\n' "${_dir}" "${_dir}"
}
