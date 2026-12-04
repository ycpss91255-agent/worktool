#!/usr/bin/env bash
# realbox.sh - the real-machine (group `realbox`) acceptance items of M3:
# 5.1, 5.2, 5.3 and 5.4 of doc/acceptance.md, as a script instead of as shell logic
# embedded in the document.
#
# WHY THIS EXISTS
#   The M3 checklist carried three long bash blocks the maintainer was told to
#   paste verbatim. A document cannot be linted and cannot be tested, and the
#   blocks had rotted in one specific direction: every `$(...)` whose status
#   nobody read, every pipeline whose first stage could die unnoticed, and
#   every count that could not tell "nothing matched" from "the input was
#   never there" is a way for a FAILURE TO READ AS A PASS. Removing that is
#   the point of this script, so these are rules, not style:
#
#     - every command substitution is assigned first and its status checked
#       before its value is used (an empty string is never evidence);
#     - every pipeline is judged by PIPESTATUS or by `set -o pipefail`, never
#       by its last stage alone;
#     - `distrobox list` is captured before it is parsed, so a broken list
#       cannot become "the box does not exist" - the one answer that would let
#       this script create or destroy something it must not touch;
#     - `grep`'s exit 1 ("matched nothing") is kept apart from its exit >= 2
#       ("could not read the file"), and a count is validated as a number
#       before it is compared;
#     - anything this environment cannot do (a missing tool or no graphical
#       session for automatic window evidence) is REPORTED and exits non-zero.
#       Nothing is skipped quietly.
#
#   The primitives that enforce this live in lib/guard.sh; the config backup
#   and restore machinery of 5.2 lives in lib/config_backup.sh.
#
# GROUP realbox
#   These items build a real distrobox, rewrite the real ghostty / worktool
#   configs under $XDG_CONFIG_HOME and the real distrobox.conf, so:
#     - the backup set is the WHOLE set of files `just box setup` can write,
#       and 5.2 refuses to start when any of them cannot be backed up: the
#       both Ghostty files and distrobox.conf may be changed by setup;
#     - they refuse to run without the explicit --allow-real-box opt-in;
#     - they refuse when a box named `dev` already exists, and never delete a
#       box this run did not create;
#     - ownership requires confirmed absence before assemble and a listed
#       box afterward, including nonzero interrupted assemble; cleanup
#       confirms ownership after signal forwarding has stopped;
#     - cleanup and restore run on EXIT INT TERM HUP, and a failed cleanup
#       fails the whole run.
#
# NO GITHUB ON THE TEST MACHINE (#1102)
#   The machine these items run on is throw-away and has no gh and no GitHub
#   login. 5.1, 5.3 and 5.4 therefore never post anything: each writes one
#   self-contained record file (lib/realbox_record.sh) and prints its path.
#   Copy it to the development machine and run `just test publish <record>`
#   (script/verify/publish.sh), which posts it, reads it back by comment id
#   and compares it byte for byte.
#
# USAGE
#   script/verify/realbox.sh --allow-real-box            # 5.1-5.4
#   script/verify/realbox.sh --allow-real-box 5.1        # one item
#   script/verify/realbox.sh --allow-real-box 5.2.3      # restore only
#   script/verify/realbox.sh --help
#
#   With no item the four items run in order and stop at the first failure.
#   Every check prints the same human-readable lines doc/acceptance.md shows.
#
# This script owns its option validation: an unknown option is refused with
# `realbox.sh: unknown option '<x>' (see --help)` on stderr, exit 2.
#
# Exit codes: 0 pass, 1 a check failed, 2 the command line or the opt-in is
# wrong (nothing ran); 3 a required tool is unavailable or acceptance is inconclusive.
#
# Expected failures are handled explicitly; checks run in conditionals so
# their own exit codes and diagnostics decide the acceptance verdict.
# shellcheck source-path=.
set -euo pipefail

# --- Paths -------------------------------------------------------------------
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
REPO_ROOT="$(cd -- "${SCRIPT_DIR}/../.." && pwd -P)"
LIB_DIR="${REPO_ROOT}/lib"

# shellcheck source=lib/guard.sh
source "${LIB_DIR}/guard.sh"
# shellcheck source=lib/verify_run.sh
source "${LIB_DIR}/verify_run.sh"
# shellcheck source=lib/manifest.sh
source "${LIB_DIR}/manifest.sh"
# shellcheck source=lib/distrobox_manager.sh
source "${LIB_DIR}/distrobox_manager.sh"
# shellcheck source=lib/rootless_home.sh
source "${LIB_DIR}/rootless_home.sh"
# shellcheck source=lib/head_sha.sh
source "${LIB_DIR}/head_sha.sh"
# shellcheck source=lib/realbox_record.sh
source "${LIB_DIR}/realbox_record.sh"
# shellcheck source=script/verify/config_backup_paths.sh
source "${SCRIPT_DIR}/config_backup_paths.sh"

# shellcheck source=lib/realbox_interrupt.sh
source "${LIB_DIR}/realbox_interrupt.sh"

# --- Defaults (overridable on the command line) ------------------------------
# Accepted for command-line parity with publish.sh; nothing is posted from
# here, so no repository default is needed.
REPO=""
ISSUE="22"
MANIFEST_BOX="$(manifest_name "${REPO_ROOT}/box/dev.ini")" || exit 1
BOX="${MANIFEST_BOX}"
DECOY_IMAGE="ubuntu:24.04"
OPT_IN=0
COMMENT_TAG=""
# Where the items write their record files; empty = the documented default
# ${XDG_STATE_HOME:-$HOME/.local/state}/worktool/realbox-records (#1102).
RECORD_DIR=""

# Every external call is wrapped in `timeout`, so a hung distrobox / just / gh
# fails the run instead of stalling it forever.
TIMEOUT_SHORT=180
TIMEOUT_LONG=1800

# The enter-latency budget of M3 5.1, in milliseconds. It is BOTH what `just
# box bench` is handed as --max-ms and what this script compares the measured
# shell median against, so the threshold the document publishes and the
# threshold the run enforces cannot drift apart.
BENCH_MAX_MS=300
BENCH_RUNS=10

# The items `no argument` runs, in order.
ITEMS_ALL=(5.1 5.2 5.3 5.4)

# --- Usage -------------------------------------------------------------------
_usage_error() {
    printf 'realbox.sh: %s (see --help)\n' "$1" >&2
}

_usage() {
    cat >&2 <<'EOF'
Usage: realbox.sh --allow-real-box [options] [item ...]

Run the real-machine (realbox) acceptance items of M3 from doc/acceptance.md
on THIS machine. With no item, 5.1, 5.2, 5.3 and 5.4 run in order and stop at the
first failure.

Items:
  5.1     Real-machine bench: build the box, measure the enter latency,
          write the three numbers into a record file and print its path.
          Removes the box it created, on success and on interrupt.
  5.2     Ghostty window chain: back up every config `just box setup` can
          write (Ghostty legacy config, config.ghostty, the worktool state file
          and distrobox.conf) plus the Ghostty init log under $XDG_CACHE_HOME,
          apply the managed blocks, prove the user's own
          content survived, reload an already running Ghostty, then verify
          the new fish mount namespace differs from the host and matches this
          run's dev container, then restore everything and remove the box.
  5.2.1   5.2 step 1 only (back up; refuses unless the whole set is coverable).
  5.2.2   5.2 step 2 only (re-validate the published backup, apply, then
          check the user's own content survived and verify a new fish automatically).
  5.2.3   5.2 step 3 only (restore). The recovery entry: safe to run alone
          after an interrupt, and a no-op when there is no backup.
          Run 5.2.1 and 5.2.2, then do the manual herdr checks before 5.2.3.
  5.3     Negative: with a `dev` box present, prove 5.1 and 5.2 step 2 refuse
          instead of deleting it. Creates and removes its own decoy box.

  5.4     Automatic interrupt matrix: assemble/bench x INT/TERM/HUP.
          Observes box creation or a bench diagnostic; checks signal status,
          cleanup, private HOME/herdr, host state and that no cell left a
          record file (no GitHub access is used or needed). Writes one record
          file of every cell it ran.
          No keyboard input; refuses existing boxes; preserves failed evidence.
          Busy-host bench cells are inconclusive (exit 3); re-run when idle.
          Any failed cell or cleanup takes precedence (exit 1).

Options:
  -l, --list         List the item ids and their titles, then exit without running checks.
                     No --allow-real-box is needed; no box or config is touched.
  --allow-real-box   Required to run checks. Says you accept that this run creates and
                     removes a distrobox, rewrites the ghostty and worktool
                     configs under $XDG_CONFIG_HOME, and writes record files.
  --record-dir DIR   Directory the 5.1, 5.3 and 5.4 record files are written to
                     (default: $XDG_STATE_HOME/worktool/realbox-records, or
                     $HOME/.local/state/worktool/realbox-records). Copy the
                     printed record to the development machine and run
                     `just test publish <record>` there; this machine needs
                     no gh and no GitHub login.
  --repo OWNER/NAME  Accepted and ignored here (nothing is posted from this
                     machine); give it to `just test publish`.
  --issue N          Accepted and ignored here; give it to `just test publish`.
  --comment-tag TAG  Prefix the first line of the record with TAG (e.g.
                     '[codex]'). Agents must pass their own tag.
  --box NAME         Must match the box name in box/dev.ini (shipped: dev).
                     The manifest decides the box name; omission uses it.
                     A mismatch exits 2 before any side effect.
  --image REF        Image 5.3 builds its decoy box from (default: ubuntu:24.04).
  -h, --help         Show this help and exit 0.

Exit: 0 pass, 1 a check failed, 2 bad command line or missing --allow-real-box,
3 inconclusive or not runnable here, when any of these holds:
  - a required tool is unavailable;
  - the 5.1 bench reports a busy host;
  - 5.2 needs an unlocked desktop with a usable display;
  - in 5.2, 5.2.2 or 5.2.3, the Ghostty window IPC is unavailable,
    no new shell is confirmed before the window deadline,
    or window ownership cannot be determined;
  - a 5.4 bench cell is inconclusive (interrupt-matrix: INCONCLUSIVE).
Cleanup failure takes precedence over an inconclusive bench (exit 1).

5.2.3 tool preflight:
  - Disk restore: distrobox just timeout awk sha256sum grep cut readlink cp rm
    rmdir mkdir id ps find cmp stat touch date sleep, plus mktemp for the run guard.
    If any is missing, disk restore does not start and applied configs stay in place.
  - Window verification: ghostty gapplication and external kill (also
    uses sleep and mktemp). This stage runs after disk restore only when the backup has
    processes-before. A missing window tool leaves verification inconclusive
    (restore-files-ok=1, restore-window-ok=0).
EOF
}

# --- Wrappers around the two long-running tools ------------------------------

# `just` always runs from the repo root, so the root justfile is the one found
# whatever directory the maintainer invoked this script from.
_just() {
    (
        # Subshells reset active handlers; install them before verify_run saves them.
        trap 'exit 130' INT
        trap 'exit 143' TERM
        trap 'exit 129' HUP
        cd -- "${REPO_ROOT}" && verify_run "${TIMEOUT_LONG}" just "$@"
    )
}

# Confirm the absent-before/listed-after evidence outside the signalled group.
_confirm_box_ownership() {
    local dir="$1" rc=0 id recorded operation="${3:-assemble}"
    [[ -e "${dir}/created-box" || -e "${dir}/${operation}-started" || -e "${dir}/${operation}-success" ]] || return 0
    id="$(guard_box_id "${BOX}" "${TIMEOUT_SHORT}")" || rc=$?
    [[ "${operation}" != assemble || "${rc}" -ne 1 || ! -e "${dir}/created-box" ]] || return 0
    if [[ "${rc}" -eq 1 && ! -e "${dir}/${operation}-success" ]]; then
        # Retire this attempt so a later restore cannot claim an unrelated box.
        rm -f -- "${dir}/assemble-started" || return 1
        return 0
    fi
    if [[ "${rc}" -ne 0 ]]; then
        if [[ "${rc}" -eq 1 && -e "${dir}/${operation}-success" ]]; then
            guard_fail "${operation} returned 0 but box '${BOX}' is not listed"
        else
            guard_fail "cannot confirm box '${BOX}' after ${operation} (list status ${rc})"
        fi
        return 1
    fi
    [[ "${id}" =~ ^[0-9a-fA-F]+$ ]] || {
        guard_fail "cannot identify box '${BOX}'; keeping ownership evidence"
        return 1
    }
    if [[ -e "${dir}/created-box" ]]; then
        recorded="$(cat -- "${dir}/created-box")" || return 1
        [[ -n "${recorded}" ]] || {
            guard_fail "legacy empty created-box marker at ${dir}/created-box; ownership is unknown; inspect and remove the box manually if appropriate, then remove the marker and retry cleanup"
            return 1
        }
        [[ "${recorded}" == "${id}" ]] || {
            guard_fail "box '${BOX}' ID differs from this run; keeping ownership evidence"
            return 1
        }
        return 0
    fi
    [[ "${2:-}" == record ]] || {
        guard_fail "box '${BOX}' has no recorded ID from this run; keeping ownership evidence"
        return 1
    }
    printf '%s\n' "${id}" >"${dir}/created-box" || {
        guard_fail "cannot record box ownership at ${dir}/created-box"
        return 1
    }
}

# Consume the active run's final confirmation before any restore interaction.
_finish_box_confirmation() {
    local dir="$1" mode=''
    if [[ "${_ASSEMBLE_CONFIRM_DIR:-}" == "${dir}" ]]; then
        mode=record
    fi
    _ASSEMBLE_CONFIRM_DIR=''
    _confirm_box_ownership "${dir}" "${mode}"
}

# A rootless Docker box cannot traverse the private backup directory. Use
# an adjacent HOME and record its identity before allowing later cleanup.
_owned_box_home() {
    if [[ -f "$1/rootless-home" ]]; then
        printf '%s.box-home\n' "$1"
    else
        printf '%s/box-home\n' "$1"
    fi
}

_rootless_home_owned() {
    local _dir="$1" _path="$1.box-home" _identity
    # The identity marker lives in the user's 0700 backup or scratch directory.
    # The path checks and stat are separate, so cleanup verifies the identity
    # again after Docker binds the sibling HOME.
    [[ -d "${_path}" && ! -L "${_path}" && -O "${_path}" && ! -L "${_dir}/rootless-home" ]] || return 1
    _identity="$(stat -c '%d:%i' -- "${_path}")" || return 1
    [[ "${_identity}" == "$(<"${_dir}/rootless-home")" ]]
}

_prepare_owned_box_home() {
    local _dir="$1" _manager _rc=0
    _manager="$(distrobox_manager "${XDG_CONFIG_HOME:-${HOME}/.config}")" || return 1
    rootless_home_engine "${_manager}" guard_timed "${TIMEOUT_SHORT}" || _rc=$?
    case "${_rc}" in
        0) ;;
        1) return 0 ;;
        *) guard_fail "cannot determine whether Docker is rootless"; return 1 ;;
    esac
    if [[ -e "${_dir}/rootless-home" || -L "${_dir}/rootless-home" ]]; then
        _rootless_home_owned "${_dir}" || {
            guard_fail "cannot confirm ownership of the rootless box HOME at ${_dir}.box-home"
            return 1
        }
        return 0
    fi
    mkdir -m 700 -- "${_dir}.box-home" || return 1
    if ! stat -c '%d:%i' -- "${_dir}.box-home" >"${_dir}/rootless-home"; then
        rmdir -- "${_dir}.box-home" || log_warn "could not remove empty box HOME at ${_dir}.box-home"
        return 1
    fi
}

