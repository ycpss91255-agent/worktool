#!/usr/bin/env bash
set -euo pipefail

# The nested daemon also uses ubuntu:26.04 for the dev image. Keep the SSH
# login shell explicit in the fixture's own account database.
usermod --shell /bin/bash root
export SHELL=/bin/bash

install -d -m 0700 /root/.ssh
install -m 0600 /fixture/authorized_key /root/.ssh/authorized_keys
install -d -m 0755 /run/sshd
ssh-keygen -q -t ed25519 -N '' -f /run/sshd/fixture_key

setsid bash -c 'printf "%s\n" "$$" >/run/herdr-ci.pid; exec herdr --session ci server' </dev/null &
deadline=$((SECONDS + 15))
until herdr --session ci status server --json | jq -e '.running and .capabilities.detached_server_daemon' >/dev/null; do
    if (( SECONDS >= deadline )); then
        printf 'The sibling Herdr server failed to start\n' >&2
        exit 1
    fi
    sleep 0.1
done
herdr --session ci workspace create --cwd /root --label "$1"
exec /usr/sbin/sshd -D -e -f /dev/null \
    -h /run/sshd/fixture_key -o PermitRootLogin=prohibit-password \
    -o UsePAM=yes -o PasswordAuthentication=no -o KbdInteractiveAuthentication=no
