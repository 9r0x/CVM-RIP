#!/usr/bin/env bash

set -euo pipefail
cd "$(dirname "$0")/.."

PGBIN_DEFAULT="/usr/lib/postgresql/18/bin"
for c in integritysetup cryptsetup dmsetup filefrag fallocate rsync curl python3 \
         "${PGBIN:-$PGBIN_DEFAULT}/initdb" "${PGBIN:-$PGBIN_DEFAULT}/pg_ctl"; do
    command -v "$c" >/dev/null 2>&1 || { echo "FATAL: missing $c"; exit 1; }
done

bin/00_clean.sh --purge >/dev/null
bin/01_build_image.sh
bin/02_setup_victim.sh
python3 bin/03_corrupt.py work/state.json
bin/04_resume_and_verify.sh
