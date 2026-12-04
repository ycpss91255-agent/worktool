#!/usr/bin/env bats
# test/system/real_assemble_spec.bats - real distrobox assemble, system tier (M2)
#
# WHAT THIS PROVES
#   The delivered manifest (box/dev.ini) is parsed by the REAL, pinned
#   distrobox (baked into the test image, see dockerfile/Dockerfile.test and
#   ${DISTROBOX_VERSION}) into the expected container-manager create request:
#   the wrapper `script/box/assemble.sh` runs in real (non-dry-run) mode, real
#   `distrobox assemble create` -> real `distrobox-create` run, and the
#   request that actually reaches the container manager carries container
#   name `dev`, image `ubuntu:26.04`, and the manifest's additional_packages
#   (`ripgrep fzf fish`, with fish as the auto-enter prerequisite from
#   M3, issue #160), which distrobox hands to its in-container
#   entrypoint (distrobox-init) as `--additional-packages`. A manager
#   failure on `create` propagates back through the wrapper as a non-zero
#   exit.
#
# HOW (no docker-in-docker)
#   The container manager is a FAKE: test/system/fixture/fake_container_manager.sh
#   is symlinked onto PATH as `docker` (first) and selected via
#   DBX_CONTAINER_MANAGER=docker. It answers the probes distrobox makes
#   (ps / inspect / pull / create), records every invocation PER ARGUMENT
#   (NUL-delimited argv files + a calls.log index), fails loudly on anything
#   unexpected, and can inject a `create` failure (FAKE_CM_FAIL_CREATE=1).
#
# WHAT THIS DOES NOT PROVE (see doc/manifest.md)
#   - that ubuntu:26.04 can actually be pulled,
#   - that the additional packages install inside the box
#     (distrobox-init never runs here - no container is ever started),
#   - that the resulting box is usable (`distrobox enter dev -- rg --version`).
#   Those need a real container manager and are proven by the real-engine
#   group of this tier, test/system/real_engine_spec.bats, which runs in the
#   docker-in-docker runner (test.sh --system-real). This shim group stays
#   the fast, daemon-free half.

load "${BATS_TEST_DIRNAME}/../helper/common"

setup() {
    ASSEMBLE="${REPO_ROOT}/script/box/assemble.sh"
    SHIM="${REPO_ROOT}/test/system/fixture/fake_container_manager.sh"

    # Fake manager first on PATH, under the name distrobox will resolve.
    SHIMBIN="${BATS_TEST_TMPDIR}/bin"
    mkdir -p "${SHIMBIN}"
    ln -s "${SHIM}" "${SHIMBIN}/docker"
    PATH="${SHIMBIN}:${PATH}"

    # Per-argument recording target for the shim.
    CM_LOG="${BATS_TEST_TMPDIR}/cm-log"
    mkdir -p "${CM_LOG}"
    export FAKE_CM_LOG_DIR="${CM_LOG}"

    # Hermetic distrobox environment: a fresh HOME (no ~/.distroboxrc, no
    # cache), the fake manager selected explicitly, and no desktop entry
    # generation (that path needs `docker cp` and is out of scope here).
    export HOME="${BATS_TEST_TMPDIR}/home"
    mkdir -p "${HOME}"
    export DBX_CONTAINER_MANAGER=docker
    export DBX_CONTAINER_GENERATE_ENTRY=0
}

# --- helpers over the shim's per-argument log --------------------------------

# Print the argv file of the single recorded call whose subcommand is $1.
# Fails if that subcommand was recorded zero or more than one time.
_argv_file_of() {
    local _sub="$1" _seq
    local _matches=()
    while IFS= read -r _seq; do
        _matches+=("${_seq}")
    done < <(awk -v s="${_sub}" '$2 == s { print $1 }' "${CM_LOG}/calls.log")
    [[ "${#_matches[@]}" -eq 1 ]] \
        || fail "expected exactly one '${_sub}' call, got ${#_matches[@]}"
    printf '%s/%s.argv\n' "${CM_LOG}" "${_matches[0]}"
}

# Load a NUL-delimited argv file into the global ARGV array (one element per
# argument, empty arguments preserved).
_load_argv() {
    ARGV=()
    mapfile -d '' ARGV <"$1"
}

