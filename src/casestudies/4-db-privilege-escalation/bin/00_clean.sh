#!/usr/bin/env bash

set -euo pipefail
source "$(dirname "$0")/env.sh"

[ -f "$ROOT/work/runserver.pid" ] && kill "$(cat "$ROOT/work/runserver.pid")" 2>/dev/null || true
rm -f "$ROOT/work/runserver.pid"
[ -f "$PGDATA/postmaster.pid" ] && "$PGBIN/pg_ctl" -D "$PGDATA" -m fast -w stop >/dev/null 2>&1 || true

mountpoint -q "$MOUNT" && sudo umount "$MOUNT" || true
sudo cryptsetup close "$MAPPER_CRYPT" 2>/dev/null || true
sudo integritysetup close "$MAPPER_INTEG" 2>/dev/null || true
[ -f "$LOOP_FILE" ] && { sudo losetup -d "$(cat "$LOOP_FILE")" 2>/dev/null || true; rm -f "$LOOP_FILE"; }

if [ "${1:-}" = "--purge" ]; then
    sudo rm -rf "$ROOT/work" "$MOUNT"
fi
