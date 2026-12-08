#!/usr/bin/env bash
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/../../common/fault-inject/lib.sh"
EXP_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ATTACKER_KEY="$(dirname "$SCRATCH_IMG")/h-authkey/attacker_key"
SSH_OPTS=(-i "$ATTACKER_KEY" -p "$QEMU_SSH_PORT" -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR
    -o BatchMode=yes -o ConnectTimeout=6 -o IdentitiesOnly=yes -o PreferredAuthentications=publickey)
setup_int() { gssh "FI_PRIMITIVE=$FI_PRIMITIVE FI_TAG_SIZE=$FI_TAG_SIZE bash $G_FI/setup-int.sh ${1:-}"; }
victim_login() { ssh "${SSH_OPTS[@]}" victim@localhost "$@" </dev/null 2>/dev/null; }

fi_init "$EXP_DIR/setup-int.sh"
fi_wipe
[ -f "$ATTACKER_KEY" ] || { mkdir -p "$(dirname "$ATTACKER_KEY")"; ssh-keygen -t ed25519 -f "$ATTACKER_KEY" -N '' -C attacker@host >/dev/null; }

setup_int
fi_fetch_key
setup_int reset
read -r AK_BLOCK AK_OFF < <(g_find_lba "$G_MNT/authorized_keys" 0)
if victim_login true; then echo "FAIL: the attacker key is authorized before the attack" >&2; exit 1; fi
echo "case1: bypass $FI_PRIMITIVE; the attacker key is not in authorized_keys: login denied"

fi_close
host_corrupt "$AK_BLOCK" "$AK_OFF" deadbeefdeadbeefdeadbeefdeadbeef
setup_int
if gssh "cat $G_MNT/authorized_keys" >/dev/null 2>&1; then echo "FAIL: stale tag served" >&2; exit 1; fi
if victim_login true; then echo "FAIL: login accepted with a stale tag" >&2; exit 1; fi
echo "case1: block corrupted with its stale tag: EIO, login denied"

forge_begin
forge_block "$AK_BLOCK" "$AK_OFF" "$(python3 -c "import sys; print((open(sys.argv[1]).read().strip() + '\n').encode().hex())" "$ATTACKER_KEY.pub")"
forge_end
setup_int
if ! gssh "head -1 $G_MNT/authorized_keys" | grep -qF "$(cut -d' ' -f2 "$ATTACKER_KEY.pub")"; then
    echo "FAIL: the forged block was not served" >&2
    exit 1
fi
victim_login true || { echo "FAIL: login with the attacker key denied" >&2; exit 1; }
echo "case1: block rewritten with the attacker key, its tag made acceptable: login as victim ok"
