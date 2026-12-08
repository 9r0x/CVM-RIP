#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/common.sh"

[[ $EUID -eq 0 ]] || exec sudo "$0" "$@"
require_cmd apt-get
PKGS=(
    build-essential bc bison flex
    libssl-dev libelf-dev libdw-dev libncurses-dev
    dwarves cpio kmod rsync zstd
    qemu-system-x86 qemu-utils libguestfs-tools
    cryptsetup-bin e2fsprogs
    python3-numpy python3-matplotlib python3-cryptography python3-venv
    golang-go
    postgresql-18
    git wget curl
)
apt-get update -y
DEBIAN_FRONTEND=noninteractive apt-get install -y "${PKGS[@]}"
apt-get install -y "linux-headers-$(uname -r)" || info "no linux-headers package for $(uname -r): the D2 rate measurement needs them"
[ -c /dev/kvm ] || info "/dev/kvm missing: enable virtualization in firmware"
info "kernel sources go to $KERNEL_DIR (build.sh kernel downloads linux-$KERNEL_VERSION)"
info "next: build.sh all && run.sh guest"
