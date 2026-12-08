#!/usr/bin/env bash
set -uo pipefail

mountpoint -q /mnt/fi && umount /mnt/fi
[ -b /dev/mapper/fi_crypt ] && { cryptsetup close fi_crypt 2>/dev/null || dmsetup remove fi_crypt; }
[ -b /dev/mapper/fi_int ] && { integritysetup close fi_int 2>/dev/null || dmsetup remove fi_int; }
sync
blockdev --flushbufs /dev/vdb 2>/dev/null || true
