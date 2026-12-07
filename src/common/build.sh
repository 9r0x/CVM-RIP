#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/common.sh"

kc_enable()  { sed -i "/^CONFIG_$2=/d; /^# CONFIG_$2 is not set/d" "$1"; echo "CONFIG_$2=y" >> "$1"; }
kc_module()  { sed -i "/^CONFIG_$2=/d; /^# CONFIG_$2 is not set/d" "$1"; echo "CONFIG_$2=m" >> "$1"; }
kc_disable() { sed -i "/^CONFIG_$2=/d; /^# CONFIG_$2 is not set/d" "$1"; echo "# CONFIG_$2 is not set" >> "$1"; }
kc_str()     { sed -i "/^CONFIG_$2=/d" "$1"; echo "CONFIG_$2=\"$3\"" >> "$1"; }

build_kernel() {
    info "=== Building guest kernel (linux-${KERNEL_VERSION}) ==="
    require_dir "$KERNEL_DIR" "kernel sources"
    require_file "${KERNEL_DIR}/Makefile" "kernel Makefile"
    mkdir -p "$KERNEL_BUILD_DIR"

    local cfg="${KERNEL_BUILD_DIR}/.config"
    if [[ ! -f "$cfg" ]]; then
        info "Generating x86_64_defconfig"
        make -C "$KERNEL_DIR" O="$KERNEL_BUILD_DIR" x86_64_defconfig
    else
        info "Reusing existing .config"
    fi

    kc_str     "$cfg" LOCALVERSION "-cmp"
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

    kc_enable  "$cfg" DEBUG_INFO
    kc_disable "$cfg" DEBUG_INFO_NONE
    kc_disable "$cfg" DEBUG_INFO_REDUCED

    kc_disable "$cfg" KASAN
    kc_disable "$cfg" KFENCE

    make -C "$KERNEL_DIR" O="$KERNEL_BUILD_DIR" olddefconfig
    info "Building bzImage + modules (-j${NPROC})"
    make -C "$KERNEL_DIR" O="$KERNEL_BUILD_DIR" -j"$NPROC" bzImage modules

    info "Done. bzImage: ${KERNEL_BUILD_DIR}/arch/x86/boot/bzImage"
    _install_modules_to_rootfs
}

_install_modules_to_rootfs() {
    if [[ ! -f "$ROOTFS_IMG" ]]; then
        info "No rootfs at ${ROOTFS_IMG}; skipping module install."
        return 0
    fi
    if ! command -v virt-customize &>/dev/null; then
        warn "virt-customize not installed — modules NOT installed into rootfs."
        return 0
    fi
    if pgrep -f "qemu-system-x86_64.*${ROOTFS_IMG}" &>/dev/null; then
        warn "Guest appears to be running against ${ROOTFS_IMG}; skipping install."
        warn "Stop it first: tools/run.sh guest-stop"
        return 0
    fi
    local bzimage="${KERNEL_BUILD_DIR}/arch/x86/boot/bzImage"
    if [[ ! -f "${KERNEL_BUILD_DIR}/.config" || ! -f "$bzimage" ]]; then
        info "No kernel build yet at ${KERNEL_BUILD_DIR}; skipping module install."
        return 0
    fi

    local version sentinel
    version="$(make -C "$KERNEL_DIR" O="$KERNEL_BUILD_DIR" -s kernelrelease)"
    sentinel="${VM_DIR}/.modules-${version}.installed"
    if [[ -f "$sentinel" && "$sentinel" -nt "$bzimage" ]]; then
        info "Modules for ${version} already installed in rootfs."
        return 0
    fi

    info "Installing modules ${version} into ${ROOTFS_IMG}"

    local staging
    staging="$(mktemp -d)"
    trap "rm -rf '$staging'" RETURN

    make -C "$KERNEL_DIR" O="$KERNEL_BUILD_DIR" \
        INSTALL_MOD_PATH="$staging" modules_install >/dev/null

    local modules_tar="${staging}/modules.tar.gz"
    tar -czf "$modules_tar" -C "$staging" lib

    sudo virt-customize \
        -a "$ROOTFS_IMG" \
        --upload "${modules_tar}:/tmp/modules.tar.gz" \
        --run-command "tar --keep-directory-symlink -xzf /tmp/modules.tar.gz -C / && rm -f /tmp/modules.tar.gz" \
        --run-command "depmod ${version}"

    touch "$sentinel"
    info "Modules ${version} installed."
}

