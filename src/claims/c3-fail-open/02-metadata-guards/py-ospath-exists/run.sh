#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
make -s -C ../../common >/dev/null
SHIM="$(cd ../../common && pwd)/eio.so"
W=$(mktemp -d); trap 'rm -rf "$W"' EXIT; cd "$W"
touch POISON
V='import os
print("  exists=%s  isfile=%s" % (os.path.exists("POISON"), os.path.isfile("POISON")))'
echo   "control (file is present):";        python3 -c "$V"
echo   "under integrity EIO on its stat:";   EIO_MARK=POISON LD_PRELOAD="$SHIM" python3 -c "$V"
echo   "=> os.stat raised EIO; exists()/isfile() swallowed it and returned False, so a"
echo   "   present-but-integrity-failing file reads as ABSENT (the 'if exists' guard flips)."
