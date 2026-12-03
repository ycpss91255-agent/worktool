#!/usr/bin/env bash
# Launch one isolated rootless daemon and run only the box HOME spec.
set -euo pipefail

read -r _inside _outside _size </proc/self/uid_map
if [[ "${_outside}" != 0 ]]; then
    # A rootless outer Docker maps 0..65536. Exclude the daemon's own
    # UID/GID 1000 while retaining the image's nobody UID/GID (65534).
    printf 'rootless:1:999\nrootless:1001:64536\n' >/etc/subuid
    printf 'rootless:1:999\nrootless:1001:64536\n' >/etc/subgid
fi

export DOCKER_HOST=unix:///run/user/1000/docker.sock
export XDG_RUNTIME_DIR=/run/user/1000
export TMPDIR=/worktool-bats
# Bats directories sit outside the /tmp bind that distrobox shares with
# the runner. The box receives the explicit HOME bind at the same path.
mkdir -p "${XDG_RUNTIME_DIR}" "${TMPDIR}"
chown 1000:1000 "${XDG_RUNTIME_DIR}" "${TMPDIR}"
mount --make-rshared /
runuser -u rootless -- rootlesskit --copy-up=/etc --copy-up=/run \
    --net=slirp4netns --port-driver=builtin --propagation=rslave sh -ec "
        mount --make-rshared /dev
        mount --make-rshared /sys
        exec dockerd --rootless --host '${DOCKER_HOST}' --storage-driver=vfs \
            --iptables=false --ip6tables=false --bridge=none
    " >/tmp/worktool-rootless-dockerd.log 2>&1 &

for _attempt in {1..20}; do
    if runuser -u rootless -- docker info >/dev/null 2>&1; then
        exec runuser -u rootless -- bats --formatter tap /source/test/system/rootless/box_home_spec.bats
    fi
    sleep 1
done
cat /tmp/worktool-rootless-dockerd.log >&2
exit 1
