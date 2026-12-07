#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/common.sh"

_ensure_kvm_group() {
    [[ -e /dev/kvm ]] || return 0
    [[ -r /dev/kvm && -w /dev/kvm ]] && return 0
    id -nG | tr ' ' '\n' | grep -qx kvm && return 0
    local me members
    me="$(id -un)"
    members=",$(getent group kvm 2>/dev/null | cut -d: -f4),"
    if [[ "$members" == *",${me},"* ]]; then
        info "Re-execing under 'sg kvm' (kvm group on disk but not in session)"
        exec sg kvm -c "$(printf '%q ' "$0" "$@")"
    fi
    die "User '${me}' is not in the 'kvm' group. Run: sudo usermod -aG kvm \$USER && newgrp kvm"
}

do_guest() {
    _ensure_kvm_group "guest" "$@"
    info "=== Launching guest ==="

    require_cmd "$QEMU_BIN"
    require_file "$ROOTFS_IMG" "rootfs (run: tools/build.sh rootfs)"
    local bzimage="${KERNEL_BUILD_DIR}/arch/x86/boot/bzImage"
    require_file "$bzimage" "kernel bzImage (run: tools/build.sh kernel)"

    local scratch_args=()
    if [[ -f "$SCRATCH_IMG" ]]; then
        scratch_args=(
            -drive "file=${SCRATCH_IMG},if=virtio,format=raw,cache=none"
        )
        info "Scratch: ${SCRATCH_IMG} as /dev/vdb (${SCRATCH_SIZE} raw)"
    else
        warn "No scratch disk at ${SCRATCH_IMG}; /dev/vdb will be absent. Run: ./build.sh scratch"
    fi

    local args=(
        -enable-kvm
        -cpu    "$QEMU_CPU"
        -m      "$QEMU_MEM"
        -smp    "$QEMU_CPUS"
        -no-reboot
        -nographic
        -serial mon:stdio
        -netdev "user,id=net0,hostfwd=tcp::${QEMU_SSH_PORT}-:22"
        -device "virtio-net-pci,netdev=net0"
        -drive  "file=${ROOTFS_IMG},if=virtio,format=qcow2,snapshot=on"
        ${scratch_args[@]+"${scratch_args[@]}"}
        -kernel "$bzimage"
        -append "root=/dev/vda4 console=ttyS0 rw"
    )

    info "SSH: ssh -p ${QEMU_SSH_PORT} root@localhost    Exit: Ctrl-A X"
    exec "$QEMU_BIN" "${args[@]}"
}

do_guest_stop() {
    local pids
    pids=$(pgrep -f "qemu-system-x86_64.*hostfwd=tcp::${QEMU_SSH_PORT}" 2>/dev/null || true)
    [[ -n "$pids" ]] || { warn "No running guest on port ${QEMU_SSH_PORT}"; return 0; }

    info "Sending SIGTERM to ${pids}"
    kill $pids 2>/dev/null || true
    sleep 2
    if kill -0 $pids 2>/dev/null; then
        warn "SIGTERM insufficient; sending SIGKILL"
        kill -9 $pids 2>/dev/null || true
    fi
    info "Guest stopped."
}

_ssh_opts=(
    -o StrictHostKeyChecking=no
    -o UserKnownHostsFile=/dev/null
    -o LogLevel=ERROR
)

do_ssh() {
    exec ssh -p "$QEMU_SSH_PORT" "${_ssh_opts[@]}" root@localhost "$@"
}

do_scp() {
    [[ $# -ge 2 ]] || die "scp: need at least one source and one destination"
    local args=()
    local a
    for a in "$@"; do
        case "$a" in
            guest:*) args+=("root@localhost:${a#guest:}") ;;
            *)       args+=("$a") ;;
        esac
    done
    exec scp -P "$QEMU_SSH_PORT" "${_ssh_opts[@]}" "${args[@]}"
}

_guest_reachable() {
    ssh -p "$QEMU_SSH_PORT" "${_ssh_opts[@]}" -o ConnectTimeout=3 root@localhost true 2>/dev/null
}

do_reset() {
    [[ -n "${NO_RESET:-}" ]] && { info "NO_RESET set — leaving the scratch volume as-is"; return 0; }
    _guest_reachable || die "guest not reachable on ssh port ${QEMU_SSH_PORT} — start it: $0 guest"
    info "resetting the scratch data disk in the guest (clean slate for the next case)"
    ssh -p "$QEMU_SSH_PORT" "${_ssh_opts[@]}" root@localhost '
        umount /mnt/fi 2>/dev/null
        for d in fi_crypt fi_int; do
            [ -b /dev/mapper/$d ] && { cryptsetup close $d 2>/dev/null \
                || integritysetup close $d 2>/dev/null || dmsetup remove -f $d 2>/dev/null; }
        done
        dd if=/dev/zero of=/dev/vdb bs=1M count=96 conv=fsync status=none 2>/dev/null
        blockdev --flushbufs /dev/vdb 2>/dev/null; true
    ' >/dev/null 2>&1 || warn "scratch reset reported warnings (continuing)"
    info "scratch reset — /dev/vdb is blank"
}

usage() {
    cat >&2 <<EOF
Usage: $0 {guest|guest-stop|ssh|scp|reset}

  guest           Direct-kernel-boot the bzImage with the rootfs qcow2 under
                  QEMU/KVM (rootfs is snapshot=on, so the guest stays pristine).
  guest-stop      Kill a running guest identified by SSH forward port ${QEMU_SSH_PORT}.
  ssh [cmd...]    SSH into the running guest as root.
  scp <src> <dst> Copy files to/from the guest. Use 'guest:' as the guest side,
                  e.g. run.sh scp ./payload guest:/tmp/
  reset           Wipe the scratch data disk (/dev/vdb) in the running guest so
                  the next case formats a fresh stack. Skip with NO_RESET=1.
EOF
    exit 1
}

case "${1:-}" in
    guest)      shift; do_guest "$@" ;;
    guest-stop) do_guest_stop        ;;
    ssh)        shift; do_ssh "$@"   ;;
    scp)        shift; do_scp "$@"   ;;
    reset)      do_reset             ;;
    *)          usage                ;;
esac
