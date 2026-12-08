#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/common.sh"

kc_enable()  { sed -i "/^CONFIG_$2=/d; /^# CONFIG_$2 is not set/d" "$1"; echo "CONFIG_$2=y" >> "$1"; }
kc_module()  { sed -i "/^CONFIG_$2=/d; /^# CONFIG_$2 is not set/d" "$1"; echo "CONFIG_$2=m" >> "$1"; }
kc_disable() { sed -i "/^CONFIG_$2=/d; /^# CONFIG_$2 is not set/d" "$1"; echo "# CONFIG_$2 is not set" >> "$1"; }
kc_str()     { sed -i "/^CONFIG_$2=/d" "$1"; echo "CONFIG_$2=\"$3\"" >> "$1"; }

ensure_tree() { [[ -f "$1/Makefile" ]] || "$SCRIPT_DIR/fetch-kernels.sh" "$2"; }

build_host() {
    info "=== Building host kernel ==="
    ensure_tree "$HOST_KERNEL_DIR" host
    mkdir -p "$HOST_BUILD_DIR"

    local cfg="${HOST_BUILD_DIR}/.config"
    if [[ ! -f "$cfg" ]]; then
        local boot_cfg="/boot/config-$(uname -r)"
        if [[ -f "$boot_cfg" ]]; then
            cp "$boot_cfg" "$cfg"
        else
            make -C "$HOST_KERNEL_DIR" O="$HOST_BUILD_DIR" x86_64_defconfig
        fi
    fi

    kc_str     "$cfg" LOCALVERSION "-npfsm"
    kc_disable "$cfg" LOCALVERSION_AUTO
    kc_str     "$cfg" SYSTEM_TRUSTED_KEYS ""
    kc_str     "$cfg" SYSTEM_REVOCATION_KEYS ""

    kc_enable  "$cfg" KVM
    kc_enable  "$cfg" KVM_AMD
    kc_enable  "$cfg" KVM_AMD_SEV
    kc_enable  "$cfg" AMD_MEM_ENCRYPT
    kc_enable  "$cfg" CRYPTO_DEV_CCP
    kc_enable  "$cfg" CRYPTO_DEV_CCP_DD
    kc_enable  "$cfg" CRYPTO_DEV_SP_PSP
    kc_enable  "$cfg" KVM_SMM
    kc_enable  "$cfg" NPFSM
    kc_enable  "$cfg" DEBUG_INFO
    kc_disable "$cfg" DEBUG_INFO_NONE
    kc_disable "$cfg" DEBUG_INFO_REDUCED
    kc_enable  "$cfg" PERF_EVENTS

    make -C "$HOST_KERNEL_DIR" O="$HOST_BUILD_DIR" olddefconfig
    grep -q '^CONFIG_NPFSM=y' "$cfg" \
        || die "CONFIG_NPFSM not enabled after olddefconfig (check KVM_AMD_SEV/X86_64/PERF_EVENTS)."

    make -C "$HOST_KERNEL_DIR" O="$HOST_BUILD_DIR" -j"$NPROC" bzImage modules
    info "Done. bzImage: ${HOST_BUILD_DIR}/arch/x86/boot/bzImage"
}

build_guest() {
    info "=== Building guest kernel ==="
    ensure_tree "$GUEST_KERNEL_DIR" guest
    mkdir -p "$GUEST_BUILD_DIR"

    local cfg="${GUEST_BUILD_DIR}/.config"
    if [[ ! -f "$cfg" ]]; then
        make -C "$GUEST_KERNEL_DIR" O="$GUEST_BUILD_DIR" x86_64_defconfig
    fi

    kc_str  "$cfg" LOCALVERSION "-npfsm-guest"
    kc_disable "$cfg" LOCALVERSION_AUTO

    kc_enable "$cfg" AMD_MEM_ENCRYPT
    kc_enable "$cfg" VIRT_DRIVERS
    kc_enable "$cfg" TSM_REPORTS
    kc_enable "$cfg" SEV_GUEST
    kc_enable "$cfg" EFI
    kc_enable "$cfg" EFI_STUB
    kc_enable "$cfg" VIRTIO
    kc_enable "$cfg" VIRTIO_PCI
    kc_enable "$cfg" VIRTIO_BLK
    kc_enable "$cfg" VIRTIO_NET
    kc_enable "$cfg" VIRTIO_CONSOLE
    kc_enable "$cfg" SERIAL_8250
    kc_enable "$cfg" SERIAL_8250_CONSOLE
    kc_enable "$cfg" EXT4_FS
    kc_enable "$cfg" TMPFS
    kc_enable "$cfg" BLK_DEV_DM
    kc_enable "$cfg" DM_INTEGRITY
    kc_enable "$cfg" CRYPTO
    kc_enable "$cfg" CRYPTO_AES
    kc_enable "$cfg" CRYPTO_XTS
    kc_enable "$cfg" CRYPTO_HMAC
    kc_enable "$cfg" CRYPTO_SHA256
    kc_enable "$cfg" CRYPTO_SHA512
    kc_enable "$cfg" CRYPTO_USER_API_SKCIPHER
    kc_enable "$cfg" CRYPTO_USER_API_AEAD
    kc_enable "$cfg" CRYPTO_USER_API_HASH
    kc_module "$cfg" DM_CRYPT

    make -C "$GUEST_KERNEL_DIR" O="$GUEST_BUILD_DIR" olddefconfig
    make -C "$GUEST_KERNEL_DIR" O="$GUEST_BUILD_DIR" -j"$NPROC" bzImage modules
    info "Done. bzImage: ${GUEST_BUILD_DIR}/arch/x86/boot/bzImage"
    _install_guest_kernel_to_rootfs
}

