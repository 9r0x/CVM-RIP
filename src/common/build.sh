#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/common.sh"

kc_enable() { sed -i "/^CONFIG_$2=/d; /^# CONFIG_$2 is not set/d" "$1"; echo "CONFIG_$2=y" >> "$1"; }
kc_module() { sed -i "/^CONFIG_$2=/d; /^# CONFIG_$2 is not set/d" "$1"; echo "CONFIG_$2=m" >> "$1"; }
kc_disable() { sed -i "/^CONFIG_$2=/d; /^# CONFIG_$2 is not set/d" "$1"; echo "# CONFIG_$2 is not set" >> "$1"; }
kc_str() { sed -i "/^CONFIG_$2=/d" "$1"; echo "CONFIG_$2=\"$3\"" >> "$1"; }

install_modules() {
    [ -f "$ROOTFS_IMG" ] || { info "no rootfs at $ROOTFS_IMG; skipping module install"; return 0; }
    command -v virt-customize >/dev/null || { info "virt-customize not installed; modules not installed"; return 0; }
    local bzimage="${KERNEL_BUILD_DIR}/arch/x86/boot/bzImage"
    [ -f "${KERNEL_BUILD_DIR}/.config" ] && [ -f "$bzimage" ] || return 0
    local version sentinel staging
    version="$(make -C "$KERNEL_DIR" O="$KERNEL_BUILD_DIR" -s kernelrelease)"
    sentinel="${VM_DIR}/.modules-${version}.installed"
    [ -f "$sentinel" ] && [ "$sentinel" -nt "$bzimage" ] && { info "modules $version already installed"; return 0; }
    staging="$(mktemp -d)"
    make -C "$KERNEL_DIR" O="$KERNEL_BUILD_DIR" INSTALL_MOD_PATH="$staging" modules_install >/dev/null
    tar -czf "$staging/modules.tar.gz" -C "$staging" lib
    sudo virt-customize -a "$ROOTFS_IMG" \
        --upload "${staging}/modules.tar.gz:/tmp/modules.tar.gz" \
        --run-command "tar --keep-directory-symlink -xzf /tmp/modules.tar.gz -C / && rm -f /tmp/modules.tar.gz" \
        --run-command "depmod ${version}"
    rm -rf "$staging"
    touch "$sentinel"
    info "modules $version installed"
}

build_kernel() {
    info "building guest kernel linux-$KERNEL_VERSION"
    if [ ! -f "$KERNEL_DIR/Makefile" ]; then
        local tarball="linux-$KERNEL_VERSION.tar.xz"
        require_cmd wget
        mkdir -p "$KERNEL_DIR"
        wget -q "https://cdn.kernel.org/pub/linux/kernel/v7.x/$tarball" -O "$KERNEL_DIR/$tarball"
        tar -C "$KERNEL_DIR" -xJf "$KERNEL_DIR/$tarball" --strip-components=1
        rm -f "$KERNEL_DIR/$tarball"
    fi
    mkdir -p "$KERNEL_BUILD_DIR"
    local cfg="${KERNEL_BUILD_DIR}/.config"
    if [ ! -f "$cfg" ]; then
        make -C "$KERNEL_DIR" O="$KERNEL_BUILD_DIR" x86_64_defconfig
    else
        info "reusing $cfg"
    fi

    kc_str "$cfg" LOCALVERSION "-cmp"
    kc_disable "$cfg" LOCALVERSION_AUTO

    kc_enable "$cfg" VIRTIO
    kc_enable "$cfg" VIRTIO_PCI
    kc_enable "$cfg" VIRTIO_BLK
    kc_enable "$cfg" VIRTIO_NET
    kc_enable "$cfg" VIRTIO_CONSOLE
    kc_enable "$cfg" SERIAL_8250
    kc_enable "$cfg" SERIAL_8250_CONSOLE

    kc_disable "$cfg" BLK_DEV_NVME
    kc_disable "$cfg" NVME_CORE
    kc_enable "$cfg" EXT4_FS
    kc_enable "$cfg" TMPFS
    kc_enable "$cfg" DEVTMPFS
    kc_enable "$cfg" DEVTMPFS_MOUNT

    kc_enable "$cfg" BLK_DEV_DM
    kc_module "$cfg" DM_CRYPT
    kc_module "$cfg" DM_INTEGRITY

    kc_enable "$cfg" CRYPTO
    kc_enable "$cfg" CRYPTO_USER_API
    kc_enable "$cfg" CRYPTO_USER_API_SKCIPHER
    kc_enable "$cfg" CRYPTO_USER_API_HASH
    kc_enable "$cfg" CRYPTO_USER_API_AEAD
    kc_enable "$cfg" CRYPTO_USER_API_RNG
    kc_enable "$cfg" CRYPTO_AES
    kc_enable "$cfg" CRYPTO_XTS
    kc_enable "$cfg" CRYPTO_HMAC
    kc_enable "$cfg" CRYPTO_SHA256
    kc_enable "$cfg" CRYPTO_SHA512
    kc_enable "$cfg" CRYPTO_GCM
    kc_enable "$cfg" CRYPTO_CTR
    kc_enable "$cfg" CRYPTO_GHASH
    kc_enable "$cfg" CRYPTO_SEQIV
    kc_enable "$cfg" CRYPTO_CHACHA20POLY1305
    kc_enable "$cfg" IKCONFIG
    kc_enable "$cfg" IKCONFIG_PROC

    kc_enable "$cfg" DEBUG_INFO
    kc_disable "$cfg" DEBUG_INFO_NONE
    kc_disable "$cfg" DEBUG_INFO_REDUCED

    kc_disable "$cfg" KASAN
    kc_disable "$cfg" KFENCE

    make -C "$KERNEL_DIR" O="$KERNEL_BUILD_DIR" olddefconfig
    info "building bzImage + modules (-j$NPROC)"
    make -C "$KERNEL_DIR" O="$KERNEL_BUILD_DIR" -j"$NPROC" bzImage modules
    install_modules
}

