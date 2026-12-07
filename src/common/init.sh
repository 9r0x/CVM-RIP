#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/common.sh"

[[ $EUID -eq 0 ]] || { exec sudo "$0" "$@"; }

command -v apt-get &>/dev/null || die "init.sh targets Ubuntu (apt-get not found)."
if [[ -r /etc/os-release ]]; then
    . /etc/os-release
    [[ "${ID:-}" == "ubuntu" ]] \
        || warn "Tested on Ubuntu 26.04; got ${PRETTY_NAME:-unknown}. Continuing."
fi

PKGS=(
    build-essential bc bison flex
    libssl-dev libelf-dev libdw-dev libncurses-dev
    dwarves cpio kmod rsync zstd

    qemu-system-x86 qemu-utils

    libguestfs-tools

    cryptsetup-bin

    git wget curl tmux
)

info "Updating apt indexes"
apt-get update -y

info "Installing ${#PKGS[@]} package(s)"
DEBIAN_FRONTEND=noninteractive apt-get install -y "${PKGS[@]}"

missing=()
for cmd in gcc make ld bc flex bison cpio qemu-system-x86_64 qemu-img cryptsetup; do
    command -v "$cmd" &>/dev/null || missing+=("$cmd")
done
if [[ ${#missing[@]} -gt 0 ]]; then
    warn "Missing after install: ${missing[*]}"
else
    info "All critical tools present."
fi

if [[ -c /dev/kvm ]]; then
    info "/dev/kvm present."
else
    warn "/dev/kvm missing. Enable virtualization in firmware, then: modprobe kvm kvm_amd  (or kvm_intel)"
fi

if [[ -n "${SUDO_USER:-}" && "$SUDO_USER" != "root" ]]; then
    if getent group kvm >/dev/null; then
        if id -nG "$SUDO_USER" | tr ' ' '\n' | grep -qx kvm; then
            info "${SUDO_USER} already in kvm group."
        else
            info "Adding ${SUDO_USER} to kvm group"
            usermod -aG kvm "$SUDO_USER"
            warn "Log out and back in (or run: newgrp kvm) for the new group to take effect."
        fi
    else
        warn "kvm group does not exist; skipping group membership."
    fi
fi

if [[ -f "${KERNEL_DIR}/Makefile" ]]; then
    info "Kernel sources present at ${KERNEL_DIR}"
else
    warn "Kernel sources not found at ${KERNEL_DIR}."
    warn "Extract linux-${KERNEL_VERSION}.tar.xz into ${KERNEL_DIR} before building."
fi

info "=== Setup complete ==="
info "Next steps:"
info "  1. tools/build.sh all       # kernel + rootfs"
info "  2. tools/run.sh guest       # boot the guest"
info "  3. tools/run.sh ssh         # ssh in (once it's up)"