_install_guest_kernel_to_rootfs() {
    local bzimage="${GUEST_BUILD_DIR}/arch/x86/boot/bzImage"
    [[ -f "$bzimage" ]] || return 0
    [[ -f "$ROOTFS_IMG" ]] || { info "No rootfs; skipping guest kernel install."; return 0; }
    command -v virt-customize &>/dev/null || { warn "virt-customize not installed — guest kernel NOT installed."; return 0; }
    pgrep -f "qemu-system-x86_64.*${ROOTFS_IMG}" &>/dev/null && { warn "Guest running; skipping install."; return 0; }

    local version sentinel
    version="$(make -C "$GUEST_KERNEL_DIR" O="$GUEST_BUILD_DIR" -s kernelrelease)"
    sentinel="${VM_DIR}/.guest-kernel-${version}.installed"
    [[ -f "$sentinel" && "$sentinel" -nt "$bzimage" ]] && { info "Guest kernel ${version} already installed."; return 0; }

    info "Installing guest kernel ${version} into ${ROOTFS_IMG}"
    local staging; staging="$(mktemp -d)"
    trap "rm -rf '$staging'" RETURN

    make -C "$GUEST_KERNEL_DIR" O="$GUEST_BUILD_DIR" \
        INSTALL_MOD_PATH="$staging" modules_install >/dev/null
    local modules_tar="${staging}/modules.tar.gz"
    tar -czf "$modules_tar" -C "$staging" lib

    local lib_recover='if [ ! -L /lib ] && [ -d /lib ]; then cp -a /lib/. /usr/lib/ && rm -rf /lib && ln -s usr/lib /lib; fi'

    local args=(
        -a "$ROOTFS_IMG"
        --install "cryptsetup-initramfs"
        --run-command "$lib_recover"
        --upload "${bzimage}:/boot/vmlinuz-${version}"
        --upload "${modules_tar}:/tmp/modules.tar.gz"
        --run-command "tar --keep-directory-symlink -xzf /tmp/modules.tar.gz -C / && rm -f /tmp/modules.tar.gz"
        --run-command "depmod ${version}"
        --run-command "update-initramfs -c -k ${version}"
        --run-command "mkdir -p /etc/default/grub.d && printf '%s\n%s\n' 'GRUB_DEFAULT=\"Advanced options for Ubuntu>Ubuntu, with Linux ${version}\"' 'GRUB_CMDLINE_LINUX=\"nokaslr\"' > /etc/default/grub.d/99-npfsm.cfg"
        --run-command "update-grub"
    )
    [[ -f "${GUEST_BUILD_DIR}/System.map" ]] && args+=(--upload "${GUEST_BUILD_DIR}/System.map:/boot/System.map-${version}")
    [[ -f "${GUEST_BUILD_DIR}/.config"   ]] && args+=(--upload "${GUEST_BUILD_DIR}/.config:/boot/config-${version}")

    sudo virt-customize "${args[@]}"
    touch "$sentinel"
    info "Guest kernel ${version} installed."
}

build_module() {
    info "=== Building npfsm module ==="
    ensure_tree "$HOST_KERNEL_DIR" host
    local installed="/lib/modules/$(uname -r)/build"
    if [[ ! -f "$HOST_BUILD_DIR/Module.symvers" ]] && sudo grep -q '^CONFIG_NPFSM=y' "$installed/.config" 2>/dev/null; then
        info "no ${HOST_BUILD_DIR}; building against the running kernel ${installed}"
        sudo make -C "$installed" M="$MODULE_DIR" modules
        sudo chown -R "$(id -u):$(id -g)" "$MODULE_DIR"
    else
        require_dir "$HOST_BUILD_DIR" "host build dir (run: $0 host first)"
        make -C "$HOST_KERNEL_DIR" O="$HOST_BUILD_DIR" M="$MODULE_DIR" modules
    fi
    info "Done. npfsm.ko: ${MODULE_DIR}/npfsm.ko"
}

build_userland() {
    info "=== Building userland ==="
    make -C "$USERLAND_DIR" -j"$NPROC" everything
    info "Done."
}

