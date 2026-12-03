# Fish equivalent of box/herdr-env.sh, installed in /etc/fish/conf.d.

if test -z "$HOME"; or test "$HERDR_SOCKET_PATH" != "$HOME/.config/herdr/herdr.sock"
    for _worktool_herdr_name in (set --names --global --export | string match 'HERDR_*')
        set --erase --global $_worktool_herdr_name
    end
end

if test -n "$HOME"; and test -f "$HOME/.config/herdr/shell/herdr-machine.fish"; and test -r "$HOME/.config/herdr/shell/herdr-machine.fish"
    source "$HOME/.config/herdr/shell/herdr-machine.fish"
end