# Print the index of the first ARGV element equal to $1; fail if absent.
_index_of() {
    local _i
    for _i in "${!ARGV[@]}"; do
        if [[ "${ARGV[${_i}]}" == "$1" ]]; then
            printf '%s\n' "${_i}"
            return 0
        fi
    done
    fail "argument '$1' not found in recorded argv"
}

# Count ARGV elements equal to $1.
_count_of() {
    local _i _n=0
    for _i in "${!ARGV[@]}"; do
        [[ "${ARGV[${_i}]}" == "$1" ]] && _n=$((_n + 1))
    done
    printf '%s\n' "${_n}"
}

# Trim leading/trailing whitespace from $1.
_trim() {
    local _s="$1"
    _s="${_s#"${_s%%[![:space:]]*}"}"
    printf '%s' "${_s%"${_s##*[![:space:]]}"}"
}

# --- preflight: the real, pinned distrobox is what runs ----------------------

@test "the real pinned distrobox is installed in the test image" {
    [[ -n "${DISTROBOX_VERSION:-}" ]] \
        || fail "DISTROBOX_VERSION not set - this tier runs inside the test image only"
    run command -v distrobox
    assert_success
    run distrobox --version
    assert_success
    assert_output "distrobox: ${DISTROBOX_VERSION}"
}

@test "the fake container manager is the docker that will be resolved" {
    run command -v docker
    assert_success
    assert_output "${SHIMBIN}/docker"
    # Unsupported requests must fail loudly, never read as success.
    run docker frobnicate
    assert_failure 2
    assert_output --partial "unsupported subcommand 'frobnicate'"
}

# --- (a) upstream parser check: distrobox's own dry-run ----------------------

@test "upstream: distrobox assemble --dry-run parses box/dev.ini into a create with name dev / image ubuntu:26.04" {
    cd "${REPO_ROOT}"
    run distrobox assemble create --dry-run --file box/dev.ini
    assert_success
    assert_line --partial " - Creating dev..."
    # distrobox-assemble hands distrobox-create the parsed fields; its dry-run
    # prints the container-manager create command it would run.
    assert_line --partial "docker create"
    assert_line '--name "dev"'
    assert_line "ubuntu:26.04"
    assert_line --regexp '^--additional-packages " *ripgrep fzf fish"$'
}

# --- real mode: the create request that reached the manager -----------------

@test "real assemble: the create request reaching the manager carries name dev, image ubuntu:26.04 and the manifest packages" {
    cd "${REPO_ROOT}"
    run env SHELL=/bin/bash "${ASSEMBLE}"
    assert_success
    # distrobox-create's own success line: the real upstream code ran to
    # completion against the fake manager.
    assert_output --partial "Distrobox 'dev' successfully created."

    # Exactly one create request reached the manager; load its argv.
    local _create
    _create="$(_argv_file_of create)"
    _load_argv "${_create}"
    assert_equal "${ARGV[0]}" "create"

    # #472: real distrobox-create records fish even when the host uses bash.
    local _shell_i
    _shell_i="$(_index_of SHELL=fish)"
    assert_equal "${ARGV[$((_shell_i - 1))]}" "--env"

    # Container name: the first --name is docker's (the second one, after the
    # image, is distrobox-init's --name <user>).
    local _name_i
    _name_i="$(_index_of --name)"
    assert_equal "${ARGV[$((_name_i + 1))]}" "dev"

    # Image: positioned right after `--entrypoint /usr/bin/entrypoint`, i.e.
    # the container image docker would create from.
    local _ep_i
    _ep_i="$(_index_of --entrypoint)"
    assert_equal "${ARGV[$((_ep_i + 1))]}" "/usr/bin/entrypoint"
    local _image_i=$((_ep_i + 2))
    assert_equal "${ARGV[${_image_i}]}" "ubuntu:26.04"

    # additional_packages: distrobox does NOT pass them to docker; it hands
    # them to its entrypoint (distrobox-init) as `--additional-packages`
    # AFTER the image. Assert exactly one such flag, after the image, whose
    # value (whitespace-trimmed - distrobox pads it) is the manifest's list.
    assert_equal "$(_count_of --additional-packages)" "1"
    local _pkg_i
    _pkg_i="$(_index_of --additional-packages)"
    assert [ "${_pkg_i}" -gt "${_image_i}" ]
    assert_equal "$(_trim "${ARGV[$((_pkg_i + 1))]}")" "ripgrep fzf fish"

    # It is a distrobox-managed container.
    local _label_i
    _label_i="$(_index_of --label)"
    assert_equal "${ARGV[$((_label_i + 1))]}" "manager=distrobox"
}

@test "#1201: default assemble supplies the pinned herdr installer to box initialization" {
    cd "${REPO_ROOT}"
    run just box assemble
    assert_success
    _load_argv "$(_argv_file_of create)"
    local _mount _hook _installer
    _mount="$(_index_of "type=bind,\"source=${REPO_ROOT}/box\",destination=/usr/local/share/worktool/herdr,readonly")"
    assert_equal "${ARGV[$((_mount - 1))]}" "--mount"
    _hook="$(_index_of --)"
    _installer="$(sed -n 's/^init_hooks=\(.*\/herdr-install.sh.*\)$/\1/p' "${REPO_ROOT}/box/dev.ini")"
    [[ -n "${_installer}" ]] || fail "the dev manifest has no Herdr installer hook"
    # Pad the chain so the exact hook can match at any position.
    [[ " && $(_trim "${ARGV[$((_hook + 1))]}") && " == *" && ${_installer} && "* ]] \
        || fail "distrobox altered the Herdr installer hook: ${ARGV[$((_hook + 1))]}"
}

