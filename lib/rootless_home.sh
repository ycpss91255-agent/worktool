#!/usr/bin/env bash
# Rootless Docker maps the daemon user to UID 0; distrobox uses the host UID
# as the non-root UID in the box. Adjust only the dedicated HOME bind mount.

# Return 0 for rootless Docker, 1 for another engine or rootful Docker, and
# 2 when Docker cannot report its security options.
rootless_home_engine() {
    [[ "$1" == docker ]] || return 1
    shift
    local _options
    _options="$("$@" docker info --format '{{range .SecurityOptions}}{{println .}}{{end}}')" || return 2
    [[ $'\n'"${_options}"$'\n' == *$'\nname=rootless\n'* ]]
}

_rootless_home_mount() {
    printf 'type=bind,"source=%s",target=/box-home,bind-recursive=disabled\n' "${1//\"/\"\"}"
}

_rootless_home_acl_image() {
    local _dockerfile="${BASH_SOURCE[0]%/*}/../dockerfile/Dockerfile.rootless-home"
    local _checksum _tag _image
    _checksum="$(sha256sum <"${_dockerfile}")" || return 1
    _tag="worktool-rootless-home:${_checksum%% *}"
    _image="$(docker image inspect --format '{{.Id}}' "${_tag}" 2>/dev/null)" || _image=""
    if [[ ! "${_image}" =~ ^sha256:[a-f0-9]{64}$ ]]; then
        _image="$(docker build --quiet --network host --tag "${_tag}" - <"${_dockerfile}")" || return 1
    fi
    [[ "${_image}" =~ ^sha256:[a-f0-9]{64}$ ]] || return 1
    printf '%s\n' "${_image}"
}

_rootless_home_warn_parent() {
    local _parent="${1%/*}" _mode
    while :; do
        _mode="$(stat -c '%a' -- "${_parent:-/}")" || return 0
        if [[ "${_mode}" != *[1357] ]]; then
            log_warn "rootless box user may not be able to traverse ${_parent:-/}; choose a path with traversable parents using --home"
            return 0
        fi
        [[ -n "${_parent}" ]] || return 0
        _parent="${_parent%/*}"
    done
}

rootless_home_grant() {
    local _path="$1" _uid _identity _image _program
    _uid="$(id -u)" || return 1
    [[ "${_uid}" != 0 ]] || return 0
    _identity="$(stat -c '%d:%i' -- "${_path}")" || return 1
    _image="$(_rootless_home_acl_image)" || return 1
    _program="$(cat <<'EOF'
test "$(stat -c '%d:%i' /box-home)" = "$2"
find /box-home -xdev -type d -user root -exec sh -ec '
    uid="$1"
    shift
    acl="$(getfacl -cp -- "$@")"
    if printf "%s\n" "$acl" | grep "^mask::" | grep -qvx "mask::rwx"; then
        printf "%s\n" "the box HOME has a restrictive ACL mask; refusing to widen it" >&2
        exit 1
    fi
    setfacl -m "u:$uid:rwx" -- "$@"
' sh "$1" {} +
EOF
)"
    docker run --rm --pull never --user 0:0 --network none --mount "$(_rootless_home_mount "${_path}")" \
        "${_image}" sh -ec "${_program}" sh "${_uid}" "${_identity}" || return 1
    _rootless_home_warn_parent "${_path}"
}

# Called only for a freshly allocated realbox HOME with a recorded owner.
# The bind is non-recursive and find never follows symlinks.
rootless_home_empty() {
    local _program
    _program="$(cat <<'EOF'
test "$(stat -c '%d:%i' /box-home)" = "$1"
find /box-home -xdev -mindepth 1 -delete
EOF
)"
    timeout -k 5 "$2" docker run --rm --user 0:0 --network none --mount "$(_rootless_home_mount "$1")" \
        alpine:3.24 sh -ec "${_program}" sh "$3"
}
