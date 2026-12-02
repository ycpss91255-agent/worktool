#!/usr/bin/env bash
# box/herdr-install.sh - install the pinned herdr into the box image
# (issue #1126, ADR-0026 decision 3).
#
# Reads box/herdr.pins (version + sha256 per architecture), downloads the
# release asset with curl (so the build's http_proxy build arg, ADR-0023,
# applies), verifies the sha256 and only then installs:
#   <dest>/libexec/worktool/herdr   the real binary, mode 0555
#   <dest>/bin/herdr                box/herdr-wrapper.sh, which refuses
#                                   `herdr update` / `herdr channel set`
# A missing or malformed pin, a failed download or a hash mismatch exits 1
# with a message naming the cause and installs nothing (ADR-0007). There is
# no installer script is ever fetched and run: the asset is a plain binary,
# checked against the pin, then copied.
#
# Usage: herdr-install.sh --check [--pins FILE]
#        herdr-install.sh --arch amd64|arm64 [--pins FILE] [--dest DIR]
# Environment: HERDR_RELEASE_BASE overrides the download base URL
#   (default https://github.com/herdrdev/herdr/releases/download); the tests
#   point it at a file:// directory.
# Exit: 0 ok, 1 pin / download / verification failure, 2 bad arguments.
#
# Self-contained on purpose (plain printf to stderr): the image build copies
# only box/, not lib/.

set -euo pipefail

HERE="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
PINS="${HERE}/herdr.pins"
DEST="/usr/local"
ARCH=""
CHECK=0
BASE="${HERDR_RELEASE_BASE:-https://github.com/herdrdev/herdr/releases/download}"

_err() { printf 'herdr-install: ERROR: %s\n' "$*" >&2; }
_usage_die() { _err "$*"; printf 'Usage: herdr-install.sh --check [--pins FILE] | --arch amd64|arm64 [--pins FILE] [--dest DIR]\n' >&2; exit 2; }

while [[ $# -gt 0 ]]; do
    case "$1" in
        --check) CHECK=1; shift ;;
        --pins) [[ $# -ge 2 ]] || _usage_die "--pins needs a file"; PINS="$2"; shift 2 ;;
        --dest) [[ $# -ge 2 ]] || _usage_die "--dest needs a directory"; DEST="$2"; shift 2 ;;
        --arch) [[ $# -ge 2 ]] || _usage_die "--arch needs a value"; ARCH="$2"; shift 2 ;;
        *) _usage_die "unknown argument: $1" ;;
    esac
done

# _pin KEY: the value of the single KEY=value line, empty when absent.
_pin() {
    sed -n "s/^$1=//p" "${PINS}" | head -n 1
}

# Validate the pin file; sets VERSION, SHA_AMD64, SHA_ARM64.
_check_pins() {
    [[ -f "${PINS}" ]] || { _err "pins file not found: ${PINS}"; exit 1; }
    VERSION="$(_pin HERDR_VERSION)"
    SHA_AMD64="$(_pin HERDR_SHA256_AMD64)"
    SHA_ARM64="$(_pin HERDR_SHA256_ARM64)"
    local _k _v
    if [[ -z "${VERSION}" ]]; then
        _err "HERDR_VERSION is missing in ${PINS}"; exit 1
    fi
    if [[ ! "${VERSION}" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
        _err "HERDR_VERSION must be a plain x.y.z, got '${VERSION}' in ${PINS}"; exit 1
    fi
    for _k in HERDR_SHA256_AMD64 HERDR_SHA256_ARM64; do
        _v="$(_pin "${_k}")"
        if [[ -z "${_v}" ]]; then
            _err "${_k} is missing in ${PINS}: every architecture needs a pinned sha256"; exit 1
        fi
        if [[ ! "${_v}" =~ ^[0-9a-f]{64}$ ]]; then
            _err "${_k} must be 64 lowercase hex characters, got '${_v}' in ${PINS}"; exit 1
        fi
    done
}

_check_pins
if [[ "${CHECK}" -eq 1 ]]; then
    printf 'herdr pins OK: %s (amd64 + arm64)\n' "${VERSION}"
    exit 0
fi

case "${ARCH}" in
    amd64) ASSET="herdr-linux-x86_64"; WANT="${SHA_AMD64}" ;;
    arm64) ASSET="herdr-linux-aarch64"; WANT="${SHA_ARM64}" ;;
    "") _usage_die "--arch is required" ;;
    *) _usage_die "unsupported architecture '${ARCH}' (amd64 or arm64)" ;;
esac

WORK="$(mktemp -d)"
trap 'rm -rf "${WORK}"' EXIT
URL="${BASE}/v${VERSION}/${ASSET}"
printf 'herdr-install: downloading %s\n' "${URL}" >&2
if ! curl --fail --silent --show-error --location --retry 3 --output "${WORK}/${ASSET}" "${URL}"; then
    _err "download failed: ${URL}"
    exit 1
fi
GOT="$(sha256sum "${WORK}/${ASSET}" | cut -d' ' -f1)"
if [[ "${GOT}" != "${WANT}" ]]; then
    _err "sha256 mismatch for ${ASSET} ${VERSION}: pinned ${WANT}, downloaded ${GOT}"
    exit 1
fi

install -d -m 0755 "${DEST}/libexec/worktool" "${DEST}/bin"
install -m 0555 "${WORK}/${ASSET}" "${DEST}/libexec/worktool/herdr"
install -m 0755 "${HERE}/herdr-wrapper.sh" "${DEST}/bin/herdr"
printf 'herdr-install: herdr %s (%s) verified and installed under %s\n' "${VERSION}" "${ARCH}" "${DEST}" >&2
