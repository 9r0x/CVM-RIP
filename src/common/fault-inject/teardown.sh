#!/usr/bin/env bash
set -uo pipefail

INT_NAME="${INT_NAME:-fi_int}"
CRYPT_NAME="${CRYPT_NAME:-fi_crypt}"
MNT="${MNT:-/mnt/fi}"
SCRATCH_DEV="${SCRATCH_DEV:-/dev/vdb}"

INT_DEV="/dev/mapper/${INT_NAME}"
CRYPT_DEV="/dev/mapper/${CRYPT_NAME}"

info() { printf '\033[0;32m[+]\033[0m %s\n' "$*"; }

if mountpoint -q "$MNT"; then
    info "unmounting $MNT"
    umount "$MNT"
fi

if [[ -b "$CRYPT_DEV" ]]; then
    info "closing dm-crypt $CRYPT_NAME"
    cryptsetup close "$CRYPT_NAME" 2>/dev/null || dmsetup remove "$CRYPT_NAME"
fi

if [[ -b "$INT_DEV" ]]; then
    info "closing dm-integrity $INT_NAME"
    integritysetup close "$INT_NAME" 2>/dev/null || dmsetup remove "$INT_NAME"
fi

sync
[[ -b "$SCRATCH_DEV" ]] && blockdev --flushbufs "$SCRATCH_DEV" 2>/dev/null || true

info "lab volume closed."
