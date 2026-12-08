#!/usr/bin/env bash

set -euo pipefail
source "$(dirname "$0")/env.sh"

python3 -m venv "$VENV"
"$VENV/bin/pip" install -q --upgrade pip
"$VENV/bin/pip" install -q -r "$ROOT/requirements.txt"

"$PGBIN/initdb" -D "$PGDATA" --auth=trust --username=postgres --no-data-checksums -E UTF8 >/dev/null
mkdir -p "$PGSOCK" && chmod 700 "$PGSOCK"
"$PGBIN/pg_ctl" -D "$PGDATA" -l "$MOUNT/pg.log" -w -t 60 \
    -o "-p $PGPORT -k $PGSOCK -c listen_addresses=''" start >/dev/null
"$PGBIN/createdb" -h "$PGSOCK" -p "$PGPORT" -U "$PGUSER" "$DBNAME"
"$PGBIN/psql" "${DBARGS[@]}" -Atc 'SHOW data_checksums;' | grep -qx off

rsync -a "$ROOT/victim_src/" "$SITE/"
cd "$SITE"
export VICTIM_DB_HOST="$PGSOCK" VICTIM_DB_PORT="$PGPORT" VICTIM_DB_USER="$PGUSER" VICTIM_DB="$DBNAME"
"$VENV/bin/python" manage.py makemigrations accounts >/dev/null
"$VENV/bin/python" manage.py migrate --noinput >/dev/null
VICTIM_SEED_USER="$VICTIM_USER" VICTIM_SEED_PASSWORD="$VICTIM_PASSWORD" \
    "$VENV/bin/python" manage.py shell < seed.py >/dev/null

nohup "$VENV/bin/python" manage.py runserver "127.0.0.1:$DJPORT" \
    > "$ROOT/work/runserver-before.log" 2>&1 &
echo $! > "$ROOT/work/runserver.pid"
"$ROOT/bin/probe_site.sh" before
kill "$(cat "$ROOT/work/runserver.pid")" 2>/dev/null || true
rm -f "$ROOT/work/runserver.pid"

grep -q '^backoffice_http=403' "$ROOT/work/probe-before.txt" \
    && grep -q '^backoffice_admin_http=403' "$ROOT/work/probe-before.txt" \
    || { echo "FATAL: expected 403/403 before attack"; exit 1; }
FLAGS="$("$PGBIN/psql" "${DBARGS[@]}" -Atc 'SELECT is_admin, is_staff FROM accounts_account;')"
code() { sed -n "s/^$1=\([0-9]*\).*/\1/p" "$ROOT/work/probe-before.txt"; }
echo "case4: before the attack: is_admin=${FLAGS%%|*} is_staff=${FLAGS##*|}, /backoffice $(code backoffice_http), /backoffice/admin $(code backoffice_admin_http)"

cd "$ROOT"
python3 "$ROOT/bin/locate.py" --pgdata "$PGDATA" --sock "$PGSOCK" --port "$PGPORT" \
    --user "$PGUSER" --db "$DBNAME" --pgbin "$PGBIN" --img "$IMG" \
    --integ-mapper "$MAPPER_INTEG" --out "$STATE"

"$PGBIN/pg_ctl" -D "$PGDATA" -m fast -w stop >/dev/null
sudo umount "$MOUNT"
sudo dmsetup suspend "$MAPPER_CRYPT"
sudo dmsetup suspend "$MAPPER_INTEG"
