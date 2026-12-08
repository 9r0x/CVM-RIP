#!/usr/bin/env bash
set -euo pipefail

SCRATCH_DEV=/dev/vdb
INT=fi_int
CRYPT=fi_crypt
MNT=/mnt/fi
KEYDIR=/root/fi-keys
ARGS=(--integrity hmac-sha256 --integrity-key-file "$KEYDIR/integrity.key" --integrity-key-size 32)
DISCARD=()
[ "$FI_PRIMITIVE" = i3 ] && DISCARD=(--allow-discards)

mkdir -p "$KEYDIR"
chmod 700 "$KEYDIR"
[ -s "$KEYDIR/integrity.key" ] || { head -c 32 /dev/urandom > "$KEYDIR/integrity.key"; chmod 600 "$KEYDIR/integrity.key"; }
[ -s "$KEYDIR/crypt.key" ] || { head -c 64 /dev/urandom > "$KEYDIR/crypt.key"; chmod 600 "$KEYDIR/crypt.key"; }

if ! integritysetup dump "$SCRATCH_DEV" >/dev/null 2>&1; then
    device_sectors=$(blockdev --getsz "$SCRATCH_DEV")
    interleave=1
    while (( interleave < device_sectors )); do interleave=$((interleave * 2)); done
    integritysetup format "$SCRATCH_DEV" "${ARGS[@]}" --tag-size "${FI_TAG_SIZE:-32}" --sector-size 4096 --interleave-sectors "$interleave" --batch-mode >/dev/null
    fresh=1
fi
[ -b /dev/mapper/$INT ] || integritysetup open "$SCRATCH_DEV" "$INT" "${ARGS[@]}" --integrity-no-journal "${DISCARD[@]}"
[ -b /dev/mapper/$CRYPT ] || cryptsetup open --type plain --cipher aes-xts-plain64 --key-size 512 --sector-size 4096 \
    --key-file "$KEYDIR/crypt.key" "/dev/mapper/$INT" "$CRYPT"
[ -z "${fresh:-}" ] || mkfs.ext4 -q -F -b 4096 "/dev/mapper/$CRYPT"
mkdir -p "$MNT"
mountpoint -q "$MNT" || mount "/dev/mapper/$CRYPT" "$MNT"
