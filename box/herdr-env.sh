# The login shell inherits pane context from distrobox enter. Keep it only
# for the exact socket path assemble pins under the box's own HOME.
# Installed by box/dev.ini in /etc/profile.d. See box/herdr-env.fish.

if [ -z "${HOME-}" ] || [ "${HERDR_SOCKET_PATH-}" != "${HOME}/.config/herdr/herdr.sock" ]; then
    # Read NUL-delimited environment entries so values cannot introduce names.
    # Only shell identifiers are valid arguments to unset.
    while IFS= read -r _worktool_herdr_name; do
        [ -n "${_worktool_herdr_name}" ] || continue
        unset "${_worktool_herdr_name}"
    done <<EOF_NAMES
$(env -0 | cut -z -d= -f1 |
    { grep -zxE 'HERDR_[A-Za-z0-9_]*' || [ "$?" -eq 1 ]; } |
    tr '\000' '\n')
EOF_NAMES
    unset _worktool_herdr_name
fi

if [ -n "${HOME-}" ] && [ -f "${HOME}/.config/herdr/shell/herdr-machine.bash" ] \
    && [ -r "${HOME}/.config/herdr/shell/herdr-machine.bash" ]; then
    # shellcheck source=/dev/null
    . "${HOME}/.config/herdr/shell/herdr-machine.bash"
fi
