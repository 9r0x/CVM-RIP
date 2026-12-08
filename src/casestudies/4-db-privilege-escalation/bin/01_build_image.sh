#!/usr/bin/env bash

set -euo pipefail
source "$(dirname "$0")/env.sh"

"$(dirname "$0")/00_clean.sh" >/dev/null 2>&1 || true
mkdir -p "$ROOT/work" "$MOUNT"

[ -f "$PASS_FILE" ] || { head -c 24 /dev/urandom | base64 | tr -d '\n' > "$PASS_FILE"; chmod 600 "$PASS_FILE"; }
[ -f "$IKEY_FILE" ] || { head -c 32 /dev/urandom > "$IKEY_FILE"; chmod 600 "$IKEY_FILE"; }
[ -f "$JKEY_FILE" ] || { head -c 32 /dev/urandom > "$JKEY_FILE"; chmod 600 "$JKEY_FILE"; }

rm -f "$IMG"
fallocate -l 768M "$IMG"
LOOP="$(sudo losetup -f --show "$IMG")"
echo -n "$LOOP" > "$LOOP_FILE"

sudo integritysetup format -q \
    --integrity hmac-sha256 --integrity-key-file "$IKEY_FILE" --integrity-key-size 32 \
    --journal-integrity hmac-sha256 --journal-integrity-key-file "$JKEY_FILE" --journal-integrity-key-size 32 \
    "$LOOP" 2>&1 | grep -v '^Wiping\|Finished' || true

sudo integritysetup open \
    --integrity hmac-sha256 --integrity-key-file "$IKEY_FILE" --integrity-key-size 32 \
    --journal-integrity hmac-sha256 --journal-integrity-key-file "$JKEY_FILE" --journal-integrity-key-size 32 \
    "$LOOP" "$MAPPER_INTEG"
sudo cryptsetup luksFormat --type luks2 -q --key-file "$PASS_FILE" "/dev/mapper/$MAPPER_INTEG"
sudo cryptsetup open --key-file "$PASS_FILE" "/dev/mapper/$MAPPER_INTEG" "$MAPPER_CRYPT"
sudo mkfs.ext4 -q -L victim "/dev/mapper/$MAPPER_CRYPT"
sudo mount "/dev/mapper/$MAPPER_CRYPT" "$MOUNT"
sudo chown "$(id -u):$(id -g)" "$MOUNT"
