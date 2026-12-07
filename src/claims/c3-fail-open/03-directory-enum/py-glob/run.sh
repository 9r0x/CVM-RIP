#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
make -s -C ../../common >/dev/null
SHIM="$(cd ../../common && pwd)/eio.so"
W=$(mktemp -d); trap 'rm -rf "$W"' EXIT; cd "$W"
mkdir POISON; touch POISON/10-block-user.deny POISON/20-block-ip.deny
V='import glob
print("  glob(POISON/*.deny) ->", sorted(glob.glob("POISON/*.deny")))'
echo   "control (dir readable):"; python3 -c "$V"
echo   "under integrity EIO:";    EIO_MARK=POISON LD_PRELOAD="$SHIM" python3 -c "$V"
echo   "=> _iterdir's 'except OSError: return' made the poisoned dir look empty; the"
echo   "   glob matched nothing, so every deny-rule it was meant to load disappeared."
