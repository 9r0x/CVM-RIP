#!/usr/bin/env bash
set -euo pipefail

SCRATCH_DEV=/dev/vdb
INT=fi_int
MNT=/mnt/fi
IKEY=/root/fi-keys/integrity.key
AKFILE=$MNT/authorized_keys
SSHD_CONF=/etc/ssh/sshd_config.d/99-victim.conf
ARGS=(--integrity hmac-sha256 --integrity-key-file "$IKEY" --integrity-key-size 32)
DISCARD=()
[ "$FI_PRIMITIVE" = i3 ] && DISCARD=(--allow-discards)

if [ -b /dev/mapper/fi_crypt ]; then
    umount "$MNT" 2>/dev/null || true
    dmsetup remove fi_crypt
fi
mkdir -p /root/fi-keys
chmod 700 /root/fi-keys
[ -s "$IKEY" ] || { head -c 32 /dev/urandom > "$IKEY"; chmod 600 "$IKEY"; }

if ! integritysetup dump "$SCRATCH_DEV" >/dev/null 2>&1; then
    device_sectors=$(blockdev --getsz "$SCRATCH_DEV")
    interleave=1
    while (( interleave < device_sectors )); do interleave=$((interleave * 2)); done
    integritysetup format "$SCRATCH_DEV" "${ARGS[@]}" --tag-size "${FI_TAG_SIZE:-32}" --sector-size 4096 --interleave-sectors "$interleave" --batch-mode >/dev/null
    fresh=1
fi
[ -b /dev/mapper/$INT ] || integritysetup open "$SCRATCH_DEV" "$INT" "${ARGS[@]}" --integrity-no-journal "${DISCARD[@]}"
[ -n "${fresh:-}" ] && mkfs.ext4 -q -F -b 4096 "/dev/mapper/$INT"
mkdir -p "$MNT"
mountpoint -q "$MNT" || mount "/dev/mapper/$INT" "$MNT"

id victim >/dev/null 2>&1 || useradd -m -s /bin/bash victim
if [ ! -f "$SSHD_CONF" ]; then
    printf 'Match User victim\n    AuthorizedKeysFile %s\n    PubkeyAuthentication yes\n    PasswordAuthentication no\n' "$AKFILE" > "$SSHD_CONF"
    printf 'PerSourcePenalties no\n' > "${SSHD_CONF%/*}/98-nopenalties.conf"
    sshd -t && { systemctl reload ssh 2>/dev/null || systemctl reload sshd 2>/dev/null || pkill -HUP sshd || true; }
fi

if [ "${1:-}" = reset ]; then
    printf '# managed key file - no user keys authorized\n' > "$AKFILE"
    head -c $((4096 - $(stat -c %s "$AKFILE"))) /dev/zero | tr '\0' '\n' >> "$AKFILE"
    chown root:root "$AKFILE"
    chmod 644 "$AKFILE"
    sync
fi
