#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/common.sh"

[[ $EUID -eq 0 ]] || { exec sudo "$0" "$@"; }

command -v apt-get &>/dev/null || die "init.sh targets Ubuntu 26.04 (apt-get not found)."
if [[ -r /etc/os-release ]]; then
    . /etc/os-release
    [[ "${ID:-}:${VERSION_ID:-}" == "ubuntu:26.04" ]] \
        || warn "Tested on Ubuntu 26.04 LTS; got ${PRETTY_NAME:-unknown}. Continuing."
fi

PKGS=(
    build-essential bc bison flex
    libssl-dev libelf-dev libdw-dev libncurses-dev
    dwarves cpio kmod rsync zstd

    qemu-system-x86 qemu-utils ovmf ovmf-amdsev

    libguestfs-tools

    git wget curl tmux cpuid
)

info "Updating apt indexes"
apt-get update -y

info "Installing ${#PKGS[@]} package(s)"
DEBIAN_FRONTEND=noninteractive apt-get install -y "${PKGS[@]}"

missing=()
for cmd in gcc make ld bc flex bison cpio qemu-system-x86_64 qemu-img git; do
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
    warn "/dev/kvm missing. Enable virtualization in firmware, then: modprobe kvm kvm_amd"
fi

if   [[ -d /sys/module/kvm_amd   ]]; then info "kvm_amd active (built-in or loaded)."
elif [[ -d /sys/module/kvm_intel ]]; then info "kvm_intel active (SEV-SNP requires AMD)."
else warn "KVM not active. If using a stock kernel: modprobe kvm kvm_amd"
fi

sev_rule=/etc/udev/rules.d/71-sev.rules
if [[ ! -f "$sev_rule" ]]; then
    info "Installing udev rule ${sev_rule} (group=kvm mode=0660 for /dev/sev)"
    cat > "$sev_rule" <<'EOF'
# SEV-SNP requires QEMU to open /dev/sev. Match /dev/kvm's group/mode so any
# user in the kvm group can launch confidential guests.
KERNEL=="sev", GROUP="kvm", MODE="0660"
EOF
    udevadm control --reload-rules
    [[ -e /dev/sev ]] && udevadm trigger --action=change /dev/sev
else
    info "udev rule for /dev/sev already present."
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

if [[ -n "$OVMF_CODE" ]]; then
    info "OVMF firmware: ${OVMF_CODE}"
else
    warn "No OVMF_CODE.fd found after install; check the ovmf package."
fi

if [[ -d "${PROJECT_ROOT}/.git" ]]; then
    info "Initializing submodules"
    git -C "$PROJECT_ROOT" submodule update --init --recursive
fi

info "=== Setup complete ==="
info "Next steps:"
info "  1. tools/build.sh all         # host + guest + module + userland + rootfs"
info "  2. sudo tools/run.sh install-host   # install kernel; reboot"
info "  3. tools/run.sh guest         # boot the SEV-SNP guest"