build_rootfs() {
    info "=== Preparing guest rootfs ==="
    mkdir -p "$VM_DIR"

    if [[ -f "$ROOTFS_IMG" ]]; then
        info "Rootfs already present at ${ROOTFS_IMG} (skipping)"
        return 0
    fi

    require_cmd wget
    require_cmd qemu-img
    require_cmd virt-resize
    require_cmd virt-customize

    local rootfs_size="${ROOTFS_SIZE:-8G}"

    local img_url="https://cloud-images.ubuntu.com/resolute/current/resolute-server-cloudimg-amd64.img"
    local src_img="${VM_DIR}/cloudimg.qcow2"
    info "Downloading Ubuntu 26.04 cloud image"
    wget -O "$src_img" "$img_url"

    info "Growing rootfs to ${rootfs_size} via virt-resize"
    qemu-img create -f qcow2 "$ROOTFS_IMG" "$rootfs_size" >/dev/null
    local root_part
    root_part="$(sudo virt-filesystems --partitions --long --csv -a "$src_img" \
        | awk -F, 'NR>1 { print $1, $4+0 }' \
        | sort -k2 -n -r \
        | awk 'NR==1 { print $1 }')"
    [[ -n "$root_part" ]] || die "could not detect root partition in $src_img"
    info "Detected root partition: $root_part"
    sudo virt-resize --quiet --expand "$root_part" "$src_img" "$ROOTFS_IMG"
    rm -f "$src_img"

    info "Configuring with virt-customize"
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
        --write "/etc/netplan/00-eth.yaml:${netplan_yaml}"
        --run-command "chmod 600 /etc/netplan/00-eth.yaml"
        --run-command "systemctl mask systemd-networkd-wait-online.service"
        --install "openssh-server,cryptsetup,cryptsetup-bin,kmod"
    )
    local pubkey
    pubkey="$(find ~/.ssh -maxdepth 1 -name '*.pub' -print -quit 2>/dev/null || true)"
    [[ -n "$pubkey" ]] && vc_args+=(--ssh-inject "root:file:${pubkey}")
    sudo virt-customize "${vc_args[@]}"

    info "Rootfs ready: $ROOTFS_IMG"
    _install_modules_to_rootfs
}

build_scratch() {
    info "=== Preparing scratch disk ==="
    mkdir -p "$VM_DIR"
    if [[ -f "$SCRATCH_IMG" ]]; then
        info "Scratch disk already present at ${SCRATCH_IMG} (skipping)"
        return 0
    fi
    require_cmd qemu-img
    qemu-img create -f raw "$SCRATCH_IMG" "$SCRATCH_SIZE" >/dev/null
    info "Scratch disk ready: ${SCRATCH_IMG} (${SCRATCH_SIZE} raw) → guest /dev/vdb"
}

usage() {
    cat >&2 <<EOF
Usage: $0 {kernel|rootfs|scratch|all}

  kernel    Build the guest kernel from ./kernel (linux-${KERNEL_VERSION}) with
            dm-crypt + dm-integrity enabled. Installs modules into the rootfs
            qcow2 if present.
  rootfs    Download Ubuntu 26.04 cloud image and customise it for the guest
            (ssh, cryptsetup, integritysetup) → build/vm/rootfs.qcow2.
  scratch   Create the raw scratch disk (${SCRATCH_SIZE}, override via SCRATCH_SIZE)
            attached as virtio-blk /dev/vdb for the dm-integrity fault-inject labs.
  all       kernel + rootfs + scratch
EOF
    exit 1
}

case "${1:-}" in
    kernel)  build_kernel  ;;
    rootfs)  build_rootfs  ;;
    scratch) build_scratch ;;
    all)     build_rootfs; build_kernel; build_scratch ;;
    *)       usage ;;
esac