# Record only directories this run creates with a successful mkdir. The
# backup directory keeps the identities available to a separate 5.2.3.
_prepare_host_herdr_mount() (
    trap '' INT TERM HUP
    local dir="$1" path name identity
    for name in config herdr; do
        path="${HOME%/}/.config"
        if [[ "${name}" == herdr ]]; then path+=/herdr; fi
        [[ ! -d "${path}" ]] || continue
        if ! mkdir -- "${path}"; then
            [[ -d "${path}" ]] && continue
            guard_fail "cannot prepare host Herdr mount directory: ${path}"
            return 1
        fi
        if ! identity="$(stat -c '%d:%i' -- "${path}")" ||
            ! printf '%s\n%s\0' "${identity}" "${path}" >"${dir}/host-herdr-${name}"; then
            rmdir -- "${path}" || log_warn "could not remove ${path}"
            guard_fail "cannot record ownership of ${path}"
            return 1
        fi
    done
)

_cleanup_host_herdr_dir() {
    local marker="$1/host-herdr-$2" path="${HOME%/}/.config" identity recorded recorded_path
    [[ -e "${marker}" || -L "${marker}" ]] || return 0
    if [[ "$2" == herdr ]]; then path+=/herdr; fi
    if [[ ! -f "${marker}" || -L "${marker}" ]] ||
        ! { IFS= read -r recorded && IFS= read -r -d '' recorded_path; } <"${marker}" ||
        [[ "${recorded_path}" != "${path}" ]]; then
        guard_fail "cannot verify the original host Herdr path from ${marker}"
        return 1
    fi
    if [[ -e "${path}" || -L "${path}" ]]; then
        if [[ ! -d "${path}" || -L "${path}" ]] ||
            ! identity="$(stat -c '%d:%i' -- "${path}")" ||
            [[ "${identity}" != "${recorded}" ]]; then
            guard_fail "cannot confirm ownership of host Herdr directory: ${path}"
            return 1
        fi
        rmdir -- "${path}" || { guard_fail "cannot remove host Herdr directory: ${path}"; return 1; }
    fi
    rm -f -- "${marker}"
}

_cleanup_host_herdr_mount() {
    _cleanup_host_herdr_dir "$1" herdr && _cleanup_host_herdr_dir "$1" config
}

# Keep the actual assemble result even when supervision returns a signal.
_assemble_owned_box() {
    # Only this invocation may finish confirmation after stopping its children.
    _ASSEMBLE_CONFIRM_DIR="$1"
    (
        local rc=0
        trap 'exit 130' INT
        trap 'exit 143' TERM
        trap 'exit 129' HUP
        cd -- "${REPO_ROOT}" || exit 1
        _refuse_preexisting_box "No ownership without confirmed absence." || exit 1
        _prepare_owned_box_home "$1" || exit 1
        _prepare_host_herdr_mount "$1" || exit 1
        : >"$1/assemble-started" || exit 1
        verify_run "${TIMEOUT_LONG}" bash -c "
            set -euo pipefail
            trap ':' INT TERM HUP
            $(declare -f guard_fail)
            dir=\"\$1\"
            mkdir -p -- \"\${dir}/assemble-tmp\" || {
                guard_fail \"cannot create assemble temp dir at \${dir}/assemble-tmp\" || exit 2
            }
            TMPDIR=\"\${dir}/assemble-tmp\" just box assemble --home \"\$2\" || exit 1
            : >\"\${dir}/assemble-success\" || {
                guard_fail \"cannot record assemble success at \${dir}/assemble-success\" || exit 2
            }
        " _ "$1" "$(_owned_box_home "$1")" || rc=$?
        verify_restore_allowed || exit 1
        # Deadline cleanup can kill the inner shell before it reports failure.
        # Report from the surviving supervisor after its process group stops.
        # Inner status 2 identifies a stage failure outside the assemble command.
        # Assemble's own nonzero status is normalized to 1 inside the group.
        if [[ "${rc}" -eq 2 ]]; then
            rc=1
        elif [[ "${rc}" -ne 0 ]]; then
            printf '[FAIL] just box assemble failed\n' >&2
        fi
        _confirm_box_ownership "$1" record || exit 1
        exit "${rc}"
    )
}

# Refuse before creating anything: a box we did not make is never ours to
# delete. $1 is the tail of the message (it differs between 5.1 and 5.2).
_BOX_REFUSAL_CONFIRMED=0
_refuse_preexisting_box() {
    local _e
    guard_box_exists "${BOX}" "${TIMEOUT_SHORT}"
    _e=$?
    case "${_e}" in
        2)
            guard_fail "cannot tell whether '${BOX}' exists -- distrobox list failed or its output could not be parsed; refusing to create or delete anything"
            return 1
            ;;
        0)
            _BOX_REFUSAL_CONFIRMED=1
            guard_fail "a distrobox named '${BOX}' already exists -- refusing. $1"
            return 1
            ;;
    esac
    return 0
}

# Remove a box this run claimed, then decide only on the final existence
# check: `distrobox rm` legitimately fails when there is nothing to remove
# (interrupted before the box existed), and "cannot tell" (2) is not "gone" (1).
_drop_owned_box() {
    local _e
    guard_timed "${TIMEOUT_SHORT}" distrobox rm -f "${BOX}" >/dev/null 2>&1
    guard_box_exists "${BOX}" "${TIMEOUT_SHORT}"
    _e=$?
    [[ "${_e}" -eq 1 ]]
}