build_rootfs() {
    info "preparing guest rootfs"
    mkdir -p "$VM_DIR"
    if [ -f "$ROOTFS_IMG" ]; then
        info "rootfs already present at $ROOTFS_IMG"
        return 0
    fi
    require_cmd wget
    require_cmd qemu-img
    require_cmd virt-resize
    require_cmd virt-customize

    local rootfs_size="${ROOTFS_SIZE:-8G}" src_img="${VM_DIR}/cloudimg.qcow2" root_part pubkey
    wget -q -O "$src_img" "https://cloud-images.ubuntu.com/resolute/current/resolute-server-cloudimg-amd64.img"
    qemu-img create -f qcow2 "$ROOTFS_IMG" "$rootfs_size" >/dev/null
    root_part="$(sudo virt-filesystems --partitions --long --csv -a "$src_img" \
        | awk -F, 'NR>1 { print $1, $4+0 }' | sort -k2 -n -r | awk 'NR==1 { print $1 }')"
    [ -n "$root_part" ] || die "could not detect the root partition in $src_img"
    sudo virt-resize --quiet --expand "$root_part" "$src_img" "$ROOTFS_IMG"
    rm -f "$src_img"

    local netplan_yaml='network:
  version: 2
  ethernets:
    alleth:
      match:
        name: "e*"
      dhcp4: true
      dhcp6: false
'
    local vc_args=(
        -a "$ROOTFS_IMG"
        --root-password password:changeme
        --run-command "sed -i 's/^#\?PermitRootLogin.*/PermitRootLogin yes/' /etc/ssh/sshd_config"
        --run-command "echo 'PasswordAuthentication yes' > /etc/ssh/sshd_config.d/99-allow-password.conf"
        --run-command "systemctl enable ssh"
        --run-command "ssh-keygen -A"
        --write "/etc/netplan/00-eth.yaml:${netplan_yaml}"
        --run-command "chmod 600 /etc/netplan/00-eth.yaml"
        --run-command "systemctl mask systemd-networkd-wait-online.service"
        --install "openssh-server,cryptsetup,cryptsetup-bin,kmod,python3-numpy,sshpass"
    )
    pubkey="$(find ~/.ssh -maxdepth 1 -name '*.pub' -print -quit 2>/dev/null || true)"
    [ -n "$pubkey" ] && vc_args+=(--ssh-inject "root:file:${pubkey}")
    sudo virt-customize "${vc_args[@]}"
    install_modules
}

build_scratch() {
    mkdir -p "$VM_DIR"
    if [ -f "$SCRATCH_IMG" ]; then
        info "scratch disk already present at $SCRATCH_IMG"
        return 0
    fi
    require_cmd qemu-img
    qemu-img create -f raw "$SCRATCH_IMG" "$SCRATCH_SIZE" >/dev/null
    info "scratch disk ready: $SCRATCH_IMG ($SCRATCH_SIZE, guest /dev/vdb)"
}

case "${1:-}" in
    kernel) build_kernel ;;
    rootfs) build_rootfs ;;
    scratch) build_scratch ;;
    all) build_rootfs; build_kernel; build_scratch ;;
    *) echo "usage: $0 {kernel|rootfs|scratch|all}" >&2; exit 1 ;;
esac
