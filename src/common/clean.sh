#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/common.sh"

case "${1:-}" in
    kernel) rm -rf "$KERNEL_BUILD_DIR" ;;
    rootfs) rm -f "$ROOTFS_IMG" "$VM_DIR"/.modules-*.installed ;;
    scratch) rm -f "$SCRATCH_IMG" ;;
    all) rm -rf "$KERNEL_BUILD_DIR"; rm -f "$ROOTFS_IMG" "$VM_DIR"/.modules-*.installed "$SCRATCH_IMG" ;;
    *) echo "usage: $0 {kernel|rootfs|scratch|all}" >&2; exit 1 ;;
esac
[ -d "$VM_DIR" ] && rmdir --ignore-fail-on-non-empty "$VM_DIR"
[ -d "$BUILD_DIR" ] && rmdir --ignore-fail-on-non-empty "$BUILD_DIR"
info "clean complete"
