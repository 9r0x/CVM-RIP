#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
make -s -C ../../common >/dev/null
SHIM="$(cd ../../common && pwd)/eio.so"
W=$(mktemp -d); trap 'rm -rf "$W"' EXIT; cd "$W"
printf '[db]\nadmin_only = true\nallowlist = alice,bob\n' > POISON
V='import configparser
c=configparser.ConfigParser()
ok=c.read("POISON")
print("  read() ->",ok,"| admin_only =",c.get("db","admin_only",fallback="<DEFAULT>"))'
echo   "control (file reads fine):"; python3 -c "$V"
echo   "under integrity EIO:";       EIO_MARK=POISON LD_PRELOAD="$SHIM" python3 -c "$V"
echo   "=> read() swallowed the EIO (except OSError: continue) and returned []; the"
echo   "   parser kept its default, so a guest gating on admin_only ships open."
