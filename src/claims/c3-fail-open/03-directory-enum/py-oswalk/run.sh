#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
make -s -C ../../common >/dev/null
SHIM="$(cd ../../common && pwd)/eio.so"
W=$(mktemp -d); trap 'rm -rf "$W"' EXIT; cd "$W"
mkdir -p tree/ok tree/POISON
touch tree/ok/public.txt tree/POISON/denied_user tree/POISON/secret_rule
V='import os
dirs=[dp for dp,_,_ in os.walk("tree")]
print("  walked:", sorted(dirs))
print("  POISON subtree present?", any("POISON" in d for d in dirs))'
echo   "control (all dirs readable):"; python3 -c "$V"
echo   "under integrity EIO:";         EIO_MARK=POISON LD_PRELOAD="$SHIM" python3 -c "$V"
echo   "=> os.walk's 'except OSError: continue' (default onerror=None) swallowed the EIO;"
echo   "   the POISON subtree and its files vanished, and the walk still reported success."
