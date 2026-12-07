#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/common.sh"

clean_kernel() {
    if [[ -d "$KERNEL_BUILD_DIR" ]]; then
        info "Removing ${KERNEL_BUILD_DIR}"
        rm -rf "$KERNEL_BUILD_DIR"
    fi
}

clean_rootfs() {
    if [[ -f "$ROOTFS_IMG" ]]; then
        info "Removing ${ROOTFS_IMG}"
        rm -f "$ROOTFS_IMG"
    fi
    rm -f "${VM_DIR}"/.modules-*.installed 2>/dev/null || true
}

clean_scratch() {
    if [[ -f "$SCRATCH_IMG" ]]; then
        info "Removing ${SCRATCH_IMG}"
        rm -f "$SCRATCH_IMG"
    fi
}

clean_all() {
    clean_kernel
    clean_rootfs
    clean_scratch
    [[ -d "$VM_DIR"    && -z "$(ls -A "$VM_DIR")"    ]] && rmdir "$VM_DIR"
    [[ -d "$BUILD_DIR" && -z "$(ls -A "$BUILD_DIR")" ]] && rmdir "$BUILD_DIR"
}

usage() {
    cat >&2 <<EOF
Usage: $0 {kernel|rootfs|scratch|all}

  kernel    Remove build/kernel/.
  rootfs    Remove build/vm/rootfs.qcow2 (and module-install sentinels).
  scratch   Remove build/vm/scratch.img.
  all       everything above.
EOF
    exit 1
}

case "${1:-}" in
    kernel)  clean_kernel  ;;
    rootfs)  clean_rootfs  ;;
    scratch) clean_scratch ;;
    all)     clean_all     ;;
    *)       usage         ;;
esac

info "Clean complete."