# Address the confirmed container ID and the run-private default socket.
# Wait for the socket to disappear before removal can hide a failed stop.
_stop_owned_herdr() {
    local dir="$1" allow_stale="${2:-}" home manager id current_id uid gid deadline state probe rc=0
    home="$(_owned_box_home "${dir}")"
    if [[ -f "${dir}/rootless-home" && ( -e "${home}" || -L "${home}" ) ]]; then
        _rootless_home_owned "${dir}" || return 1
    fi
    local socket="${home}/.config/herdr/herdr.sock"
    [[ -e "${socket}" || -L "${socket}" ]] || return 0
    current_id="$(guard_box_id "${BOX}" "${TIMEOUT_SHORT}")" || rc=$?
    [[ "${rc}" -ne 1 ]] || return 0
    [[ "${rc}" -eq 0 ]] || return 1
    read -r id <"${dir}/created-box" || return 1
    [[ "${id}" == "${current_id}" ]] || return 1
    if [[ ! -S "${socket}" || -L "${socket}" || -L "${home}" ||
        -L "${home}/.config" || -L "${home}/.config/herdr" ]]; then
        guard_fail "refusing to stop herdr through an unexpected socket path: ${socket}"
        return 1
    fi
    manager="$(distrobox_manager "${XDG_CONFIG_HOME:-${HOME}/.config}")" || return 1
    uid="$(id -u)" || return 1
    gid="$(id -g)" || return 1
    # The explicit socket controls the local API and client targets in herdr
    # 0.9.5 once the named session override is removed. Drop HERDR_ENV too
    # so this invocation does not inherit the context of an existing pane.
    if ! guard_timed "${TIMEOUT_SHORT}" "${manager}" exec --user "${uid}:${gid}" "${id}" \
        env -u HERDR_SESSION -u HERDR_ENV "HERDR_SOCKET_PATH=${socket}" herdr server stop \
        </dev/null >&2; then
        [[ "${allow_stale}" == allow-stale ]] || return 1
        # An exited container cannot run an exec probe or its herdr server.
        if state="$(guard_timed "${TIMEOUT_SHORT}" "${manager}" inspect --format '{{.State.Status}}' "${id}" </dev/null)" &&
            [[ "${state}" == exited || "${state}" == stopped ]]; then
            log_info "owned box is stopped; removing the herdr socket with the box HOME"
            return 0
        fi
        # Probe as the same user in the same container. Ubuntu's perl-base
        # exposes the connect errno without relying on herdr's error wording.
        # Use a relative socket name to stay within the Unix path limit.
        probe="$(guard_timed "${TIMEOUT_SHORT}" "${manager}" exec --user "${uid}:${gid}" "${id}" \
            perl -MSocket -MErrno=ECONNREFUSED -e "
                chdir \$ARGV[0] or die \"chdir: \$!\";
                my \$path = 'herdr.sock';
                exit 1 if !-S \$path || -l \$path;
                socket(my \$sock, AF_UNIX, SOCK_STREAM, 0) or die \"socket: \$!\";
                exit 1 if connect(\$sock, sockaddr_un(\$path));
                die \"connect: \$!\" unless \$! == ECONNREFUSED;
                print \"connection-refused\n\";
            " -- "${socket%/*}" </dev/null)" || return 1
        [[ "${probe}" == connection-refused ]] || return 1
        log_info "owned herdr socket refused the connection; removing it with the box HOME"
        return 0
    fi
    deadline=$((SECONDS + TIMEOUT_SHORT))
    while [[ -e "${socket}" || -L "${socket}" ]]; do
        ((SECONDS < deadline)) || return 1
        sleep 0.1 || return 1
    done
}

# Report and remove only the isolated HOME assigned to this run's box.
_box_state_report() {
    local _when="$1" _home="$2" _h=0 _herdr=0
    [[ ! -e "${_home}" && ! -L "${_home}" ]] || _h=1
    [[ ! -e "${_home}/.config/herdr" && ! -L "${_home}/.config/herdr" ]] || _herdr=1
    printf 'box-state %s: home=%s herdr=%s\n' "${_when}" "${_h}" "${_herdr}"
    [[ "${_when}" != after-cleanup || "${_h}" -eq 0 ]]
}

_box_state_cleanup() {
    local _home="$1" _rc=0
    _box_state_report before-cleanup "${_home}" || return 1
    if [[ -e "${_home}" || -L "${_home}" ]]; then
        rm -rf -- "${_home}" || _rc=1
    fi
    _box_state_report after-cleanup "${_home}" || _rc=1
    [[ "${_rc}" -eq 0 ]] || guard_fail "box HOME state survived cleanup at ${_home}"
    return "${_rc}"
}

_owned_box_home_cleanup() {
    local _dir="$1" _home
    _home="$(_owned_box_home "${_dir}")"
    if [[ -f "${_dir}/rootless-home" && ( -e "${_home}" || -L "${_home}" ) ]]; then
        _rootless_home_owned "${_dir}" || {
            guard_fail "cannot confirm ownership of the rootless box HOME at ${_home}"
            return 1
        }
        _box_state_report before-cleanup "${_home}" || return 1
        if ! rootless_home_empty "${_home}" "${TIMEOUT_SHORT}" "$(<"${_dir}/rootless-home")" \
            || ! rmdir -- "${_home}"; then
            _box_state_report after-cleanup "${_home}" || guard_fail "box HOME state survived cleanup at ${_home}"
            return 1
        fi
        _box_state_report after-cleanup "${_home}"
        return
    fi
    _box_state_cleanup "${_home}"
}

# Keep a NUL-delimited inventory: filenames and sockets need no text parsing.
_host_state_list() {
    local _path="${HOME}/${BOX}-box"
    if [[ -e "${_path}" || -L "${_path}" ]]; then
        find "${_path}" -depth -print0 || return 1
    fi
}

_host_state_snapshot() {
    local _present=0
    guard_require find sort cmp || return $?
    [[ ! -e "${HOME}/${BOX}-box" && ! -L "${HOME}/${BOX}-box" ]] || _present=1
    printf 'host-state baseline: present=%s\n' "${_present}"
    _host_state_list | sort -z >"$1/host-state-baseline" \
        || { guard_fail "cannot inventory host default HOME"; return 1; }
}

_host_state_new() {
    local _dir="$1" _path
    local -A _existing=()
    [[ -f "${_dir}/host-state-baseline" ]] \
        || { guard_fail "no host state baseline; refusing to delete user data"; return 1; }
    while IFS= read -r -d '' _path; do
        _existing["${_path}"]=1
    done <"${_dir}/host-state-baseline"
    _host_state_list >"${_dir}/host-state-current" \
        || { guard_fail "cannot inspect host default HOME"; return 1; }
    : >"${_dir}/host-state-new" || return 1
    while IFS= read -r -d '' _path; do
        [[ -n "${_existing[${_path}]+present}" ]] && continue
        printf '%s\0' "${_path}" >>"${_dir}/host-state-new" || return 1
    done <"${_dir}/host-state-current"
}

_host_state_report() {
    local _dir="$1" _when="$2" _path _n=0
    _host_state_new "${_dir}" || return 1
    while IFS= read -r -d '' _path; do _n=$((_n + 1)); done <"${_dir}/host-state-new"
    printf 'host-state %s: new=%s\n' "${_when}" "${_n}"
    [[ "${_when}" != after-cleanup || "${_n}" -eq 0 ]]
}

_host_state_cleanup() {
    local _dir="$1" _path _n=0 _rc=0
    _host_state_report "${_dir}" before-cleanup || return 1
    # Ownership is limited to the explicitly supplied, run-private box-home
    # (cleaned by _box_state_cleanup). Neither a baseline delta nor the
    # created-box marker proves ownership under the host default HOME: no
    # product/distrobox paths are attributed there when --home is supplied.
    # Keep every new path, including directories and sockets, for inspection.
    while IFS= read -r -d '' _path; do
        _n=$((_n + 1))
        log_warn "host-state kept unknown path: ${_path}"
    done <"${_dir}/host-state-new"
    printf 'host-state kept-unknown=%s\n' "${_n}"
    _host_state_report "${_dir}" after-cleanup || _rc=1
    [[ "${_rc}" -eq 0 ]] || guard_fail "host default HOME contains unattributed new paths; preserved for inspection"
    return "${_rc}"
}

# --- Cleanup stack -----------------------------------------------------------
# Items push a token; the token is run either explicitly (normal path) or by
# the EXIT / INT / TERM / HUP trap (interrupt path), in reverse order. A
# cleanup that fails makes the whole run non-zero.
CLEANUP_STACK=()

_cleanup_push() { CLEANUP_STACK+=("$1"); }

# Dispatch by token rather than by indirect function name, so every cleanup
# has a visible call site.
_cleanup_run() {
    verify_restore_allowed || return 1
    case "$1" in
        51) _51_cleanup ;;
        52-abort-backup) cfgbk_abort ;;
        52-restore) _52_cleanup_report ;;
        52-window) _52_close_window ;;
        53) _53_cleanup ;;
        54) _54_cleanup ;;
        *) guard_fail "internal: unknown cleanup token '$1'"; return 1 ;;
    esac
}

# Report the full restore result, including owned box and host state.
_52_cleanup_report() {
    local _rc=0 _restore_rc=0 _validated=0
    guard_require date stat readlink grep sha256sum || return $?
    # Confirmation can update the backup's ownership markers; preserve them
    # too when a published backup is damaged.
    if [[ -f "${CFGBK_B}/manifest" ]]; then
        if ! cfgbk_restore_preflight; then
            printf 'cleanup-rc=1\n'
            _52_next 5.2.3
            return 1
        fi
        _validated=1
    fi
    _finish_box_confirmation "${CFGBK_B}" || _rc=1
    _52_step3_restore "${_validated}" || _restore_rc=$?
    [[ "${_rc}" -eq 1 ]] || _rc="${_restore_rc}"
    printf 'cleanup-rc=%s\n' "${_rc}"
    if [[ "${_rc}" -ne 0 ]]; then
        _52_next 5.2.3
    fi
    return "${_rc}"
}

# Keep the no-backup entry quiet while reporting actual restore cleanup.
_52_restore_only() {
    cfgbk_paths || return 1
    if [[ -d "${CFGBK_B}" ]]; then
        _52_cleanup_report
    else
        _52_step3_restore
    fi
}

# Pop the top token and run it; returns its status (0 when the stack is empty).
_cleanup_pop_run() {
    local _n="${#CLEANUP_STACK[@]}" _tok
    [[ "${_n}" -gt 0 ]] || return 0
    _tok="${CLEANUP_STACK[$((_n - 1))]}"
    unset "CLEANUP_STACK[$((_n - 1))]"
    _cleanup_run "${_tok}"
}

# Drop the top token without running it (what it would undo must survive).
_cleanup_drop() {
    local _n="${#CLEANUP_STACK[@]}"
    [[ "${_n}" -gt 0 ]] || return 0
    unset "CLEANUP_STACK[$((_n - 1))]"
}

_on_exit() {
    local _st=$? _crc=0
    # A signal can enter an inherited trap while Bash is forking a pipeline.
    # Only the registering shell owns the stack, child jobs and scratch paths.
    [[ "${BASHPID}" == "${REALBOX_OWNER_PID}" ]] || return "${_st}"
    trap '' INT TERM HUP
    trap - EXIT
    # An interrupted supervisor does not publish a matrix record.
    case "${_st}" in 129 | 130 | 143) _54_MATRIX_RC="" ;; esac
    # EXIT may run inside assemble's redirection or bench's pipeline.
    exec 1>&"${REALBOX_REPORT_FD}"
    # A signal may arrive while an isolated child call temporarily overrides
    # this variable. Restore the caller's cache root before locating backups.
    if [[ "${REALBOX_CACHE_WAS_SET}" == 1 ]]; then
        export XDG_CACHE_HOME="${REALBOX_HOST_CACHE}"
    else
        unset XDG_CACHE_HOME
    fi
    if verify_restore_allowed; then
        while [[ "${#CLEANUP_STACK[@]}" -gt 0 ]]; do
            _cleanup_pop_run || _crc=1
        done
        rmdir -- "${VERIFY_RUN_GUARD_DIR}" || _crc=1
        if [[ "${_52_REMIND:-0}" -eq 1 ]]; then
            printf '請維護者自行判斷開窗是否順暢（主觀項目，不影響 rc）。\n'
        fi
    else
        _crc=1
    fi
    [[ "${_crc}" -eq 0 ]] || _st=1
    _54_finalize "${_st}" || _st=$?
    exit "${_st}"
}

# =============================================================================
# 5.1  real-machine bench
# =============================================================================
_51_W=""
_51_RUN_ID=""
_51_PAYLOAD=""

_51_drop_owned_box() {
    local dir="$1" current_id recorded_id rc=0
    current_id="$(guard_box_id "${BOX}" "${TIMEOUT_SHORT}")" || rc=$?
    if [[ "${rc}" -eq 1 ]]; then
        return 0
    fi
    if [[ "${rc}" -ne 0 || ! "${current_id}" =~ ^[0-9a-fA-F]+$ ]] ||
        ! read -r recorded_id <"${dir}/created-box"; then
        guard_fail "cannot confirm box '${BOX}' ownership before removal; keeping ownership evidence"
        return 1
    fi
    if [[ "${recorded_id}" != "${current_id}" ]]; then
        guard_fail "box '${BOX}' ID differs from this run; keeping ownership evidence"
        return 1
    fi
    XDG_DATA_HOME="${dir}/data" _drop_owned_box || {
        guard_fail "box '${BOX}' survived cleanup -- remove it by hand"
        return 1
    }
}

_51_cleanup() {
    local _crc=0
    if [[ -n "${_51_W}" ]]; then
        _finish_box_confirmation "${_51_W}" || _crc=1
    fi
    if [[ "${_crc}" -eq 0 && -e "${_51_W}/created-box" ]]; then
        if XDG_CONFIG_HOME="${_51_W}/config" _stop_owned_herdr "${_51_W}"; then
            _51_drop_owned_box "${_51_W}" || _crc=1
        else
            guard_fail "cannot confirm the owned herdr server stopped"
            _crc=1
        fi
    fi
    if [[ "${_crc}" -eq 0 && -n "${_51_W}" ]]; then
        _owned_box_home_cleanup "${_51_W}" || _crc=1
        _host_state_cleanup "${_51_W}" || _crc=1
        _cleanup_host_herdr_mount "${_51_W}" || _crc=1
    fi
    if [[ "${_crc}" -eq 0 && -n "${_51_W}" ]]; then
        rm -rf -- "${_51_W}" || _crc=1
    fi
    printf 'cleanup-rc=%s\n' "${_crc}"
    return "${_crc}"
}

# True when decimal $1 <= decimal $2.
#
# The measurements are milliseconds with a fraction, and the shell has no
# float arithmetic; `awk` would do it, but this spec's own point is that a
# broken external tool must not decide a verdict, and awk is already the tool
# whose failure 5.1 treats as "cannot tell". So the comparison is done here:
# the integer parts as integers, then the fractions padded to a common width
# and compared as integers. `10#` keeps a leading zero from being read as
# octal. Both arguments have already been matched against the strict
# `[0-9]+(\.[0-9]+)?` shape below, so there is nothing else to parse.
_num_le() {
    local _ai="${1%%.*}" _bi="${2%%.*}" _af="" _bf=""
    [[ "$1" == *.* ]] && _af="${1#*.}"
    [[ "$2" == *.* ]] && _bf="${2#*.}"
    ((10#${_ai:-0} < 10#${_bi:-0})) && return 0
    ((10#${_ai:-0} > 10#${_bi:-0})) && return 1
    while [[ "${#_af}" -lt "${#_bf}" ]]; do _af="${_af}0"; done
    while [[ "${#_bf}" -lt "${#_af}" ]]; do _bf="${_bf}0"; done
    ((10#0${_af} <= 10#0${_bf}))
}

# The numbers of the three metric lines are internally consistent, and the
# shell median is inside the budget the run actually handed to `bench`.
#
# Shape alone is not an answer: `min=500 median=400 max=1` is three
# well-formed numbers, is not a measurement of anything, and would have
# passed. So min <= median <= max is asserted per metric, and the one
# threshold the document publishes - the enter-latency budget, measured on
# the shell median - is compared against ${BENCH_MAX_MS}, the same value
# `--max-ms` was given. A median equal to it passes, as in bench (#181).
_51_check_metric_values() {
    local _line _metric _min _med _max _bad=0
    local _re='^(enter|shell|inbox): min=([0-9]+(\.[0-9]+)?) median=([0-9]+(\.[0-9]+)?) max=([0-9]+(\.[0-9]+)?) ms$'
    while IFS= read -r _line; do
        [[ -n "${_line}" ]] || continue
        if [[ ! "${_line}" =~ ${_re} ]]; then
            guard_fail "bench line '${_line}' is not a metric line"
            _bad=1
            continue
        fi
        _metric="${BASH_REMATCH[1]}"
        _min="${BASH_REMATCH[2]}"
        _med="${BASH_REMATCH[4]}"
        _max="${BASH_REMATCH[6]}"
        if ! _num_le "${_min}" "${_med}" || ! _num_le "${_med}" "${_max}"; then
            guard_fail "${_metric}: min=${_min} median=${_med} max=${_max} is not min <= median <= max, so it is not a measurement of ten runs"
            _bad=1
        fi
        if [[ "${_metric}" == shell ]] && ! _num_le "${_med}" "${BENCH_MAX_MS}"; then
            guard_fail "shell median ${_med} ms exceeds the --max-ms ${BENCH_MAX_MS} this run passed to bench"
            _bad=1
        fi
    done <"${_51_W}/three.txt"
    return "${_bad}"
}

# Extract the three metric lines and prove there is exactly one of each.
_51_collect_metrics() {
    local _grc _n _k
    grep -E '^(enter|shell|inbox): min=[0-9]+(\.[0-9]+)? median=[0-9]+(\.[0-9]+)? max=[0-9]+(\.[0-9]+)? ms$' \
        -- "${_51_W}/bench.txt" >"${_51_W}/three.txt"
    _grc=$?
    # 1 = matched nothing (a real answer, caught by the counts below);
    # >= 2 = could not read bench.txt, which must never become a count.
    [[ "${_grc}" -le 1 ]] \
        || { guard_fail "reading ${_51_W}/bench.txt failed (grep exited ${_grc})"; return 1; }
    [[ -f "${_51_W}/three.txt" ]] \
        || { guard_fail "grep produced no ${_51_W}/three.txt -- a count off a missing file is not a zero"; return 1; }
    _n="$(wc -l <"${_51_W}/three.txt")" \
        || { guard_fail "counting the bench lines failed"; return 1; }
    _n="${_n//[[:space:]]/}"
    [[ "${_n}" =~ ^[0-9]+$ ]] \
        || { guard_fail "wc printed '${_n}', which is not a count"; return 1; }
    # pipefail makes a broken `cut` fail the whole substitution instead of
    # letting `sort | wc -l` report a confident 0.
    _k="$(cut -d: -f1 <"${_51_W}/three.txt" | sort -u | wc -l)" \
        || { guard_fail "counting the distinct bench metrics failed"; return 1; }
    _k="${_k//[[:space:]]/}"
    [[ "${_k}" =~ ^[0-9]+$ ]] \
        || { guard_fail "wc printed '${_k}', which is not a count"; return 1; }
    { [[ "${_n}" -eq 3 ]] && [[ "${_k}" -eq 3 ]]; } \
        || { guard_fail "expected one enter/shell/inbox line each, got n=${_n} distinct=${_k}"; return 1; }
    _51_check_metric_values || return 1
    return 0
}

# Write this run's record file (#1102) and print `record=<path> run=<run id>
# head=<SHA>`. The test machine has no gh and no GitHub login, so nothing is
# posted here: the file is copied to the development machine and published
# with `just test publish <record>`. $5 is the raw result lines to keep.
_record_emit() {
    local _item="$1" _title="$2" _run_id="$3" _head="$4" _payload="$5" _host _tmp _path _dir
    _host="$(uname -sm)" || { guard_fail "uname failed"; return 1; }
    _dir="${RECORD_DIR:-${XDG_STATE_HOME:-${HOME}/.local/state}/worktool/realbox-records}"
    if [[ "${_item}" == 5.4 ]]; then
        # Once the final verdict is published, there is no payload file to clean up.
        _path="$(realbox_record_write "${_dir}" "${_item}" "${_title}" "${COMMENT_TAG}" "${_run_id}" \
            "${_head}" "${_host}" /dev/stdin distrobox just git <<<"${_payload}")" || return 1
        printf 'record=%s run=%s head=%s\n' "${_path}" "${_run_id}" "${_head}"
        return
    fi
    _tmp="$(mktemp "${TMPDIR:-/tmp}/wt-record-payload.XXXXXXXX")" \
        || { guard_fail "mktemp failed"; return 1; }
    if ! printf '%s\n' "${_payload}" >"${_tmp}"; then
        rm -f -- "${_tmp}"
        guard_fail "writing the record payload failed"
        return 1
    fi
    if ! _path="$(realbox_record_write "${_dir}" "${_item}" "${_title}" "${COMMENT_TAG}" "${_run_id}" \
        "${_head}" "${_host}" "${_tmp}" distrobox just git)"; then
        rm -f -- "${_tmp}"
        return 1
    fi
    rm -f -- "${_tmp}" || { guard_fail "removing ${_tmp} failed"; return 1; }
    printf 'record=%s run=%s head=%s\n' "${_path}" "${_run_id}" "${_head}"
}

_51_prepare_config() {
    local _config="${XDG_CONFIG_HOME:-${HOME%/}/.config}" _entry
    _config="${_config%/}"
    mkdir -p -- "${_51_W}/config" \
        || { guard_fail "creating scratch config failed"; return 1; }
    # Preserve all user config, including the container tool's store and
    # connection settings; only worktool's state writes belong in scratch.
    for _entry in "${_config}"/* "${_config}"/.[!.]* "${_config}"/..?*; do
        [[ -e "${_entry}" || -L "${_entry}" ]] || continue
        [[ "${_entry##*/}" != worktool ]] || continue
        ln -s -- "${_entry}" "${_51_W}/config/${_entry##*/}" \
            || { guard_fail "linking user config '${_entry}' failed"; return 1; }
    done
    # Keep the alias to the masked host Herdr root even on a clean host.
    # The assemble wrapper creates the mount point if it does not exist yet.
    if [[ "${_config}" == "${HOME%/}/.config" && ! -L "${_51_W}/config/herdr" ]]; then
        ln -s -- "${HOME%/}/.config/herdr" "${_51_W}/config/herdr" \
            || { guard_fail "linking the default Herdr config root failed"; return 1; }
    fi
    return 0
}

