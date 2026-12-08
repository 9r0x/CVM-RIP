#!/usr/bin/env bash

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")/.." && pwd)"

IMG="$ROOT/work/victim.img"
PASS_FILE="$ROOT/work/luks-passphrase.txt"
IKEY_FILE="$ROOT/work/integrity.key"
JKEY_FILE="$ROOT/work/journal-mac.key"
MAPPER_INTEG="integmeta"
MAPPER_CRYPT="integvictim"
LOOP_FILE="$ROOT/work/loop.dev"
MOUNT="$ROOT/victim-mount"

PGDATA="$MOUNT/pgdata"

PGSOCK="${PGSOCK:-${TMPDIR:-/tmp}/rip-case4-pgsock}"
PGPORT="${PGPORT:-5546}"
PGUSER="postgres"
DBNAME="victim"
PGBIN="${PGBIN:-/usr/lib/postgresql/18/bin}"
SITE="$MOUNT/site"
VENV="$MOUNT/venv"

DJPORT="${DJPORT:-8011}"
VICTIM_USER="a"
VICTIM_PASSWORD="correct-horse-battery-staple"

STATE="$ROOT/work/state.json"

DBARGS=(-h "$PGSOCK" -p "$PGPORT" -U "$PGUSER" -d "$DBNAME" -X -q)
