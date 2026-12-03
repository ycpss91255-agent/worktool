# Build the pinned distrobox and herdr fixtures with Dockerfile.system-real first.
ARG TOOLS_IMAGE=worktool-system-real:local
FROM ${TOOLS_IMAGE} AS tools
FROM docker:29.10.1-dind-rootless

USER root
RUN apk add --no-cache bash bats coreutils findutils grep sed util-linux
COPY --from=tools /usr/local/bin/distrobox* /usr/local/bin/
COPY --from=tools /usr/local/libexec/worktool/herdr /usr/local/bin/herdr
COPY --chmod=755 entry.sh /usr/local/bin/worktool-rootless-test

ENTRYPOINT ["/usr/local/bin/worktool-rootless-test"]