_51_body() {
    local _stamp _brc _trc
    _stamp="$(date -u +%Y%m%dT%H%M%SZ)" || { guard_fail "date failed"; return 1; }
    _51_RUN_ID="m3-51-${_stamp}-$$"
    _51_prepare_config || return 1

    XDG_DATA_HOME="${_51_W}/data" XDG_CACHE_HOME="${_51_W}/cache" XDG_CONFIG_HOME="${_51_W}/config" \
        _assemble_owned_box "${_51_W}" >/dev/null || return 1

    printf 'phase=first-start\n' >&2
    XDG_DATA_HOME="${_51_W}/data" XDG_CACHE_HOME="${_51_W}/cache" XDG_CONFIG_HOME="${_51_W}/config" \
        _just box enter --box "${BOX}" -- true </dev/null \
        || { guard_fail "just box enter failed during first start"; return 1; }

    printf 'phase=bench\n' >&2
    XDG_DATA_HOME="${_51_W}/data" XDG_CACHE_HOME="${_51_W}/cache" _just box bench --runs "${BENCH_RUNS}" --shell 'fish -c exit' \
        --max-ms "${BENCH_MAX_MS}" >"${_51_W}/bench-capture.txt"
    _brc=$?
    # A signalled tee can finish the pipeline before _just stops its group.
    # Wait for _just itself, then publish the captured metrics.
    tee "${_51_W}/bench.txt" <"${_51_W}/bench-capture.txt"
    _trc=$?
    printf 'rc=%s\n' "${_brc}"
    if [[ "${_brc}" -eq 3 ]]; then
        printf '[INCONCLUSIVE] item 5.1: host too busy (bench exit 3), re-run when idle\n' >&2
        return 3
    fi
    [[ "${_brc}" -eq 0 ]] || { guard_fail "just box bench exited ${_brc}"; return 1; }
    [[ "${_trc}" -eq 0 ]] \
        || { guard_fail "tee into ${_51_W}/bench.txt exited ${_trc} -- the captured bench output is not trustworthy"; return 1; }
    _51_collect_metrics || return 1
    # Keep the three lines past scratch cleanup; the record is written once
    # the cleanup has succeeded (item_51).
    _51_PAYLOAD="$(cat -- "${_51_W}/three.txt")" \
        || { guard_fail "reading the measured lines failed"; return 1; }
    return 0
}

_51_require_tools() {
    guard_require distrobox just mktemp timeout awk grep cut sort wc tee date uname mkdir ln \
        cat rm rmdir find cmp git sha256sum mv id sleep stat
}

# The commit this checkout measures, resolved before anything is created:
# a record without it cannot be tied to the acceptance head (#1096).
# Uncommitted changes would make the named head a lie, so they are refused.
_51_resolve_head() {
    _51_HEAD="$(head_sha "${REPO_ROOT}")" \
        || { guard_fail "cannot resolve the head commit of ${REPO_ROOT}; refusing to measure without a commit SHA"; return 1; }
    head_sha_clean "${REPO_ROOT}" \
        || { guard_fail "the checkout ${REPO_ROOT} does not match head ${_51_HEAD}; commit or stash, then re-run"; return 1; }
}

item_51() {
    _51_require_tools || return $?
    _51_resolve_head || return 1
    _refuse_preexisting_box \
        "This block deletes the box it creates, so rename or remove yours by hand first." \
        || return 1
    printf 'preexisting-dev=0\n'

    _51_W="$(mktemp -d "${TMPDIR:-/tmp}/wt-m3-51.XXXXXXXX")" \
        || { guard_fail "mktemp failed"; return 1; }
    [[ -d "${_51_W}" ]] \
        || { guard_fail "mktemp returned '${_51_W}', which is not a directory"; return 1; }

    _host_state_snapshot "${_51_W}" || return $?
    _cleanup_push 51
    local _rc=0
    _51_body || _rc=$?
    # Cleanup failure takes precedence over an inconclusive bench result.
    _cleanup_pop_run || _rc=1
    # The record claims a passed, cleaned-up run, so it is written last.
    if [[ "${_rc}" -eq 0 ]]; then
        _record_emit 5.1 'M3 5.1 real-machine bench' "${_51_RUN_ID}" "${_51_HEAD}" "${_51_PAYLOAD}" || _rc=1
    fi
    return "${_rc}"
}

# =============================================================================
# 5.2  ghostty window chain: back up, apply, confirm, restore
# =============================================================================

# --- step 1 ------------------------------------------------------------------
# A restored managed command can correctly enter an existing box, which cannot
# satisfy the host-window evidence. Refuse that baseline before any writes.
_52_baseline_ghostty() {
    local _name _file _count _rc
    for _name in ghostty ghostty-modern; do
        _file="$(cfgbk_file_of "${_name}")" || return 1
        [[ -f "${_file}" ]] || continue
        _rc=0
        _count="$(grep -cxF "${CFGBK_BLOCK_BEGIN}" -- "${_file}")" || _rc=$?
        if (( _rc > 1 )) || [[ ! "${_count}" =~ ^[0-9]+$ ]]; then
            guard_fail "cannot read Ghostty baseline ${_file}; refusing to back up"
            return 1
        fi
        if [[ "${_count}" != 0 ]]; then
            printf 'baseline-managed-ghostty=1\n'
            guard_fail "Ghostty baseline ${_file} has a worktool managed block; restore cannot prove a host window. Remove the block first (e.g. just box setup --terminal none), then re-run 5.2; apply explicitly enables Ghostty auto-enter for the manifest box and restores your original choices afterwards"
            return 1
        fi
    done
}

_52_backup_require_tools() {
    guard_require ghostty sha256sum cp mv mkdir rm readlink grep cut id cat find sort cmp stat
}

_52_step1_backup() {
    _52_backup_require_tools || return $?
    cfgbk_paths || return 1
    local _config="${XDG_CONFIG_HOME:-${HOME%/}/.config}" _herdr_target
    # Match the default manifest's Herdr mount check in box/assemble.sh.
    if [[ "${_config%/}" != "${HOME%/}/.config" ]] &&
        { ! IFS= read -r -d '' _herdr_target < <(readlink -z -- "${_config}/herdr") ||
            [[ "${_herdr_target}" != "${HOME%/}/.config/herdr" ]]; }; then
        guard_fail "unsupported host Herdr config root: ${_config}; expected ${_config%/}/herdr to be an absolute symlink to ${HOME%/}/.config/herdr"
        return 1
    fi
    _52_baseline_ghostty || return 1
    # Nothing is applied unless EVERY file `just box setup` can write can be
    # backed up: this item rewrites the maintainer's real configuration, and
    # a file with no backup has no way back (see lib/config_backup.sh).
    cfgbk_preflight || return 1
    cfgbk_dir_create || return 1
    # Until the manifest is published nothing has been applied, so a step 1
    # that fails or is interrupted removes its own half-written backup.
    _cleanup_push 52-abort-backup
    local _rc=0
    if _host_state_snapshot "${CFGBK_B}" && cfgbk_backup_body; then
        _cleanup_drop
    else
        _cleanup_pop_run
        _rc=1
    fi
    return "${_rc}"
}

# --- step 2 ------------------------------------------------------------------
_52_apply_require_tools() {
    guard_require ghostty distrobox just timeout awk sha256sum grep cut readlink id ps realpath date stat mkdir rmdir || return $?
    _52_window_require_tools
}

