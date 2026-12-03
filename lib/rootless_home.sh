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

rootless_home_grant() {
    local _path="$1" _uid _identity _program
    _uid="$(id -u)" || return 1
    [[ "${_uid}" != 0 ]] || return 0
    _identity="$(stat -c '%d:%i' -- "${_path}")" || return 1
    _program="$(cat <<'EOF'
test "$(stat -c '%d:%i' /box-home)" = "$2"
apk add --no-cache acl >&2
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
    docker run --rm --user 0:0 --network host --mount "$(_rootless_home_mount "${_path}")" \
        alpine:3.24 sh -ec "${_program}" sh "${_uid}" "${_identity}"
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