@test "#1231: default assemble gives OpenSSH the absolute fish shell path" {
    cd "${REPO_ROOT}"
    run just box assemble
    assert_success
    _load_argv "$(_argv_file_of create)"

    local _ep_i _i _shell=""
    _ep_i="$(_index_of --entrypoint)"
    for _i in "${!ARGV[@]}"; do
        [[ "${_i}" -lt "${_ep_i}" && "${ARGV[${_i}]}" == --env ]] || continue
        case "${ARGV[$((_i + 1))]}" in
            SHELL=*) _shell="${ARGV[$((_i + 1))]}" ;;
        esac
    done
    assert_equal "${_shell}" SHELL=/usr/bin/fish
}

# Issue #1129 (ADR-0026): herdr keeps its socket in the box HOME's config
# dir, not in the /tmp the box shares with the host, but a host pane's
# HERDR_SOCKET_PATH can still reach a box through `distrobox enter`. box/dev.ini
# pins HERDR_SOCKET_PATH as a container env (assemble supplies the value from
# the box HOME) and no longer carries TMUX_TMPDIR or the hook creating it. The
# two login-shell snippets (#179) stay until E3.
@test "#1129: the create request gives the box HERDR_SOCKET_PATH, no TMUX_TMPDIR, and the login-shell snippet init hooks" {
    cd "${REPO_ROOT}"
    run "${ASSEMBLE}"
    assert_success
    local _create
    _create="$(_argv_file_of create)"
    _load_argv "${_create}"

    # A container env (before the image, so it is docker's, not
    # distrobox-init's), forwarded from assemble's environment. Its value
    # under the actual box HOME is checked by real_engine_spec.bats.
    local _ep_i _env_i _found="" _tmux=""
    _ep_i="$(_index_of --entrypoint)"
    for _env_i in "${!ARGV[@]}"; do
        [[ "${_env_i}" -lt "${_ep_i}" && "${ARGV[${_env_i}]}" == "--env" ]] || continue
        [[ "${ARGV[$((_env_i + 1))]}" == HERDR_SOCKET_PATH ]] && _found="${ARGV[$((_env_i + 1))]}"
        [[ "${ARGV[$((_env_i + 1))]}" == TMUX_TMPDIR ]] && _tmux=yes
    done
    assert_equal "${_found}" "HERDR_SOCKET_PATH"
    assert_equal "${_tmux}" ""

    # The init hook goes to distrobox-init (after the image) as the words
    # after its `--`: remove old snippets and install their replacements.
    local _dd_i _want
    _dd_i="$(_index_of --)"
    assert [ "${_dd_i}" -gt "$((_ep_i + 1))" ]
    assert_equal "$((_dd_i + 2))" "${#ARGV[@]}"
    _want=": ; rm -f /etc/profile.d/worktool-tmux.sh /etc/fish/conf.d/worktool-tmux.fish"
    _want+=" && echo $(base64 -w0 <"${REPO_ROOT}/box/herdr-env.sh")"
    _want+=" | base64 -d >/etc/profile.d/worktool-herdr.sh && chmod 0644 /etc/profile.d/worktool-herdr.sh"
    _want+=" && mkdir -p /etc/fish/conf.d"
    _want+=" && echo $(base64 -w0 <"${REPO_ROOT}/box/herdr-env.fish")"
    _want+=" | base64 -d >/etc/fish/conf.d/worktool-herdr.fish && chmod 0644 /etc/fish/conf.d/worktool-herdr.fish"
    [[ "${ARGV[$((_dd_i + 1))]} && " == "${_want} && "* ]] \
        || fail "distrobox altered the login-shell init hooks"
}

