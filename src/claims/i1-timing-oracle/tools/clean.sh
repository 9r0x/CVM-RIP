#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/common.sh"

clean_host() {
    if [[ -d "$HOST_BUILD_DIR" ]]; then
        info "Removing ${HOST_BUILD_DIR}"
        rm -rf "$HOST_BUILD_DIR"
    fi
}

clean_guest() {
    if [[ -d "$GUEST_BUILD_DIR" ]]; then
        info "Removing ${GUEST_BUILD_DIR}"
        rm -rf "$GUEST_BUILD_DIR"
    fi
}

clean_module() {
    if [[ -d "$MODULE_DIR" && -d "$HOST_BUILD_DIR" ]]; then
        info "Cleaning ${MODULE_DIR}"
        make -C "$HOST_KERNEL_DIR" O="$HOST_BUILD_DIR" M="$MODULE_DIR" clean || true
    fi
}

clean_userland() {
    if [[ -f "${USERLAND_DIR}/Makefile" ]]; then
        info "Cleaning ${USERLAND_DIR}"
        make -C "$USERLAND_DIR" clean || true
    fi
}

clean_verify() {
    if [[ -d "${BUILD_DIR}/verify" ]]; then
        info "Removing ${BUILD_DIR}/verify"
        rm -rf "${BUILD_DIR}/verify"
    fi
}

clean_rootfs() {
    if [[ -d "$VM_DIR" ]]; then
        info "Removing ${VM_DIR}"
        rm -rf "$VM_DIR"
    fi
}

clean_dmint() {
    local SUDO=""
    [[ "$(id -u)" -ne 0 ]] && command -v sudo &>/dev/null && SUDO="sudo"
    if [[ -e "$DMINT_IMG" ]]; then
        local lo
        lo=$($SUDO losetup -j "$DMINT_IMG" 2>/dev/null | cut -d: -f1 || true)
        [[ -n "$lo" ]] && { info "Detaching leftover ${lo}"; $SUDO losetup -d "$lo" 2>/dev/null || true; }
    fi
    if [[ -e "$DMINT_IMG" || -e "$DMINT_KEY" ]]; then
        info "Removing ${DMINT_IMG} + ${DMINT_KEY}"
        rm -f "$DMINT_IMG" "$DMINT_KEY"
    fi
}

clean_all() {
    clean_host
    clean_guest
    clean_module
    clean_userland
    clean_verify
    clean_dmint
    clean_rootfs
    if [[ -d "$BUILD_DIR" && -z "$(ls -A "$BUILD_DIR")" ]]; then
        rmdir "$BUILD_DIR"
    fi
}

usage() {
    cat >&2 <<EOF
Usage: $0 {host|guest|module|userland|verify|rootfs|dm-int|all}

  host      Remove build/host/.
  guest     Remove build/guest/.
  module    make clean in modules/npfsm/.
  userland  make clean in userland/.
  verify    Remove build/verify/.
  rootfs    Remove build/vm/ (rootfs image, OVMF VARS, dm-int image, ...).
  dm-int    Remove just the dm-integrity image + key (+ detach leftover loop dev).
  all       everything above.
EOF
    exit 1
}

case "${1:-}" in
    host)     clean_host     ;;
    guest)    clean_guest    ;;
    module)   clean_module   ;;
    userland) clean_userland ;;
    verify)   clean_verify   ;;
    rootfs)   clean_rootfs   ;;
    dm-int)   clean_dmint    ;;
    dmint)    clean_dmint    ;;
    all)      clean_all      ;;
    *)        usage          ;;
esac

info "Clean complete."
