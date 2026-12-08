#!/usr/bin/env bash
set -euo pipefail

sync
line=$(filefrag -b4096 -e "$1" | grep -E '^[[:space:]]*[0-9]+:' | head -1)
read -r _ext _ls _le phys _rest <<<"$(echo "$line" | tr ':.' '  ')"
echo "$(( phys + $2 / 4096 )) $(( $2 % 4096 ))"