@test "real assemble: the manifest image is what distrobox asks the manager to pull, before create" {
    cd "${REPO_ROOT}"
    run "${ASSEMBLE}"
    assert_success

    local _pull
    _pull="$(_argv_file_of pull)"
    _load_argv "${_pull}"
    assert_equal "${ARGV[0]}" "pull"
    assert_equal "${ARGV[$((${#ARGV[@]} - 1))]}" "ubuntu:26.04"

    # Sequence: pull was requested before create.
    local _pull_line _create_line
    _pull_line="$(awk '$2 == "pull" { print NR }' "${CM_LOG}/calls.log")"
    _create_line="$(awk '$2 == "create" { print NR }' "${CM_LOG}/calls.log")"
    assert [ "${_pull_line}" -lt "${_create_line}" ]
}

# --- (b) manager failure propagates -----------------------------------------

@test "real assemble: a manager create failure propagates as a non-zero wrapper exit" {
    cd "${REPO_ROOT}"
    FAKE_CM_FAIL_CREATE=1 run "${ASSEMBLE}"
    assert_failure
    # Upstream's own failure line: the failure came from the manager, through
    # distrobox-create, through the wrapper - not from manifest validation.
    assert_output --partial "failed to create container"
    refute_output --partial "successfully created"
    # The create request did reach the manager (validation passed); it was
    # the manager that refused it.
    local _create
    _create="$(_argv_file_of create)"
    assert [ -f "${_create}" ]
}
_install_entry_manager() {
    export ENTRY_MANAGER_BASE="${SHIM}" ENTRY_MANAGER_STATE="${CM_LOG}/created"
    rm "${SHIMBIN}/docker"
    cat >"${SHIMBIN}/docker" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
case "$1" in
    inspect)
        if [[ -f "${ENTRY_MANAGER_STATE}" && "$*" == *'--type container'* ]]; then
            printf '{}\n'
            exit 0
        fi
        ;;
    cp) printf 'ID=ubuntu\n' >"${@: -1}"; exit 0 ;;
    create)
        "${ENTRY_MANAGER_BASE}" "$@"
        touch "${ENTRY_MANAGER_STATE}"
        exit 0
        ;;
esac
exec "${ENTRY_MANAGER_BASE}" "$@"
STUB
    cat >"${SHIMBIN}/curl" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
printf 'downloaded Ubuntu icon\n'
STUB
    cat >"${SHIMBIN}/sudo" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
exec "$@"
STUB
    # Create only generates entries for a non-root user.
    cat >"${SHIMBIN}/id" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
case "$*" in
    -ru | -rg) printf '1001\n' ;;
    *) exec /usr/bin/id "$@" ;;
esac
STUB
    chmod +x "${SHIMBIN}/docker" "${SHIMBIN}/curl" "${SHIMBIN}/sudo" "${SHIMBIN}/id"
}