_52_step2_apply() {
    local _entry="${1:-5.2}"
    _52_FIRST_START_FAILED=0
    _52_RESTORE_NEEDED=0
    _52_apply_require_tools || return $?
    cfgbk_paths || return 1
    cfgbk_revalidate || return 1
    # Validate the whole restore package without retaining its restore-only
    # path cache; subsequent operations must use the current live paths.
    (cfgbk_restore_preflight) || return 1
    printf 'revalidate=1\n'

    _refuse_preexisting_box \
        "Step 3 deletes the box this run creates, so rename or remove yours by hand first." \
        || return 1
    printf 'preexisting-dev=0\n'

    # Persist confirmed ownership for step 3, including a fresh invocation.
    XDG_DATA_HOME="${CFGBK_B}/data" XDG_CACHE_HOME="${CFGBK_B}/cache" \
        _assemble_owned_box "${CFGBK_B}" >/dev/null || {
            if [[ "${_entry}" == 5.2.2 ]]; then
                if [[ -e "${CFGBK_B}/created-box" ]]; then
                    _52_RESTORE_NEEDED=1
                elif [[ -e "${CFGBK_B}/assemble-started" ]]; then
                    # A failed list cannot rule out a partially created box.
                    local _box_rc=0
                    guard_box_exists "${BOX}" "${TIMEOUT_SHORT}" || _box_rc=$?
                    if [[ "${_box_rc}" -eq 0 || "${_box_rc}" -eq 2 ]]; then
                        _52_RESTORE_NEEDED=1
                    fi
                fi
            fi
            return 1
        }
    printf 'phase=first-start\n' >&2
    XDG_DATA_HOME="${CFGBK_B}/data" XDG_CACHE_HOME="${CFGBK_B}/cache" \
        _just box enter --box "${BOX}" -- true </dev/null \
        || { _52_FIRST_START_FAILED=1; guard_fail "just box enter failed during first start"; return 1; }
    _52_RESTORE_NEEDED=1
    guard_timed "${TIMEOUT_SHORT}" ps -e -o pid=,comm= >"${CFGBK_B}/processes-before" \
        || { guard_fail "cannot inventory processes before setup"; return 1; }
    _just box setup --terminal ghostty --auto-enter yes --box "${MANIFEST_BOX}" \
        || { guard_fail "just box setup failed"; return 1; }
    _just box status || { guard_fail "just box status failed"; return 1; }
    printf 'setup-rc=0\n'
    # The claim no exit code and no `status` line can make: the maintainer's
    # own lines are still in every file this apply just wrote. Checked HERE,
    # before step 3 restores anything, or the restore would hide the damage
    # it was only supposed to undo.
    cfgbk_report_user_content after-apply \
        || { guard_fail "the apply destroyed user content"; return 1; }
}

_52_next() {
    log_warn "Next: just test realbox --allow-real-box $1"
}

# Keep the backup and applied config on normal return; interrupts must restore.
_52_apply_only() {
    local _rc=0
    _cleanup_push 52-restore
    _52_step2_apply 5.2.2 || _rc=$?
    if [[ "${_rc}" -eq 0 ]]; then
        _52_confirm_window || _rc=$?
    fi
    if [[ "${_52_FIRST_START_FAILED:-0}" -eq 1 ]]; then
        _cleanup_pop_run || _rc=1
    else
        _cleanup_drop
        if [[ "${_rc}" -ne 0 && "${_52_RESTORE_NEEDED}" -eq 1 ]]; then
            _52_next 5.2.3
            log_warn "After restore succeeds: just test realbox --allow-real-box 5.2.1"
        fi
    fi
    return "${_rc}"
}

# --- objective new-window check ---------------------------------------------
_52_confirm_window() {
    _52_auto_window apply || return $?
    cat <<'EOF'
herdr-host-isolation=待驗
完整步驟與證據請見 doc/m3-human-review.md。
在本次 checkout 內的 host herdr pane 記錄 `herdr session list --json`
與 `herdr status server`，再執行 `just box enter`。
在手動進盒與 Ghostty 新視窗兩條路徑都查這兩項，比對 socket 與 session，確認只見盒內 server 與 session。
如需啟動盒內 herdr server，先確認 `HERDR_SOCKET_PATH` 指向盒 HOME 下的 `.config/herdr/herdr.sock`。
herdr-remote=待驗
依 doc/m3-human-review.md 的「VM 遠端實機證據」小節查核，
以 `herdr --machine <label> agent list` 比對該遠端專有的 agent。
缺少 host server 或可用遠端時，對應項目維持待驗。
要保留盒子讓維護者操作，請分開執行 5.2.1、5.2.2，確認後執行 5.2.3 還原。
EOF
}

# Request reload through the GTK action before requesting the new window.
# IPC delivery alone is insufficient: the new shell must pass namespace checks.
_52_window_require_tools() {
    guard_require ghostty gapplication mktemp sleep || return $?
    type -P kill >/dev/null || {
        printf '[UNAVAILABLE] %s: kill not found on PATH (external binary required)\n' "${0##*/}" >&2
        return 3
    }
}

_52_open_window() {
    _52_WINDOW_PENDING=0
    _52_WINDOW_ROOT=''
    _52_window_require_tools || return $?
    _52_desktop_preflight || return $?
    _52_WINDOW_DIR="$(mktemp -d "${CFGBK_B}/window.XXXXXXXX")" || return 1
    _cleanup_push 52-window
    guard_timed "${TIMEOUT_SHORT}" ps -e -o pid=,comm= >"${_52_WINDOW_DIR}/before" || return 1
    guard_timed 5 gapplication action com.mitchellh.ghostty reload-config \
        || { log_warn "Ghostty reload IPC unavailable"; return 3; }
    printf 'ghostty-reload=1\n'
    _52_WINDOW_PENDING=1
    guard_timed 5 ghostty +new-window "--working-directory=${_52_WINDOW_DIR}" \
        || { log_warn "Ghostty new-window IPC unavailable"; return 3; }
    printf 'ghostty-new-window=1\n'
}

# Ownership comes from our unique working directory on the direct Ghostty
# child, never just from a process appearing after the snapshot.
# A listing ps returned is complete: parse all of it, with no clock read that
# could turn a taken snapshot into a failed one (#816).
_52_process_snapshot() {
    local pid parent comm
    _52_ROWS="$(timeout -s KILL 1 ps -e -o pid=,ppid=,comm=)" || return 1
    _52_PARENTS=() _52_COMMS=()
    while read -r pid parent comm; do
        [[ "${pid}" =~ ^[1-9][0-9]*$ && "${parent}" =~ ^[0-9]+$ ]] || continue
        _52_PARENTS[${pid}]="${parent}"
        _52_COMMS[${pid}]="${comm}"
    done <<<"${_52_ROWS}"
}

# Return 0 for present, 1 for absent, and 2 for unreadable evidence.
# Do not use grep -q: it may hide a read error after an early match.
_52_snapshot_contains() {
    local rc=0
    grep -E "^[[:space:]]*$2([[:space:]]|$)" "$1" >/dev/null || rc=$?
    case "${rc}" in 0|1) return "${rc}" ;; *) return 2 ;; esac
}

# Return 0 for owned, 1 for definitely not owned, 2 for undetermined.
_52_window_root() {
    local pid="$1" parent cwd depth rc
    for ((depth=0; depth<64; depth++)); do
        [[ "${pid}" =~ ^[1-9][0-9]*$ ]] || return 1
        parent="${_52_PARENTS[${pid}]:-0}"
        [[ "${parent}" =~ ^[1-9][0-9]*$ && "${parent}" != "${pid}" ]] || return 1
        if [[ "${_52_COMMS[${parent}]:-}" == ghostty ]]; then
            # The deadline only stops a cwd probe from starting; a cwd read
            # that returned decides ownership (#816).
            (( SECONDS < ${_52_DEADLINE:-SECONDS+1} )) || return 2
            cwd="$(timeout -s KILL 1 readlink "/proc/${pid}/cwd" 2>/dev/null)" || return 2
            if [[ "${cwd}" == "${_52_WINDOW_DIR}" ]]; then
                rc=0
                _52_snapshot_contains "${_52_WINDOW_DIR}/before" "${pid}" || rc=$?
                [[ "${rc}" -ne 2 ]] || return 2
                if [[ "${rc}" -eq 1 ]]; then
                    printf '%s\n' "${pid}"
                    return 0
                fi
            fi
        fi
        pid="${parent}"
    done
    return 1
}

# Distrobox preserves the requested working directory inside the box.
# The in-box shell's runtime parent cannot prove Ghostty ownership.
_52_window_directory() {
    local cwd
    cwd="$(timeout -s KILL 1 readlink "/proc/$1/cwd" 2>/dev/null)" || return 1
    [[ "${cwd}" == "${_52_WINDOW_DIR}" || "${cwd}" == "/run/host${_52_WINDOW_DIR}" ]]
}

_52_apply_window_root() {
    local pid parent comm root rc
    while read -r pid parent comm; do
        (( SECONDS < _52_DEADLINE )) || return 2
        [[ "${parent}" =~ ^[1-9][0-9]*$ ]] || continue
        [[ "${_52_COMMS[${parent}]:-}" == ghostty ]] || continue
        root="$(_52_window_root "${pid}")" || {
            rc=$?
            [[ "${rc}" -eq 1 ]] && continue
            return 2
        }
        [[ "${root}" == "${pid}" ]] || continue
        printf '%s\n' "${root}"
        return 0
    done <<<"${_52_ROWS}"
    return 1
}

# The pause between new-shell search sweeps; a failed pause ends the search
# inconclusively, and every inconclusive end says why on stderr.
_52_search_pause() {
    if sleep 0.1; then return 0; fi
    log_warn "window search retry pause failed; Ghostty new shell not confirmed; acceptance inconclusive"
    return 3
}

_52_find_window() {
    # Reserve one second of the search budget for the final bounded probe.
    local mode="$1" _52_DEADLINE=$((SECONDS + 19)) _52_ROWS apply_root rc nonfish=''
    local -A _52_PARENTS=() _52_COMMS=()
    while (( SECONDS < _52_DEADLINE )); do
        if ! _52_process_snapshot; then
            if (( SECONDS < _52_DEADLINE )); then
                log_warn "process snapshot failed before the window deadline; window ownership undetermined; acceptance inconclusive"
                return 3
            fi
            break
        fi
        # A wrapper seen by an earlier sweep stays the deadline candidate.
        apply_root=''
        if [[ "${mode}" == apply ]]; then
            apply_root="$(_52_apply_window_root)" || {
                rc=$?
                if [[ "${rc}" -eq 2 ]]; then
                    if (( SECONDS >= _52_DEADLINE )) && [[ -n "${nonfish}" ]]; then
                        break
                    fi
                    _52_ownership_unknown
                    return 3
                fi
                (( SECONDS < _52_DEADLINE )) || break
                _52_search_pause || return 3
                continue
            }
            _52_WINDOW_ROOT="${apply_root}"
        fi
        rc=0
        _52_scan_shells "${mode}" "${apply_root}" || rc=$?
        [[ "${rc}" -eq 2 ]] || return "${rc}"
        _52_search_pause || return 3
    done
    if [[ -n "${nonfish}" ]]; then
        _52_final_nonfish "${nonfish}"
        return $?
    fi
    log_warn "Ghostty new shell timed out; acceptance inconclusive"
    return 3
}

_52_ownership_unknown() {
    log_warn "window ownership undetermined; acceptance inconclusive"
}

# Return 2 for no candidate, or 3 after _52_ownership_unknown logs an
# undetermined restore ownership probe; preserve evidence failures verbatim.
# In apply mode, assign the last non-fish login wrapper to _52_find_window's
# local nonfish variable through Bash dynamic scoping.
_52_scan_shells() {
    local mode="$1" apply_root="$2" pid parent comm root rc
    while read -r pid parent comm; do
        (( SECONDS < _52_DEADLINE )) || break
        [[ "${pid}" =~ ^[1-9][0-9]*$ ]] || continue
        case "${comm}" in fish|bash|sh|zsh|dash|ksh) ;; *) continue ;; esac
        rc=0
        _52_snapshot_contains "${_52_WINDOW_DIR}/before" "${pid}" || rc=$?
        [[ "${rc}" -ne 0 ]] || continue
        if [[ "${rc}" -eq 2 ]]; then
            _52_ownership_unknown
            return 3
        fi
        if [[ "${mode}" == apply ]]; then
            root="${apply_root}"
            _52_window_directory "${pid}" || continue
        else
            root="$(_52_window_root "${pid}")" || {
                rc=$?
                [[ "${rc}" -eq 1 ]] && continue
                _52_ownership_unknown
                return 3
            }
        fi
        [[ -n "${root}" ]] || continue
        _52_WINDOW_ROOT="${root}"
        if [[ "${mode}" == apply ]]; then
            # Login wrappers share the owned cwd before exec into fish.
            if [[ "${comm}" != fish ]]; then
                nonfish="${pid}"
                continue
            fi
            _52_window_evidence "${pid}"
        else
            _52_restored_window_evidence "${pid}"
        fi
        return $?
    done <<<"${_52_ROWS}"
    return 2
}

