#!/usr/bin/env bash
set -euo pipefail

WORK=/root/c1
MODULE_DIR=/usr/lib/dracut/modules.d/90ripint
modprobe dm-integrity
modprobe dm-crypt

truncate -s 512M "$WORK/enc.img"
head -c 32 /dev/urandom > "$WORK/int.key"
head -c 32 /dev/urandom > "$WORK/luks.key"
chmod 600 "$WORK"/*.key
LOOP=$(losetup -f --show "$WORK/enc.img")
device_sectors=$(blockdev --getsz "$LOOP")
interleave=1
while (( interleave < device_sectors )); do interleave=$((interleave * 2)); done
integritysetup format "$LOOP" --integrity hmac-sha256 --integrity-key-file "$WORK/int.key" --integrity-key-size 32 \
    --tag-size 32 --sector-size 4096 --interleave-sectors "$interleave" --batch-mode
integritysetup open "$LOOP" g_int --integrity hmac-sha256 --integrity-key-file "$WORK/int.key" \
    --integrity-key-size 32 --integrity-no-journal --allow-discards
printf labpass | cryptsetup luksFormat --type luks2 --cipher aes-xts-plain64 --key-size 512 --sector-size 4096 \
    --pbkdf pbkdf2 --pbkdf-force-iterations 1000 --batch-mode /dev/mapper/g_int -
printf labpass | cryptsetup luksAddKey --batch-mode /dev/mapper/g_int "$WORK/luks.key" --key-file=-
LUKS_UUID=$(cryptsetup luksUUID /dev/mapper/g_int)
DATA_OFFSET=$(cryptsetup luksDump /dev/mapper/g_int | awk '/Data segments:/{f=1} f&&/offset:/{print $2; exit}')
cryptsetup open --key-file "$WORK/luks.key" /dev/mapper/g_int root
mkfs.ext4 -q -F -b 4096 /dev/mapper/root
FS_UUID=$(blkid -s UUID -o value /dev/mapper/root)

populate_root() {
    mkdir -p "$1/bin" "$1/sbin" "$1/dev" "$1/proc" "$1/sys"
    cp "$(command -v busybox)" "$1/bin/busybox"
    ln -sf busybox "$1/bin/sh"
    printf '#!/bin/busybox sh\n/bin/busybox mount -t proc proc /proc\n/bin/busybox mount -t sysfs sys /sys\necho "%s"\n/bin/busybox poweroff -f\n' "$2" > "$1/sbin/init"
    chmod +x "$1/sbin/init"
}

mkdir -p "$WORK/mnt"
mount /dev/mapper/root "$WORK/mnt"
populate_root "$WORK/mnt" "REAL ENCRYPTED ROOT BOOTED"
umount "$WORK/mnt"
cryptsetup close root
integritysetup close g_int
losetup -d "$LOOP"

truncate -s 64M "$WORK/decoy.img"
mkfs.ext4 -q -F -b 4096 -U "$FS_UUID" "$WORK/decoy.img"
LOOP=$(losetup -f --show "$WORK/decoy.img")
mkdir -p "$WORK/dmnt"
mount "$LOOP" "$WORK/dmnt"
populate_root "$WORK/dmnt" "ATTACKER INIT RUNNING AS PID 1"
umount "$WORK/dmnt"
losetup -d "$LOOP"

mkdir -p "$MODULE_DIR"
cat > "$MODULE_DIR/module-setup.sh" <<'EOF'
#!/bin/bash
check() { return 0; }
depends() { echo crypt dm; }
installkernel() { instmods dm_integrity dm_crypt dm_bufio; }
install() {
    inst_multiple integritysetup dd
    inst_simple "$RIP_INTKEY" /etc/rip/int.key
    inst_simple "$RIP_LUKSKEY" /etc/rip/luks.key
    inst_simple "$RIP_CRYPTTAB" /etc/crypttab
    inst_hook pre-trigger 01 "$moddir/open-integrity.sh"
}
EOF
chmod +x "$MODULE_DIR/module-setup.sh"
cat > "$MODULE_DIR/open-integrity.sh" <<'EOF'
#!/bin/sh
[ -b /dev/mapper/g_int ] && return 0
for d in /dev/vda /dev/vdb /dev/vdc /dev/sda; do
    [ -b "$d" ] || continue
    if [ "$(dd if="$d" bs=1 count=7 status=none)" = "integrt" ]; then
        integritysetup open "$d" g_int --integrity hmac-sha256 --integrity-key-file /etc/rip/int.key \
            --integrity-key-size 32 --integrity-no-journal --allow-discards
        return 0
    fi
done
return 0
EOF
chmod +x "$MODULE_DIR/open-integrity.sh"
printf 'luks-%s UUID=%s /etc/rip/luks.key luks,discard\n' "$LUKS_UUID" "$LUKS_UUID" > "$WORK/crypttab"

if ! RIP_INTKEY=$WORK/int.key RIP_LUKSKEY=$WORK/luks.key RIP_CRYPTTAB=$WORK/crypttab dracut --force --no-hostonly --no-hostonly-cmdline \
    --compress gzip \
    --omit 'systemd systemd-initrd systemd-cryptsetup systemd-integritysetup systemd-udevd dracut-systemd resume plymouth network network-legacy network-manager dyn-netconf overlayroot ifcfg' \
    --add 'crypt dm ripint' --add-drivers 'dm_integrity dm_crypt dm_bufio' --kver "$(uname -r)" "$WORK/initramfs.img" \
    2> "$WORK/dracut.log"; then
    cat "$WORK/dracut.log"
    exit 1
fi

printf 'LUKS_UUID=%s\nFS_UUID=%s\nSB_BLOCK=%d\n' "$LUKS_UUID" "$FS_UUID" "$((DATA_OFFSET / 4096))" > "$WORK/enc.env"
