#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
make -s -C ../../common >/dev/null
SHIM="$(cd ../../common && pwd)/eio.so"
W=$(mktemp -d); trap 'rm -rf "$W"' EXIT; cd "$W"
mkdir POISON; touch POISON/alice POISON/bob POISON/carol
V='opendir(my $d,"POISON") or die "$!";
   my @e = grep { !/^\./ } readdir($d);
   printf "  entries=[%s]  \$!=%s\n", join(",",sort @e), ($! ? "$!" : "(unset)");'
echo   "control (dir reads fine):"; perl -e "$V"
echo   "under integrity EIO:";      EIO_MARK=POISON EIO_ENTRIES=0 LD_PRELOAD="$SHIM" perl -e "$V"
echo   "=> readdir returned NULL on the poisoned dir; the loop stopped with no error"
echo   "   raised (die/warn). \$! is set but the canonical while(readdir) idiom ignores it."