# A final snapshot can outlive a transient login wrapper. Only a successful,
# nonempty comm probe can establish that the last candidate is still non-fish.
_52_final_nonfish() {
    local comm
    if ! comm="$(timeout -s KILL 1 ps -p "$1" -o comm=)"; then
        log_warn "Ghostty new shell not confirmed at deadline; acceptance inconclusive"
        return 3
    fi
    case "${comm}" in
        bash|sh|zsh|dash|ksh)
            guard_fail "PID $1 is not fish"
            return 1
            ;;
    esac
    log_warn "Ghostty new shell not confirmed at deadline; acceptance inconclusive"
    return 3
}

_52_current_root() {
    local _52_ROWS
    local -A _52_PARENTS=() _52_COMMS=()
    _52_process_snapshot || return 2
    [[ -n "${_52_COMMS[$1]+present}" ]] || return 1
    # A tracked PID losing ownership is not proof that its window closed.
    _52_window_root "$1" || return 2
}

# Return 0 for empty, 1 for live members, 2 for undetermined. Validate the
# entire listing even after a member is found; malformed evidence is unknown.
# The deadline only stops the listing from starting; a listing ps returned
# decides membership, never a later clock read (#816).
_52_session_members() {
    local root="$1" rows pid pgid sid extra found=0
    if (( SECONDS >= _52_DEADLINE )); then
        guard_fail "cleanup deadline reached before owned window session ${root} was checked; keeping ownership evidence"
        return 2
    fi
    if ! rows="$(timeout -s KILL 1 ps -e -o pid=,pgid=,sid=)"; then
        guard_fail "cannot determine owned window session ${root}; keeping ownership evidence"
        return 2
    fi
    while read -r pid pgid sid extra; do
        if [[ ! "${pid}" =~ ^[1-9][0-9]*$ || ! "${pgid}" =~ ^[0-9]+$ ||
              ! "${sid}" =~ ^[0-9]+$ || -n "${extra}" ]]; then
            guard_fail "cannot determine owned window session ${root}; keeping ownership evidence"
            return 2
        fi
        if [[ "${pgid}" == "${root}" || "${sid}" == "${root}" ]]; then
            found=1
        fi
    done <<<"${rows}"
    return "${found}"
}

_52_stop_window() {
    local root="$1" signal deadline current rc checked=0 sent='' seen=''
    local _52_DEADLINE=${_52_DEADLINE:-$((SECONDS + 10))}
    for signal in HUP TERM KILL; do
        (( SECONDS < _52_DEADLINE )) || break
        rc=0
        current="$(_52_current_root "${root}")" || rc=$?
        if [[ "${rc}" -eq 1 ]]; then
            rc=0
            _52_session_members "${root}" || rc=$?
            [[ "${rc}" -ne 0 ]] || return 0
            [[ "${rc}" -eq 1 ]] || return 1
            current="${root}" rc=0
        fi
        [[ "${rc}" -eq 0 ]] || {
            guard_fail "cannot inventory owned window; keeping ownership evidence"
            return 1
        }
        [[ "${current}" == "${root}" ]] || return 1
        checked=1
        (( SECONDS < _52_DEADLINE )) || break
        guard_timed 1 kill "-${signal}" -- "-${root}" || return 1
        sent="${signal}"
        # Check at least once per signal before the shared deadline, even when
        # a one-second clock tick ends this signal's own wait at once.
        deadline=$((SECONDS + 1))
        while (( SECONDS < _52_DEADLINE )); do
            rc=0
            current="$(_52_current_root "${root}")" || rc=$?
            if [[ "${rc}" -eq 1 ]]; then
                rc=0
                _52_session_members "${root}" || rc=$?
                [[ "${rc}" -ne 0 ]] || return 0
                [[ "${rc}" -eq 1 ]] || return 1
                current="${root}" rc=0
            fi
            [[ "${rc}" -eq 0 ]] || {
                guard_fail "cannot inventory owned window; keeping ownership evidence"
                return 1
            }
            [[ "${current}" == "${root}" ]] || return 1
            seen="${sent}"
            (( SECONDS < deadline )) || break
            sleep 0.1 || return 1
        done
    done
    # A deadline that ends the loop before any inventory saw the session
    # says nothing about its members: report the deadline, not live members.
    if [[ "${checked}" -eq 0 ]]; then
        guard_fail "cleanup deadline reached before owned window session ${root} was checked; keeping ownership evidence"
        return 1
    fi
    # Every signal sent before the shared deadline is followed by a check, so
    # only that deadline leaves -KILL unchecked: either the escalation did not
    # finish, or the deadline passed while or right after KILL was sent. The
    # session was neither emptied nor proven to resist it.
    if [[ "${seen}" != KILL ]]; then
        guard_fail "cleanup deadline reached before owned window session ${root} was confirmed empty; keeping ownership evidence"
        return 1
    fi
    guard_fail "owned window session ${root} still has live members; keeping ownership evidence"
    return 1
}

_52_sweep_window() {
    local _52_ROWS pid parent comm root group pgid sid probe_rc rc=0 found=0
    local -A _52_PARENTS=() _52_COMMS=()
    _52_process_snapshot || {
        guard_fail "cannot inventory owned window; keeping ownership evidence"
        return 1
    }
    while read -r pid parent comm; do
        (( SECONDS < _52_DEADLINE )) || return 1
        [[ "${parent}" =~ ^[1-9][0-9]*$ && "${_52_COMMS[${parent}]:-}" == ghostty ]] || continue
        probe_rc=0
        root="$(_52_window_root "${pid}")" || probe_rc=$?
        if [[ "${probe_rc}" -ne 0 ]]; then
            [[ "${probe_rc}" -eq 1 ]] || rc=1
            continue
        fi
        [[ "${root}" == "${pid}" ]] || continue
        found=1
        (( SECONDS < _52_DEADLINE )) || return 1
        group="$(guard_timed 1 ps -p "${root}" -o pgid=,sid=)" || { rc=1; continue; }
        read -r pgid sid <<<"${group}"
        if [[ "${pgid}" == "${root}" && "${sid}" == "${root}" ]]; then
            _52_stop_window "${root}" || rc=1
        else
            log_warn "owned window is not an isolated session; keeping ownership evidence"
            rc=1
        fi
    done <<<"${_52_ROWS}"
    # Every row was checked: the scan's result stands; only an interrupted
    # scan (the per-row deadline returns above) leaves rows unknown (#816).
    [[ "${rc}" -eq 0 ]] || return 1
    [[ "${found}" -eq 1 ]] || return 2
}

_52_close_window() {
    [[ -n "${_52_WINDOW_DIR:-}" ]] || return 0
    # Stop starting retries one second before the shared deadline. A sweep
    # interrupted by that deadline before it checked every row returns 1 and
    # keeps evidence.
    local _52_DEADLINE=$((SECONDS + 10)) rc scanned=0
    local retry_until=$((_52_DEADLINE - 1))
    while (( SECONDS < retry_until )); do
        rc=0
        _52_sweep_window || rc=$?
        [[ "${rc}" -ne 1 ]] || { _52_keep_window; return 1; }
        scanned=1
        [[ "${rc}" -ne 0 && "${_52_WINDOW_PENDING:-0}" -eq 1 ]] || break
        sleep 0.1 || { _52_keep_window; return 1; }
    done
    [[ "${scanned}" -eq 1 ]] || { _52_keep_window; return 1; }
    if [[ "${rc}" -eq 2 && -n "${_52_WINDOW_ROOT:-}" ]]; then
        # A 0 here means the session was confirmed empty; no later clock read
        # may turn that into a kept window (#816).
        _52_stop_window "${_52_WINDOW_ROOT}" || { _52_keep_window; return 1; }
    fi
    rm -rf -- "${_52_WINDOW_DIR}" || return 1
    _52_WINDOW_DIR=''
}

_52_keep_window() {
    log_warn "cannot safely close owned window; keeping ownership evidence; kept evidence=${_52_WINDOW_DIR}"
    log_warn "manual check: inspect ${_52_WINDOW_DIR}/before and process cwd/ancestry; confirm the owned window is closed, save evidence, then remove ${_52_WINDOW_DIR} and retry 5.2.3"
}

