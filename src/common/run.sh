#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/common.sh"

ensure_kvm_group() {
    [ -e /dev/kvm ] || return 0
    { [ -r /dev/kvm ] && [ -w /dev/kvm ]; } && return 0
    id -nG | tr ' ' '\n' | grep -qx kvm && return 0
    case ",$(getent group kvm | cut -d: -f4)," in
        *",$(id -un),"*) exec sg kvm -c "$(printf '%q ' "$0" "$@")" ;;
    esac
    die "user '$(id -un)' is not in the kvm group: sudo usermod -aG kvm \$USER"
}

do_guest() {
    ensure_kvm_group "$@"
    require_cmd "$QEMU_BIN"
    require_file "$ROOTFS_IMG"
    require_file "$KERNEL_BUILD_DIR/arch/x86/boot/bzImage"
    require_file "$SCRATCH_IMG"
    echo $$ > "$GUEST_PID"
    exec "$QEMU_BIN" -enable-kvm -cpu "$QEMU_CPU" -m "$QEMU_MEM" -smp "$QEMU_CPUS" -no-reboot -nographic \
        -serial mon:stdio -netdev "user,id=net0,hostfwd=tcp:127.0.0.1:${QEMU_SSH_PORT}-:22" -device virtio-net-pci,netdev=net0 \
        -drive "file=${ROOTFS_IMG},if=virtio,format=qcow2,snapshot=on" \
        -drive "file=${SCRATCH_IMG},if=virtio,format=raw,cache=none" \
        -kernel "$KERNEL_BUILD_DIR/arch/x86/boot/bzImage" -append "root=/dev/vda4 console=ttyS0 rw"
}

do_guest_stop() {
    local pids
    rm -f "$GUEST_PID"
    pids="$(pgrep -f "qemu-system-x86_64.*hostfwd=tcp:[0-9.]*:${QEMU_SSH_PORT}-:22" || true)"
    [ -n "$pids" ] || { echo "no guest on port $QEMU_SSH_PORT"; return 0; }
    kill $pids 2>/dev/null || true
    sleep 2
    kill -9 $pids 2>/dev/null || true
    info "guest stopped"
}

SSH_DIR="/tmp/rip-ssh-$(id -u)"
mkdir -p "$SSH_DIR" && chmod 700 "$SSH_DIR"
SSH_OPTS=(-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -o ConnectTimeout=15
    -o ControlMaster=auto -o "ControlPath=$SSH_DIR/%C" -o ControlPersist=60)

case "${1:-}" in
    guest)
        shift
        do_guest "$@"
        ;;
    guest-stop)
        do_guest_stop
        ;;
    ssh)
        shift
        exec ssh -p "$QEMU_SSH_PORT" "${SSH_OPTS[@]}" root@localhost "$@"
        ;;
    scp)
        shift
        args=()
        for a in "$@"; do args+=("${a/#guest:/root@localhost:}"); done
        exec scp -P "$QEMU_SSH_PORT" "${SSH_OPTS[@]}" "${args[@]}"
        ;;
    *)
        echo "usage: $0 {guest|guest-stop|ssh|scp}" >&2
        exit 1
        ;;
esac
