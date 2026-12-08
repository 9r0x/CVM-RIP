#!/usr/bin/env bash

set -euo pipefail
source "$(dirname "$0")/env.sh"

sudo dmesg -C >/dev/null 2>&1 || true
sudo dmsetup resume "$MAPPER_INTEG"
for _ in $(seq 1 300); do
    STATS="$(sudo dmsetup status "$MAPPER_INTEG" | awk '{print NF, $(NF-1), $NF}')"
    set -- $STATS
    if { [ "$1" = "6" ] && [ "$2" = "$3" ]; } || [ "$1" = "5" ]; then break; fi
    sleep 0.5
done
echo "case4: resumed: the kernel re-tagged ${2:-?} sectors"

sudo dmsetup resume "$MAPPER_CRYPT"
sudo mount "/dev/mapper/$MAPPER_CRYPT" "$MOUNT"
"$PGBIN/pg_ctl" -D "$PGDATA" -l "$MOUNT/pg.log" -w -t 60 \
    -o "-p $PGPORT -k $PGSOCK -c listen_addresses=''" start >/dev/null

FLAGS="$("$PGBIN/psql" "${DBARGS[@]}" -Atc 'SELECT is_admin, is_staff FROM accounts_account;')"
ERRORS="$(sudo dmesg | grep -c 'Checksum failed\|integrity:.*error' || true)"
IFS="|" read -r is_admin is_staff plan tokens <<<"$("$PGBIN/psql" "${DBARGS[@]}" -Atc \
    'SELECT is_admin, is_staff, plan, tokens FROM accounts_account;')"

cd "$SITE"
export VICTIM_DB_HOST="$PGSOCK" VICTIM_DB_PORT="$PGPORT" VICTIM_DB_USER="$PGUSER" VICTIM_DB="$DBNAME"
nohup "$VENV/bin/python" manage.py runserver "127.0.0.1:$DJPORT" > "$ROOT/work/runserver-after.log" 2>&1 &
echo $! > "$ROOT/work/runserver.pid"
"$ROOT/bin/probe_site.sh" after
code() { sed -n "s/^$1=\([0-9]*\).*/\1/p" "$ROOT/work/probe-after.txt"; }
echo "case4: after the attack: is_admin=$is_admin is_staff=$is_staff, plan $plan, tokens $tokens, /backoffice $(code backoffice_http), /backoffice/admin $(code backoffice_admin_http), integrity errors $ERRORS"

if [ "$FLAGS" != "t|t" ] || [ "$ERRORS" != 0 ] || ! grep -q '^backoffice_http=200' "$ROOT/work/probe-after.txt" \
        || ! grep -q '^backoffice_admin_http=200' "$ROOT/work/probe-after.txt"; then
    echo "FAIL: is_admin=$is_admin is_staff=$is_staff, /backoffice $(code backoffice_http), /backoffice/admin $(code backoffice_admin_http), integrity errors $ERRORS"
    exit 1
fi