build_rootfs() {
    info "=== Preparing guest rootfs ==="
    mkdir -p "$VM_DIR"
    if [[ -f "$ROOTFS_IMG" ]]; then info "Rootfs exists; skipping."; return 0; fi

    require_cmd wget; require_cmd qemu-img; require_cmd virt-resize; require_cmd virt-customize

    local rootfs_size="${ROOTFS_SIZE:-16G}"
    local img_url="https://cloud-images.ubuntu.com/resolute/current/resolute-server-cloudimg-amd64.img"
    local src_img="${VM_DIR}/cloudimg.qcow2"
    info "Downloading Ubuntu 26.04 cloud image"
    wget -O "$src_img" "$img_url"

    info "Growing rootfs to ${rootfs_size}"
    qemu-img create -f qcow2 "$ROOTFS_IMG" "$rootfs_size" >/dev/null
    local root_part
    root_part="$(sudo virt-filesystems --partitions --long --csv -a "$src_img" \
        | awk -F, 'NR>1 { print $1, $4+0 }' | sort -k2 -n -r | awk 'NR==1 { print $1 }')"
    [[ -n "$root_part" ]] || die "could not detect the root partition in $src_img"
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
        --install "openssh-server,build-essential,kmod,cryptsetup-initramfs,cryptsetup-bin,python3-numpy,sshpass"
    )
    local pubkey; pubkey="$(find ~/.ssh -maxdepth 1 -name '*.pub' -print -quit 2>/dev/null || true)"
    [[ -n "$pubkey" ]] && vc_args+=(--ssh-inject "root:file:${pubkey}")
    sudo virt-customize "${vc_args[@]}"
    info "Rootfs ready: $ROOTFS_IMG"
    _install_guest_kernel_to_rootfs
}

DMINT_KEYVAL="${DMINT_KEYVAL:-123456}"
DMINT_KEYSIZE="${DMINT_KEYSIZE:-${#DMINT_KEYVAL}}"
DMINT_SIZE="${DMINT_SIZE:-64M}"

build_dmint() {
    info "=== Forging dm-integrity trigger image (host) ==="
    require_cmd integritysetup
    require_cmd truncate
    mkdir -p "${VM_DIR}"

    local SUDO=""
    if [[ "$(id -u)" -ne 0 ]]; then
        command -v sudo &>/dev/null || die "dm-int format needs root (run: sudo $0 dm-int)"
        SUDO="sudo"
    fi
    $SUDO modprobe dm-integrity 2>/dev/null || warn "modprobe dm-integrity failed (built-in? continuing)"

    printf '%s' "${DMINT_KEYVAL}" > "${DMINT_KEY}"
    info "key: ${DMINT_KEY} = '${DMINT_KEYVAL}' (${DMINT_KEYSIZE} bytes)"

    rm -f "${DMINT_IMG}"
    truncate -s "${DMINT_SIZE}" "${DMINT_IMG}"

    $SUDO integritysetup format "${DMINT_IMG}" \
        --integrity hmac-sha256 \
        --integrity-key-file "${DMINT_KEY}" \
        --integrity-key-size "${DMINT_KEYSIZE}" \
        --batch-mode
    local _u="${SUDO_UID:-$(id -u)}" _g="${SUDO_GID:-$(id -g)}"
    $SUDO chown "${_u}:${_g}" "${DMINT_IMG}" "${DMINT_KEY}"
    $SUDO chmod 0644 "${DMINT_KEY}"

    info "dm-integrity image: ${DMINT_IMG} (${DMINT_SIZE})"
    info "guest trigger (post-boot, no scp needed with the fixed key):"
    info "  printf '${DMINT_KEYVAL}' > /key"
    info "  integritysetup open /dev/disk/by-id/virtio-npfsmdmint int0 --integrity hmac-sha256 --integrity-key-file /key --integrity-key-size ${DMINT_KEYSIZE}"
    info "  dd if=/dev/mapper/int0 of=/dev/null bs=512 count=1   # drives dm_integrity_rw_tag"
    info "clean up with: tools/clean.sh dm-int"
}

usage() {
    cat >&2 <<EOF
Usage: $0 {host|guest|module|userland|rootfs|dm-int|all}

  host        Patched host kernel (Linux 6.18.23 + NPFSM hooks, CONFIG_NPFSM=y).
  guest       Guest kernel (stock 6.18.23), installed into rootfs with nokaslr.
  module      Out-of-tree npfsm.ko  (requires host build dir).
  userland    libnpfsm + lab.py (FSM).
  rootfs      Ubuntu 26.04 guest disk image under build/vm/.
  dm-int      Forge host-side dm-integrity trigger image + key under build/vm/
              (needs root for integritysetup format; clean: tools/clean.sh dm-int).
  all         host + guest + module + userland + rootfs
EOF
    exit 1
}

case "${1:-}" in
    host)       build_host       ;;
    guest)      build_guest      ;;
    module)     build_module     ;;
    userland)   build_userland   ;;
    rootfs)     build_rootfs     ;;
    dm-int)     build_dmint      ;;
    dmint)      build_dmint      ;;
    all)        build_host; build_guest; build_rootfs; build_module; build_userland ;;
    *)          usage            ;;
esac
