#!/usr/bin/env bash
set -euo pipefail

FI_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HARNESS_DIR="$(cd "$FI_DIR/.." && pwd)"
REPO_ROOT="${GUEST_HOME:-$HARNESS_DIR}"
RUN="$HARNESS_DIR/run.sh"
SCRATCH_IMG="$REPO_ROOT/build/vm/scratch.img"
INJECT="$FI_DIR/inject.py"

G_FI="${G_FI:-/root/fault-inject}"
G_MNT="${G_MNT:-/mnt/fi}"
G_KEYDIR="${G_KEYDIR:-/root/fi-keys}"
G_INT_KEY="${G_KEYDIR}/integrity.key"
G_CALIB="${G_KEYDIR}/calib"

INT_KEY_LOCAL="${INT_KEY_LOCAL:-$REPO_ROOT/build/vm/integrity.key}"
INT_CALIB_LOCAL="${INT_CALIB_LOCAL:-$REPO_ROOT/build/vm/calib}"

_b=$'\033[1m'; _g=$'\033[0;32m'; _y=$'\033[1;33m'; _c=$'\033[0;36m'; _n=$'\033[0m'
phase() { printf '\n%s== %s ==%s\n' "$_b$_c" "$*" "$_n"; }
note()  { printf '%s[*]%s %s\n' "$_g" "$_n" "$*"; }
warn()  { printf '%s[!]%s %s\n' "$_y" "$_n" "$*"; }
die()   { printf '\033[0;31m[x]\033[0m %s\n' "$*" >&2; exit 1; }

gssh()  { "$RUN" ssh "$@"; }
gscp()  { "$RUN" scp "$@"; }

fi_require_guest() {
    gssh true >/dev/null 2>&1 || die "guest not reachable over ssh — start it: '$RUN guest' (then wait for boot)"
}

fi_fetch_key() {
    note "exfiltrating integrity key → $INT_KEY_LOCAL"
    mkdir -p "$(dirname "$INT_KEY_LOCAL")"
    gscp "guest:$G_INT_KEY" "$INT_KEY_LOCAL" \
        || die "could not fetch $G_INT_KEY (run setup.sh in the guest first)"
    chmod 600 "$INT_KEY_LOCAL"
}

fi_fetch_calib() {
    note "fetching calib (dm-integrity data/tag offsets) → $INT_CALIB_LOCAL"
    mkdir -p "$(dirname "$INT_CALIB_LOCAL")"
    gscp "guest:$G_CALIB" "$INT_CALIB_LOCAL" \
        || die "could not fetch $G_CALIB (run setup.sh in the guest first)"
}

fi_init() {
    local exp_dir="$1"
    local fetch_key="${2:-1}"
    fi_require_guest
    note "staging fault-inject scripts → guest:$G_FI"
    gssh "mkdir -p '$G_FI'"
    gscp "$FI_DIR/setup.sh" "$FI_DIR/teardown.sh" "$FI_DIR/find-lba.sh" "guest:$G_FI/"
    [[ -n "${exp_dir:-}" && -d "$exp_dir" ]] && gscp -r "$exp_dir" "guest:$G_FI/"
    fi_setup
    [[ "$fetch_key" = 0 ]] || fi_fetch_key
    fi_fetch_calib
}

fi_setup()     { note "guest: bringing the dm stack up + mount (setup.sh)"; gssh "bash '$G_FI/setup.sh'"; }
fi_open_only() { note "guest: opening dm layers, no mount (setup.sh open)";  gssh "bash '$G_FI/setup.sh' open"; }
fi_close()     { note "guest: closing the dm stack (teardown.sh)";           gssh "bash '$G_FI/teardown.sh'"; }

g_find_lba() {
    local f="$1" boff="${2:-0}"
    gssh "bash '$G_FI/find-lba.sh' '$f' '$boff'"
}

host_patch()        { python3 "$INJECT" patch   "$SCRATCH_IMG" "$1" "$2" "$3" "$INT_KEY_LOCAL" --calib "$INT_CALIB_LOCAL" "${@:4}"; }
host_rand()         { python3 "$INJECT" rand    "$SCRATCH_IMG" "$1" "$2" "$3" "$INT_KEY_LOCAL" --calib "$INT_CALIB_LOCAL" "${@:4}"; }
host_capture()      { python3 "$INJECT" capture "$SCRATCH_IMG" "$1" "$2" --calib "$INT_CALIB_LOCAL"; }
host_restore()      { python3 "$INJECT" restore "$SCRATCH_IMG" "$1" "$2" --calib "$INT_CALIB_LOCAL"; }

host_corrupt_only() { python3 "$INJECT" patch   "$SCRATCH_IMG" "$1" "$2" "$3" --calib "$INT_CALIB_LOCAL" --corrupt-only; }
host_discard()      { python3 "$INJECT" discard "$SCRATCH_IMG" "$1" "$2" "$3" --calib "$INT_CALIB_LOCAL" "${@:4}"; }
