#!/usr/bin/env bash
set -euo pipefail

PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

HOST_KERNEL_DIR="${PROJECT_ROOT}/host-kernel/linux"
GUEST_KERNEL_DIR="${PROJECT_ROOT}/guest-kernel/linux"
MODULE_DIR="${PROJECT_ROOT}/modules/npfsm"
USERLAND_DIR="${PROJECT_ROOT}/userland"

BUILD_DIR="${PROJECT_ROOT}/build"
HOST_BUILD_DIR="${HOST_BUILD_DIR:-${BUILD_DIR}/host}"
GUEST_BUILD_DIR="${BUILD_DIR}/guest"
PATCHES_DIR="${BUILD_DIR}/patches"
VM_DIR="${BUILD_DIR}/vm"
ROOTFS_IMG="${ROOTFS_IMG:-${VM_DIR}/rootfs.qcow2}"
DMINT_IMG="${DMINT_IMG:-${VM_DIR}/dmint.raw}"
DMINT_KEY="${DMINT_KEY:-${VM_DIR}/dmint.key}"

KERNEL_BASE_TAG="v6.18.23"
NPROC="$(nproc)"

QEMU_BIN="${QEMU_BIN:-qemu-system-x86_64}"
QEMU_MEM="${QEMU_MEM:-1G}"
QEMU_CPUS="${QEMU_CPUS:-1}"
QEMU_SSH_PORT="${QEMU_SSH_PORT:-2222}"

QEMU_CPU="${QEMU_CPU:-EPYC-Milan-v3}"

_pick() { [[ -f "$1" ]] && printf '%s' "$1"; }
OVMF_AMDSEV="$(_pick /usr/share/ovmf/OVMF.amdsev.fd       || true)"
OVMF_CODE="$(_pick          /usr/share/OVMF/OVMF_CODE_4M.fd || true)"

_RED='\033[0;31m'; _GREEN='\033[0;32m'; _YELLOW='\033[1;33m'; _NC='\033[0m'
info() { printf "${_GREEN}[+]${_NC} %s\n" "$*"; }
warn() { printf "${_YELLOW}[!]${_NC} %s\n" "$*"; }
die()  { printf "${_RED}[x]${_NC} %s\n" "$*" >&2; exit 1; }

require_dir()  { [[ -d "$1" ]] || die "Missing directory: ${2:-$1}"; }
require_file() { [[ -f "$1" ]] || die "Missing file: ${2:-$1}"; }
require_cmd()  { command -v "$1" &>/dev/null || die "Command not found: $1"; }