@test "#516: pinned distrobox 1.8 create exports the desktop entry and Ubuntu icon into XDG_DATA_HOME" {
    _install_entry_manager
    export DBX_CONTAINER_GENERATE_ENTRY=1
    export XDG_DATA_HOME="${BATS_TEST_TMPDIR}/scratch/data"
    run distrobox --version
    assert_success
    assert_output 'distrobox: 1.8.2.5'
    run distrobox create --name dev --image ubuntu:24.04 --yes
    assert_success
    [ -f "${XDG_DATA_HOME}/applications/dev.desktop" ]
    run cat "${XDG_DATA_HOME}/icons/distrobox/ubuntu.png"
    assert_success
    assert_output 'downloaded Ubuntu icon'
    run grep -F "Icon=${XDG_DATA_HOME}/icons/distrobox/ubuntu.png" \
        "${XDG_DATA_HOME}/applications/dev.desktop"
    assert_success
    [ ! -e "${HOME}/.local/share/applications" ]
    [ ! -e "${HOME}/.local/share/icons/distrobox" ]
}

@test "#1208: realbox 5.1 assembles the default dev box with isolated config" {
    export REAL_JUST REAL_DISTROBOX FAKE_STATE_DIR
    REAL_JUST="$(command -v just)"
    REAL_DISTROBOX="$(command -v distrobox)"
    FAKE_STATE_DIR="${BATS_TEST_TMPDIR}/realbox"
    mkdir -p "${FAKE_STATE_DIR}/bin"
    touch "${FAKE_STATE_DIR}/boxes"
    local _tool
    for _tool in just distrobox; do
        ln -s "${REPO_ROOT}/test/unit/fixture/realbox_tool.sh" "${FAKE_STATE_DIR}/bin/${_tool}"
    done

    # Run the real recipes and pinned distrobox on the assemble path.
    # Simulate listing, first enter, timing and removal after create.
    cat >"${SHIMBIN}/just" <<'SHIM'
#!/usr/bin/env bash
set -euo pipefail
if [[ "${1:-} ${2:-}" == 'box assemble' ]]; then
    printf '%s\n' "${XDG_CONFIG_HOME}" >"${FAKE_CM_LOG_DIR}/assemble-config-root"
    readlink -- "${XDG_CONFIG_HOME}/herdr" >"${FAKE_CM_LOG_DIR}/assemble-herdr-target"
    "${REAL_JUST}" "$@"
    printf 'dev\n' >"${FAKE_STATE_DIR}/boxes"
else
    exec "${FAKE_STATE_DIR}/bin/just" "$@"
fi
SHIM
    cat >"${SHIMBIN}/distrobox" <<'SHIM'
#!/usr/bin/env bash
set -euo pipefail
case "$1" in
    list|rm) exec "${FAKE_STATE_DIR}/bin/distrobox" "$@" ;;
    *) exec "${REAL_DISTROBOX}" "$@" ;;
esac
SHIM
    chmod +x "${SHIMBIN}/just" "${SHIMBIN}/distrobox"

    cd "${REPO_ROOT}"
    export TMPDIR="${BATS_TEST_TMPDIR}"
    local _root="${HOME}/.config/herdr" _config _dest _i _assemble_config
    # The first run creates the missing mount point. The second reuses it
    # with a trailing slash in the host's explicit default config root.
    for _config in '' "${HOME}/.config/"; do
        CM_LOG="$(mktemp -d "${BATS_TEST_TMPDIR}/create.XXXXXXXX")"
        export FAKE_CM_LOG_DIR="${CM_LOG}"
        run env XDG_CONFIG_HOME="${_config}" GIT_CONFIG_COUNT=1 \
            GIT_CONFIG_KEY_0=safe.directory GIT_CONFIG_VALUE_0="${REPO_ROOT}" \
            "${REAL_JUST}" test realbox --allow-real-box 5.1
        assert_success
        assert_line 'cleanup-rc=0'
        assert [ ! -e "${HOME}/.config/worktool/config" ]
        _assemble_config="$(<"${CM_LOG}/assemble-config-root")"
        [[ "${_assemble_config}" == "${TMPDIR}"/wt-m3-51.*/config ]] \
            || fail "assemble received a config root outside the realbox scratch directory: ${_assemble_config}"
        assert_equal "$(<"${CM_LOG}/assemble-herdr-target")" "${_root}"

        _load_argv "$(_argv_file_of create)"
        for _dest in "${_root}" "/run/host${_root}"; do
            _i="$(_index_of "type=tmpfs,\"destination=${_dest}\",tmpfs-mode=0755")"
            assert_equal "${ARGV[$((_i - 1))]}" "--mount"
        done
    done
}
