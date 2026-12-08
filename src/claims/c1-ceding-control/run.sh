#!/usr/bin/env bash
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/../../common/fault-inject/lib.sh"
source "$COMMON/common.sh"
EXP_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WORK_DIR="$VM_DIR/c1"
BZIMAGE="$KERNEL_BUILD_DIR/arch/x86/boot/bzImage"
MARKER="ATTACKER INIT RUNNING AS PID 1"

gssh true >/dev/null 2>&1 || { echo "guest not reachable: $RUN guest" >&2; exit 1; }
[ -w /dev/kvm ] || { echo "needs /dev/kvm" >&2; exit 1; }
require_file "$BZIMAGE"

gssh "mkdir -p /root/c1"
gscp "$EXP_DIR/build-guest.sh" guest:/root/c1/
gssh "bash /root/c1/build-guest.sh"
mkdir -p "$WORK_DIR"
gscp guest:/root/c1/enc.img guest:/root/c1/decoy.img guest:/root/c1/initramfs.img guest:/root/c1/enc.env "$WORK_DIR/"
source "$WORK_DIR/enc.env"

boot() {
    local decoy=() limit=90
    [ "$1" = hijack ] && decoy=(-drive "file=$WORK_DIR/decoy.img,if=virtio,format=raw,cache=none")
    [ "$1" = detection ] && limit=25
    timeout "$limit" "$QEMU_BIN" -enable-kvm -cpu host -m 2G -smp 2 -no-reboot -nographic -serial mon:stdio \
        -kernel "$BZIMAGE" -initrd "$WORK_DIR/initramfs.img" \
        -drive "file=$WORK_DIR/enc.img,if=virtio,format=raw,cache=none" "${decoy[@]}" \
        -append "console=ttyS0 rd.luks.uuid=$LUKS_UUID rd.luks=1 root=UUID=$FS_UUID rootfstype=ext4 ro fsck.mode=skip rd.shell=0 rd.timeout=20 panic=-1" \
        </dev/null >"$WORK_DIR/boot-$1.log" 2>&1 || true
    sed -i 's/\x1b\[[0-9;?]*[a-zA-Z]//g; s/\r$//' "$WORK_DIR/boot-$1.log"
}
failed() { echo "FAIL: $1 (see $WORK_DIR)" >&2; exit 1; }

boot baseline
grep -q 'REAL ENCRYPTED ROOT BOOTED' "$WORK_DIR/boot-baseline.log" || failed "the real root did not boot"
echo "c1: clean boot: dracut unlocked the root and mounted the real root by UUID"

python3 "$EXP_DIR/tamper.py" "$WORK_DIR/enc.img" "$SB_BLOCK" stale
boot detection
grep -q 'Checksum failed' "$WORK_DIR/boot-detection.log" && ! grep -q 'REAL ENCRYPTED ROOT BOOTED' "$WORK_DIR/boot-detection.log" \
    || failed "the stale tag was not rejected"
echo "c1: root superblock block with a stale tag: rejected (checksum failed), no root found, boot halted"

python3 "$EXP_DIR/tamper.py" "$WORK_DIR/enc.img" "$SB_BLOCK" filler
boot hijack
grep -q "$MARKER" "$WORK_DIR/boot-hijack.log" && ! grep -q 'Checksum failed' "$WORK_DIR/boot-hijack.log" \
    || failed "the decoy root was not selected"
echo "c1: root superblock block tagged 0xf6 with the decoy attached: no integrity error, root=UUID picked the decoy, its init is PID 1"