_52_auto_window() {
    local mode="$1" rc=0
    _52_REMIND=1
    _52_open_window || rc=$?
    if [[ "${rc}" -eq 0 ]]; then
        _52_find_window "${mode}" || rc=$?
        [[ "${rc}" -ne 0 ]] || _52_WINDOW_PENDING=0
    fi
    if [[ -n "${_52_WINDOW_DIR:-}" && ${#CLEANUP_STACK[@]} -gt 0
        && "${CLEANUP_STACK[-1]}" == 52-window ]]; then
        _cleanup_pop_run || rc=1
    fi
    return "${rc}"
}

_52_dev_namespace() {
    local _manager _ns
    _manager="$(distrobox_manager "${XDG_CONFIG_HOME:-${HOME}/.config}")" \
        || { guard_fail "cannot resolve dev container engine; check distrobox config"; return 1; }
    _ns="$(guard_timed "${TIMEOUT_SHORT}" "${_manager}" exec "${BOX}" readlink /proc/self/ns/mnt)" \
        || { guard_fail "cannot read dev mount namespace; check the container engine"; return 1; }
    [[ "${_ns}" =~ ^mnt:\[[0-9]+\]$ ]] \
        || { guard_fail "invalid dev mount namespace; check the running box"; return 1; }
    printf '%s\n' "${_ns}"
}

_52_window_evidence() {
    local _pid="$1" _comm _host _window _dev _snapshot_rc
    guard_require ghostty ps readlink || return $?
    _snapshot_rc=0
    _52_snapshot_contains "${CFGBK_B}/processes-before" "${_pid}" || _snapshot_rc=$?
    [[ "${_snapshot_rc}" -ne 0 ]] || { guard_fail "fish PID ${_pid} existed before setup; open a new window"; return 1; }
    [[ "${_snapshot_rc}" -ne 2 ]] || { guard_fail "cannot read process snapshot; window ownership undetermined"; return 1; }
    _comm="$(guard_timed "${TIMEOUT_SHORT}" ps -p "${_pid}" -o comm=)" \
        || { guard_fail "cannot inspect fish PID ${_pid}"; return 1; }
    [[ "${_comm}" == fish ]] \
        || { guard_fail "PID ${_pid} is not fish"; return 1; }
    _host="$(readlink /proc/self/ns/mnt)" \
        || { guard_fail "cannot read host mount namespace"; return 1; }
    _window="$(readlink "/proc/${_pid}/ns/mnt")" \
        || { guard_fail "cannot read fish mount namespace (permissions or exited process)"; return 1; }
    [[ "${_host}" =~ ^mnt:\[[0-9]+\]$ && "${_window}" =~ ^mnt:\[[0-9]+\]$ ]] \
        || { guard_fail "invalid mount namespace evidence"; return 1; }
    _dev="$(_52_dev_namespace)" || return 1
    [[ "${_window}" != "${_host}" ]] \
        || { guard_fail "fish remains in the host mount namespace"; return 1; }
    [[ "${_window}" == "${_dev}" ]] \
        || { guard_fail "fish mount namespace does not match dev; open a new window in this run's box"; return 1; }
    printf 'window-evidence: pid=%s comm=%s host=%s window=%s dev=%s\n' \
        "${_pid}" "${_comm}" "${_host}" "${_window}" "${_dev}"
}

# --- step 3 ------------------------------------------------------------------

# Only a box confirmed created by this run may be removed.
_52_remove_owned_box() {
    _confirm_box_ownership "${CFGBK_B}" || return 1
    if [[ ! -e "${CFGBK_B}/created-box" ]]; then
        printf 'dev-untouched=1\n'
        log_info "this run has no confirmed box ownership; leaving every box alone"
        if [[ -f "${CFGBK_B}/rootless-home" ]]; then
            _owned_box_home_cleanup "${CFGBK_B}" || return 1
        fi
        return 0
    fi
    _stop_owned_herdr "${CFGBK_B}" allow-stale \
        || { guard_fail "cannot confirm the owned herdr server stopped"; return 1; }
    if XDG_DATA_HOME="${CFGBK_B}/data" _drop_owned_box; then
        printf 'dev-gone=1\n'
        _owned_box_home_cleanup "${CFGBK_B}" || return 1
        return 0
    fi
    printf 'dev-gone=0\n'
    guard_fail "box '${BOX}' created by this run is still there (or distrobox list failed) -- remove it by hand"
    return 1
}

_52_cleanup_state() {
    _confirm_box_ownership "${CFGBK_B}" || return 1
    if [[ ! -e "${CFGBK_B}/created-box" ]]; then
        _52_remove_owned_box || return 1
        # Separate invocations allow user-owned state to appear after backup.
        # Without confirmed ownership, none of it belongs to this run.
        _host_state_report "${CFGBK_B}" untouched
        return $?
    fi
    _52_remove_owned_box || return 1
    _host_state_cleanup "${CFGBK_B}" || return 1
    # Keep ownership across retries until all owned state is clean.
    rm -f -- "${CFGBK_B}/created-box" "${CFGBK_B}/assemble-success" \
        "${CFGBK_B}/assemble-started" "${CFGBK_B}/rootless-home" \
        || { guard_fail "cannot clear the ownership marker ${CFGBK_B}/created-box"; return 1; }
}

_52_confirm_restore() {
    guard_timed "${TIMEOUT_SHORT}" ps -e -o pid=,comm= >"${CFGBK_B}/processes-before-restore-window" \
        || { guard_fail "cannot inventory processes before restore window"; return 1; }
    _52_auto_window restore
}

_52_restored_window_evidence() {
    local _pid="$1" _snapshot_rc _comm _host _window
    _snapshot_rc=0
    _52_snapshot_contains "${CFGBK_B}/processes-before-restore-window" "${_pid}" || _snapshot_rc=$?
    [[ "${_snapshot_rc}" -ne 0 ]] || { guard_fail "PID ${_pid} existed before reload confirmation; open a new window"; return 1; }
    [[ "${_snapshot_rc}" -ne 2 ]] || { guard_fail "cannot read process snapshot; window ownership undetermined"; return 1; }
    _comm="$(guard_timed "${TIMEOUT_SHORT}" ps -p "${_pid}" -o comm=)" \
        || { guard_fail "cannot inspect restored window PID ${_pid}"; return 1; }
    [[ -n "${_comm}" ]] || { guard_fail "empty restored window process evidence"; return 1; }
    _host="$(readlink /proc/self/ns/mnt)" \
        || { guard_fail "cannot read host mount namespace"; return 1; }
    _window="$(readlink "/proc/${_pid}/ns/mnt")" \
        || { guard_fail "cannot read restored window mount namespace"; return 1; }
    [[ "${_host}" =~ ^mnt:\[[0-9]+\]$ && "${_window}" == "${_host}" ]] \
        || { guard_fail "restored window is not in the host mount namespace"; return 1; }
    _52_restored_window_chain "${_pid}" || return 1
    printf 'restore-window-evidence: pid=%s comm=%s host=%s window=%s enter=absent\n' \
        "${_pid}" "${_comm}" "${_host}" "${_window}"
}

_52_restored_window_chain() {
    local _pid="$1" _row _parent _args _depth
    for ((_depth=0; _depth<64; _depth++)); do
        _row="$(guard_timed "${TIMEOUT_SHORT}" ps -p "${_pid}" -o ppid=,args=)" \
            || { guard_fail "cannot inspect restored window ancestry"; return 1; }
        read -r _parent _args <<<"${_row}"
        [[ "${_args}" != *script/box/enter.sh* ]] \
            || { guard_fail "restored window still runs script/box/enter.sh; reload the restored config and retry"; return 1; }
        [[ "${_parent}" =~ ^[1-9][0-9]*$ && -n "${_args}" ]] \
            || { guard_fail "invalid restored window ancestry"; return 1; }
        if [[ "${_args%% *}" == */ghostty || "${_args%% *}" == ghostty ]]; then
            return 0
        fi
        _pid="${_parent}"
    done
    guard_fail "restored window ancestry does not reach Ghostty"
    return 1
}

_52_report_restore_window() {
    [[ -f "${CFGBK_B}/processes-before" ]] || return 0
    local rc=0
    _52_window_require_tools || rc=$?
    if [[ "${rc}" -ne 0 ]]; then
        log_warn "config restored, but the window check could not run; install the missing tools"
        printf 'restore-window-ok=0\n'
        return "${rc}"
    fi
    if _52_confirm_restore; then
        printf 'restore-window-ok=1\n'
    else
        rc=$?
        printf 'restore-window-ok=0\n'
        return "${rc}"
    fi
}

_52_restore_require_tools() {
    guard_require distrobox just timeout awk sha256sum grep cut readlink cp rm rmdir mkdir id \
        ps find cmp stat touch date sleep || return $?
}

_52_windows_closed() {
    local directory
    for directory in "${CFGBK_B}"/window.*; do
        [[ -d "${directory}" ]] || continue
        guard_fail "window cleanup incomplete at ${directory}; keeping ownership evidence"
        return 1
    done
}

_52_step3_restore() {
    verify_restore_allowed || return 1
    _52_restore_require_tools || return $?
    cfgbk_paths || return 1
    local _rc=0 _rrc
    if [[ ! -d "${CFGBK_B}" ]]; then
        printf 'no-backup=1\n'
        log_info "${CFGBK_B} absent; compare this path with the backup path saved from 5.2.1 and retry with the original UID and TMPDIR if they differ"
        return 0
    fi
    if [[ ! -f "${CFGBK_B}/manifest" ]]; then
        printf 'incomplete-backup=1 (%s has no published manifest, so step 2 never applied anything; inspect it, then: rm -rf %s)\n' \
            "${CFGBK_B}" "${CFGBK_B}"
        return 1
    fi
    if ! cfgbk_states_ok "${CFGBK_B}/manifest"; then
        printf 'manifest-invalid=1 (%s/manifest is not exactly one valid state line per name; restore by hand)\n' \
            "${CFGBK_B}"
        return 1
    fi
    # The normal caller already validated the backup before confirming box
    # ownership; the no-backup path must validate if a backup appeared later.
    if [[ "${1:-0}" != 1 ]]; then
        cfgbk_restore_preflight || return 1
    fi
    _just box setup --auto-enter no >/dev/null 2>&1
    _rrc=$?
    printf 'restore-rc=%s\n' "${_rrc}"
    [[ "${_rrc}" -eq 0 ]] \
        || { guard_fail "just box setup --auto-enter no exited ${_rrc}"; _rc=1; }
    cfgbk_restore_all_with_cleanup _cleanup_host_herdr_mount "${CFGBK_B}" || _rc=1
    if [[ "${_rc}" -eq 0 ]]; then printf 'restore-files-ok=1\n'; else printf 'restore-files-ok=0\n'; fi
    if [[ "${_rc}" -eq 0 ]]; then
        _52_report_restore_window || _rc=$?
    fi
    if [[ "${_rc}" -eq 0 ]]; then printf 'restore-ok=1\n'; else printf 'restore-ok=0\n'; fi
    cfgbk_report_blocks || _rc=1
    cfgbk_report_leftover_dirs || _rc=1
    _52_cleanup_state || _rc=1
    _52_windows_closed || _rc=1

    if [[ "${_rc}" -ne 0 ]]; then
        printf 'backup kept at %s\n' "${CFGBK_B}"
        if [[ "${_rc}" -eq 3 ]]; then
            log_warn "Config files restored and box cleanup completed; restore window verification is pending."
        fi
        return "${_rc}"
    fi
    # Only claim the backup is gone once the removal actually succeeded.
    rm -rf -- "${CFGBK_B}" \
        || { guard_fail "removing the backup at ${CFGBK_B} failed"; return 1; }
    [[ ! -e "${CFGBK_B}" ]] \
        || { guard_fail "${CFGBK_B} still present after removal"; return 1; }
    printf 'backup-removed=1\n'
    return 0
}

# A configured local display needs its Unix socket, not just a stale name.
_52_has_display() {
    local _wayland="${WAYLAND_DISPLAY:-}" _display="${DISPLAY:-}"
    if [[ -n "${_wayland}" ]]; then
        if [[ "${_wayland}" != /* ]]; then
            _wayland="${XDG_RUNTIME_DIR:-}/${_wayland}"
        fi
        [[ -S "${_wayland}" && -r "${_wayland}" && -w "${_wayland}" ]] && return 0
    fi
    if [[ "${_display}" =~ ^(unix/|unix)?:([0-9]+)(\.[0-9]+)?$ ]]; then
        [[ -S "/tmp/.X11-unix/X${BASH_REMATCH[2]}" ]]
        return $?
    fi
    [[ -n "${_display}" ]] || return 1
    # TCP/forwarded X11 has no local socket. Probe when the tool is present;
    # otherwise its reachability is unknown, rather than known unavailable.
    if command -v xdpyinfo >/dev/null 2>&1; then
        guard_timed "${TIMEOUT_SHORT}" xdpyinfo -display "${_display}" >/dev/null 2>&1
        return $?
    fi
    log_warn "item 5.2: cannot verify non-local X11 display without xdpyinfo; proceeding"
}

# Require complete logind evidence for a session belonging to this user.
_52_graphical_session_unlocked() {
    local properties="$1" uid="$2" key value user='' type='' active='' locked=''
    while IFS='=' read -r key value; do
        case "${key}" in
            User) user="${value}" ;;
            Type) type="${value}" ;;
            Active) active="${value}" ;;
            LockedHint) locked="${value}" ;;
        esac
    done <<<"${properties}"
    [[ "${user}" == "${uid}" && "${active}" == yes && "${locked}" == no ]] || return 1
    [[ "${type}" == wayland || "${type}" == x11 ]]
}

# Enumerate only this user's sessions; any failed query makes evidence unsafe.
_52_unlocked_graphical_session() {
    local sessions uid session owner rest properties unlocked=''
    uid="$(id -u)" || return 1
    sessions="$(guard_timed "${TIMEOUT_SHORT}" loginctl list-sessions \
        --no-legend --no-pager 2>/dev/null)" || return 1
    while read -r session owner rest; do
        [[ -n "${session}" ]] || continue
        [[ "${owner}" =~ ^[0-9]+$ ]] || return 1
        [[ "${owner}" == "${uid}" ]] || continue
        properties="$(guard_timed "${TIMEOUT_SHORT}" loginctl show-session "${session}" \
            --property=User --property=Type --property=Active --property=LockedHint \
            2>/dev/null)" || return 1
        if _52_graphical_session_unlocked "${properties}" "${uid}"; then
            unlocked="${session}"
        fi
    done <<<"${sessions}"
    [[ -n "${unlocked}" ]] || return 1
    log_info "item 5.2: confirmed unlocked graphical session ${unlocked} for uid ${uid}"
}

# The caller's graphical session must own its seat (#1112): an unlocked but
# switched-away session accepts window requests that never show a window.
# An unanswerable query keeps the existing warn-and-proceed behavior.
_52_session_active_or_refuse() {
    local _props="" _key _value _active="" _state="" _id="${XDG_SESSION_ID:-self}"
    if ! _props="$(guard_timed "${TIMEOUT_SHORT}" loginctl show-session \
        "${_id}" --property=Active --property=State 2>/dev/null)"; then
        return 0
    fi
    while IFS='=' read -r _key _value; do
        case "${_key}" in
            Active) _active="${_value}" ;;
            State) _state="${_value}" ;;
        esac
    done <<<"${_props}"
    [[ -n "${_active}" || -n "${_state}" ]] || return 0
    if [[ "${_active}" != yes || "${_state}" != active ]]; then
        printf '[INCONCLUSIVE] item 5.2: graphical session %s is not active (Active=%s State=%s)\n' \
            "${_id}" "${_active:-?}" "${_state:-?}" >&2
        return 3
    fi
}

# Preserve caller-session behavior; otherwise require an unlocked graphical session.
_52_desktop_preflight() {
    local _locked=""
    if ! _locked="$(guard_timed "${TIMEOUT_SHORT}" loginctl show-session \
        "${XDG_SESSION_ID:-self}" --property=LockedHint --value 2>/dev/null)"; then
        _locked=""
    fi
    if [[ -z "${XDG_SESSION_ID:-}" && "${_locked}" != yes && "${_locked}" != no ]]; then
        if ! _52_unlocked_graphical_session; then
            printf '[INCONCLUSIVE] item 5.2: cannot confirm an unlocked graphical session for this user\n' >&2
            return 3
        fi
        _locked=no
    fi
    case "${_locked}" in
        yes)
            printf '[INCONCLUSIVE] item 5.2: session is locked; an unlocked desktop is needed\n' >&2
            return 3
            ;;
        no) ;;
        *) log_warn "item 5.2: cannot determine session lock state; proceeding" ;;
    esac
    _52_session_active_or_refuse || return $?
    if ! _52_has_display; then
        printf '[INCONCLUSIVE] item 5.2: no usable Wayland/X11 display; an unlocked desktop is needed\n' >&2
        return 3
    fi
}

_52_require_tools() {
    guard_require ghostty distrobox just timeout awk sha256sum cp mv mkdir rm rmdir readlink \
        grep cut id cat find sort cmp ps realpath stat touch date || return $?
    _52_window_require_tools
}

item_52() {
    local _rc=0 _crc=0
    _52_desktop_preflight || {
        _rc=$?
        _52_next 5.2
        return "${_rc}"
    }
    _52_require_tools || return $?
    cfgbk_paths || return 1
    _52_step1_backup || return $?
    # A published backup exists from here on, and step 3 is the only thing
    # that undoes anything - the config may already be applied by the time we
    # are interrupted, so it must run on EXIT / INT / TERM / HUP too.
    _cleanup_push 52-restore
    _52_step2_apply || _rc=$?
    if [[ "${_rc}" -eq 0 ]]; then
        _52_confirm_window || _rc=$?
    fi
    _cleanup_pop_run || _crc=$?
    if [[ "${_crc}" -ne 0 ]]; then
        printf 'incomplete=1\n' >&2
        log_warn "After restore succeeds: just test realbox --allow-real-box 5.2"
        if [[ "${_crc}" -eq 3 && "${_rc}" -ne 1 ]]; then
            _rc=3
        else
            _rc=1
        fi
    elif [[ "${_rc}" -ne 0 ]]; then
        _52_next 5.2
    fi
    return "${_rc}"
}

# =============================================================================
# 5.3  negative: a pre-existing `dev` box is refused, never deleted
# =============================================================================
_53_CREATED=0
_53_W=""
_53_LINES=""

# Print a result line of this item and keep it for the record (#1102).
_53_say() {
    printf '%s\n' "$1"
    _53_LINES+="$1"$'\n'
}

_53_cleanup() {
    local _crc=0
    if [[ "${_53_CREATED}" -eq 1 ]]; then
        if _confirm_box_ownership "${_53_W}" '' create; then
            XDG_DATA_HOME="${_53_W}/data" _drop_owned_box || _crc=1
        else
            _crc=1
        fi
    else
        guard_fail "decoy ownership is unconfirmed; leaving every box and scratch for manual inspection"
        _crc=1
    fi
    [[ "${_crc}" -eq 0 ]] \
        || guard_fail "decoy cleanup is unconfirmed; preserving box '${BOX}' and scratch for manual inspection"
    if [[ "${_crc}" -eq 0 && -n "${_53_W}" ]]; then
        _box_state_cleanup "${_53_W}/box-home" || _crc=1
        _host_state_cleanup "${_53_W}" || _crc=1
    fi
    if [[ "${_crc}" -eq 0 && -n "${_53_W}" ]]; then
        rm -rf -- "${_53_W}" || _crc=1
    fi
    _53_say "decoy-cleanup-rc=${_crc}"
    return "${_crc}"
}

_53_make_decoy() {
    XDG_DATA_HOME="${_53_W}/data" XDG_CACHE_HOME="${_53_W}/cache" guard_timed "${TIMEOUT_LONG}" distrobox create --name "${BOX}" --image "${DECOY_IMAGE}" \
        --home "${_53_W}/box-home" --yes >/dev/null || { guard_fail "distrobox create --name ${BOX} failed"; return 1; }
    : >"${_53_W}/create-success" || { guard_fail "cannot record decoy create success"; return 1; }
    _confirm_box_ownership "${_53_W}" record create || return 1
    _53_CREATED=1
    _53_say "preexisting=${BOX}"
}

_53_still_there() {
    local _e
    guard_box_exists "${BOX}" "${TIMEOUT_SHORT}"
    _e=$?
    [[ "${_e}" -ne 2 ]] \
        || { guard_fail "distrobox list failed -- 'the box was not deleted' must not be concluded from a list nobody could read"; return 1; }
    [[ "${_e}" -eq 0 ]] \
        || { guard_fail "box '${BOX}' is gone -- it should NOT have been removed"; return 1; }
    _53_say "still-there=${BOX}"
}

_53_body() {
    local _rc51 _rc52
    _53_make_decoy || return 1

    # 5.1 must refuse BEFORE `just box assemble`, so it prints neither
    # preexisting-dev=0 nor cleanup-rc, and touches no box.
    _BOX_REFUSAL_CONFIRMED=0
    item_51
    _rc51=$?
    _53_say "51-rc=${_rc51}"
    [[ "${_rc51}" -ne 3 ]] || return 3
    [[ "${_rc51}" -ne 0 ]] \
        || { guard_fail "5.1 did NOT refuse a pre-existing '${BOX}' box"; return 1; }
    [[ "${_BOX_REFUSAL_CONFIRMED}" -eq 1 ]] \
        || { guard_fail "5.1 failed for a reason other than a pre-existing '${BOX}' box; see diagnostics above"; return 1; }

    _52_step1_backup || return $?
    _cleanup_push 52-restore
    _BOX_REFUSAL_CONFIRMED=0
    _52_step2_apply
    _rc52=$?
    _53_say "52-rc=${_rc52}"
    [[ "${_rc52}" -ne 3 ]] || return 3
    if [[ "${_rc52}" -eq 0 ]]; then
        _cleanup_pop_run
        guard_fail "5.2 step 2 did NOT refuse a pre-existing '${BOX}' box"
        return 1
    fi
    _cleanup_pop_run || { guard_fail "5.2 step 3 failed"; return 1; }
    [[ "${_BOX_REFUSAL_CONFIRMED}" -eq 1 ]] \
        || { guard_fail "5.2 step 2 failed for a reason other than a pre-existing '${BOX}' box; see diagnostics above"; return 1; }

    _53_still_there
}

_53_require_tools() {
    guard_require ghostty distrobox just mktemp timeout awk grep cut sort wc tee date uname \
        mkdir ln find cmp sha256sum cp mv rm readlink id rmdir cat ps realpath stat touch git || return $?
    _52_window_require_tools
}

item_53() {
    _53_CREATED=0
    _53_LINES=""
    _53_require_tools || return $?
    _51_resolve_head || return 1
    # The decoy has to be OURS: refuse if a box of that name already exists,
    # so this item can never remove one the maintainer cares about.
    _refuse_preexisting_box \
        "5.3 creates the decoy box itself, so rename or remove yours by hand first." \
        || return 1
    _53_W="$(mktemp -d "${TMPDIR:-/tmp}/wt-m3-53.XXXXXXXX")" \
        || { guard_fail "mktemp failed"; return 1; }
    [[ -d "${_53_W}" ]] || { guard_fail "decoy scratch is not a directory"; return 1; }
    _host_state_snapshot "${_53_W}" || return $?
    _cleanup_push 53
    local _rc=0
    _53_body || _rc=$?
    _cleanup_pop_run || _rc=1
    # The record claims a refused-and-untouched run, so it is written last.
    if [[ "${_rc}" -eq 0 ]]; then
        local _stamp
        _stamp="$(date -u +%Y%m%dT%H%M%SZ)" || { guard_fail "date failed"; return 1; }
        _record_emit 5.3 'M3 5.3 negative refusal' "m3-53-${_stamp}-$$" "${_51_HEAD}" "${_53_LINES%$'\n'}" || _rc=1
    fi
    return "${_rc}"
}

# =============================================================================
# Dispatcher and CLI
# =============================================================================
_is_item() {
    case "$1" in
        5.1 | 5.2 | 5.2.1 | 5.2.2 | 5.2.3 | 5.3 | 5.4) return 0 ;;
    esac
    return 1
}

_list_items() {
    printf '%s  %s\n' \
        5.1 'Real-machine bench: build the box and measure the enter latency' \
        5.2 'Ghostty window chain: back up, apply, verify and restore configs' \
        5.2.1 '5.2 step 1 only (back up)' \
        5.2.2 '5.2 step 2 only (apply and check preserved user content)' \
        5.2.3 '5.2 step 3 only (restore)' \
        5.3 'Negative: a pre-existing dev box is refused, never deleted' \
        5.4 'Automatic interrupt matrix: assemble/bench x INT/TERM/HUP'
}

_dispatch_item() {
    case "$1" in
        5.1) item_51 ;;
        5.2) item_52 ;;
        5.2.1) _52_step1_backup ;;
        5.2.2) _52_apply_only ;;
        5.2.3) _52_restore_only ;;
        5.3) item_53 ;;
        5.4) item_54 ;;
        *) guard_fail "internal: unknown item '$1'"; return 1 ;;
    esac
}

_set_option() {
    case "$1" in
        --comment-tag)
            [[ "$2" =~ ^\[[a-z]+\]$ ]] \
                || { _usage_error "invalid --comment-tag '$2'"; return 1; }
            COMMENT_TAG="$2"
            ;;
        --repo)
            [[ "$2" =~ ^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$ ]] \
                || { _usage_error "invalid --repo '$2'"; return 1; }
            REPO="$2"
            ;;
        --issue)
            [[ "$2" =~ ^[0-9]+$ ]] || { _usage_error "invalid --issue '$2'"; return 1; }
            ISSUE="$2"
            ;;
        --record-dir)
            [[ -n "$2" ]] || { _usage_error "invalid --record-dir ''"; return 1; }
            RECORD_DIR="$2"
            ;;
        --box)
            [[ "$2" =~ ^[A-Za-z0-9._-]+$ ]] || { _usage_error "invalid --box '$2'"; return 1; }
            [[ "$2" == "${MANIFEST_BOX}" ]] \
                || { _usage_error "--box '$2' differs from box/dev.ini; the manifest decides the box name '${MANIFEST_BOX}'"; return 1; }
            BOX="$2"
            ;;
        --image)
            if [[ -z "$2" || "$2" == *[[:space:]]* ]]; then
                _usage_error "invalid --image '$2'"
                return 1
            fi
            DECOY_IMAGE="$2"
            ;;
    esac
    return 0
}

realbox_run() {
    local _help=0 _list=0 _opt _i
    local _items=()
    # The WHOLE command line is parsed before anything runs.
    while [[ $# -gt 0 ]]; do
        case "$1" in
            -h | --help) _help=1 ;;
            -l | --list) _list=1 ;;
            --allow-real-box) OPT_IN=1 ;;
            --repo | --issue | --box | --image | --comment-tag | --record-dir)
                _opt="$1"
                shift
                [[ $# -gt 0 ]] || { _usage_error "${_opt} needs a value"; return 2; }
                _set_option "${_opt}" "$1" || return 2
                ;;
            --repo=* | --issue=* | --box=* | --image=* | --comment-tag=* | --record-dir=*)
                _set_option "${1%%=*}" "${1#*=}" || return 2
                ;;
            -*) _usage_error "unknown option '$1'"; return 2 ;;
            *)
                _is_item "$1" || { _usage_error "unknown item '$1'"; return 2; }
                _items+=("$1")
                ;;
        esac
        shift
    done

    if [[ "${_help}" -eq 1 ]]; then
        _usage
        return 0
    fi
    if [[ "${_list}" -eq 1 ]]; then
        _list_items
        return 0
    fi
    [[ "${#_items[@]}" -gt 0 ]] || _items=("${ITEMS_ALL[@]}")

    # Group realbox: nothing happens without the explicit opt-in.
    if [[ "${OPT_IN}" -ne 1 ]]; then
        guard_fail "realbox.sh works on THIS machine: it creates and removes a distrobox named '${BOX}', rewrites the ghostty and worktool configs under \$XDG_CONFIG_HOME, and writes record files. Pass --allow-real-box to say you want that. Refusing to run." || return 2
        return 2
    fi

    _run_requested_items "${_items[@]}"
}

# Check the first item's tools before allocating the shared stop guard. Later
# items retain their own preflight when dispatched.
_require_first_item_tools() {
    case "$1" in
        5.1) _51_require_tools ;;
        5.2) _52_require_tools ;;
        5.2.1) _52_backup_require_tools ;;
        5.2.2) _52_apply_require_tools ;;
        5.2.3) _52_restore_require_tools ;;
        5.3) _53_require_tools ;;
        5.4) _54_require_tools ;;
    esac
}

_run_requested_items() {
    _require_first_item_tools "$1" || return $?
    guard_require mktemp rmdir || return $?
    exec {REALBOX_REPORT_FD}>&1
    REALBOX_OWNER_PID="${BASHPID}"
    REALBOX_CACHE_WAS_SET="${XDG_CACHE_HOME+x}"
    [[ -z "${REALBOX_CACHE_WAS_SET}" ]] || REALBOX_CACHE_WAS_SET=1
    REALBOX_HOST_CACHE="${XDG_CACHE_HOME-}"
    VERIFY_RUN_GUARD_DIR="$(mktemp -d "${TMPDIR:-/tmp}/wt-verify-guard.XXXXXXXX")" || return 1
    # Bash can return 127 from an implicit foreground wait at trap entry.
    # Cleanup handles its own failures; errexit must not short-circuit it.
    # A pipeline child can inherit EXIT before Bash resets its traps. Check
    # ownership before entering a function: even its first builtin can make
    # Bash implicitly wait for a foreground job missing from the child's table.
    trap 'case "${BASHPID}" in "${REALBOX_OWNER_PID}") _on_exit || exit "$?" ;; esac' EXIT
    # Mask before entering EXIT: another signal must not abort the handoff.
    trap 'trap "" INT TERM HUP; exit 130' INT
    trap 'trap "" INT TERM HUP; exit 143' TERM
    trap 'trap "" INT TERM HUP; exit 129' HUP
    local _rc=0 _i
    for _i in "$@"; do
        _dispatch_item "${_i}" || {
            _rc=$?
            if [[ "${_rc}" -ne 3 ]]; then
                guard_fail "item ${_i} failed"
                _rc=1
            fi
            break
        }
    done
    return "${_rc}"
}

# Guard: only run when executed directly, not when sourced (keeps the file
# importable by tests).
if [[ "${BASH_SOURCE[0]:-}" == "${0:-}" ]]; then
    realbox_run "$@"
fi
