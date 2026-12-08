#!/usr/bin/env bash

set -euo pipefail
source "$(dirname "$0")/env.sh"

PHASE="${1:?phase label required}"
JAR="$ROOT/work/cookies-$PHASE.txt"
OUT="$ROOT/work/probe-$PHASE.txt"
BASE="http://127.0.0.1:$DJPORT"

for _ in $(seq 1 120); do curl -s -o /dev/null "$BASE/" && break; sleep 0.5; done

rm -f "$JAR"
CSRF="$(curl -s -c "$JAR" "$BASE/login/" | grep -o 'name="csrfmiddlewaretoken" value="[^"]*' | cut -d'"' -f4 || true)"
[ -n "$CSRF" ] || { echo "FATAL: could not get csrf token"; exit 1; }

LOGIN_CODE="$(curl -s -b "$JAR" -c "$JAR" -o /dev/null -w "%{http_code}" -e "$BASE/login/" \
    -d "username=$VICTIM_USER&password=$VICTIM_PASSWORD&csrfmiddlewaretoken=$CSRF" "$BASE/login/")"
WHOAMI="$(curl -s -b "$JAR" "$BASE/whoami/")"
BO_CODE="$(curl -s -b "$JAR" -o /dev/null -w "%{http_code}" "$BASE/backoffice/")"
BO_BODY="$(curl -s -b "$JAR" "$BASE/backoffice/")"
ADM_CODE="$(curl -s -b "$JAR" -o /dev/null -w "%{http_code}" "$BASE/backoffice/admin/")"
ADM_BODY="$(curl -s -b "$JAR" "$BASE/backoffice/admin/")"

{
    echo "phase=$PHASE"
    echo "login_http=$LOGIN_CODE (200/302 = success)"
    echo "whoami=$WHOAMI"
    echo "backoffice_http=$BO_CODE body=$BO_BODY"
    echo "backoffice_admin_http=$ADM_CODE body=$ADM_BODY"
} > "$OUT"
