#!/usr/bin/env bash

HARNESS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
KERNEL_DIR="${GUEST_HOME:-$HARNESS_DIR}/kernel"
KERNEL_VERSION="7.0.6"
BUILD_DIR="${GUEST_HOME:-$HARNESS_DIR}/build"
KERNEL_BUILD_DIR="$BUILD_DIR/kernel"
VM_DIR="$BUILD_DIR/vm"
ROOTFS_IMG="$VM_DIR/rootfs.qcow2"
SCRATCH_IMG="$VM_DIR/scratch.img"
GUEST_PID="$VM_DIR/guest.pid"
SCRATCH_SIZE="${SCRATCH_SIZE:-512M}"
NPROC="$(nproc)"
QEMU_BIN="${QEMU_BIN:-qemu-system-x86_64}"
QEMU_MEM="${QEMU_MEM:-2G}"
QEMU_CPUS="${QEMU_CPUS:-2}"
QEMU_SSH_PORT="${QEMU_SSH_PORT:-2222}"
QEMU_CPU="${QEMU_CPU:-host}"

info() { echo "[+] $*"; }
die() { echo "[x] $*" >&2; exit 1; }
require_cmd() { command -v "$1" >/dev/null 2>&1 || die "command not found: $1"; }
require_file() { [ -f "$1" ] || die "missing file: $1 (run build.sh all)"; }
