#!/usr/bin/env bash

set -euo pipefail

HARNESS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GUEST_HOME="${GUEST_HOME:-$HARNESS_DIR}"
PROJECT_ROOT="$GUEST_HOME"

KERNEL_DIR="${PROJECT_ROOT}/kernel"

BUILD_DIR="${PROJECT_ROOT}/build"
KERNEL_BUILD_DIR="${BUILD_DIR}/kernel"

VM_DIR="${BUILD_DIR}/vm"
ROOTFS_IMG="${VM_DIR}/rootfs.qcow2"

SCRATCH_IMG="${VM_DIR}/scratch.img"
SCRATCH_SIZE="${SCRATCH_SIZE:-512M}"

KERNEL_VERSION="7.0.6"

NPROC="$(nproc)"

QEMU_BIN="${QEMU_BIN:-qemu-system-x86_64}"
QEMU_MEM="${QEMU_MEM:-2G}"
QEMU_CPUS="${QEMU_CPUS:-2}"
QEMU_SSH_PORT="${QEMU_SSH_PORT:-2222}"
QEMU_CPU="${QEMU_CPU:-host}"

_RED='\033[0;31m'; _GREEN='\033[0;32m'; _YELLOW='\033[1;33m'; _NC='\033[0m'

info() { printf "${_GREEN}[+]${_NC} %s\n" "$*"; }
warn() { printf "${_YELLOW}[!]${_NC} %s\n" "$*"; }
die()  { printf "${_RED}[x]${_NC} %s\n" "$*" >&2; exit 1; }

require_dir()  { [[ -d "$1" ]] || die "Required directory missing: ${2:-$1} ($1)"; }
require_file() { [[ -f "$1" ]] || die "Required file missing: ${2:-$1} ($1)"; }
require_cmd()  { command -v "$1" &>/dev/null || die "Required command not found: $1"; }
