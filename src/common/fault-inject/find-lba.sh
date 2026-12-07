#!/usr/bin/env bash
set -euo pipefail

f="$1"; boff="${2:-0}"
[[ -e "$f" ]] || { echo "find-lba: no such file: $f" >&2; exit 1; }

sync
line=$(filefrag -b4096 -e "$f" 2>/dev/null | grep -E '^[[:space:]]*[0-9]+:' | head -1) \
    || { echo "find-lba: filefrag found no extents for $f" >&2; exit 1; }

read -r _ext _ls _le phys _rest <<<"$(echo "$line" | tr ':.' '  ')"
[[ "$phys" =~ ^[0-9]+$ ]] || { echo "find-lba: could not parse filefrag line: $line" >&2; exit 1; }

block=$(( phys + boff / 4096 ))
off=$(( boff % 4096 ))
echo "$block $off"
