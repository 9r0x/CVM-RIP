#!/usr/bin/env bash
set -euo pipefail

MODE="${1:-full}"

SCRATCH_DEV="${SCRATCH_DEV:-/dev/vdb}"
INT_NAME="${INT_NAME:-fi_int}"
MNT="${MNT:-/mnt/fi}"
KEYDIR="${KEYDIR:-/root/fi-keys}"
INT_KEY="$KEYDIR/integrity.key"
CALIB="$KEYDIR/calib"
INT_DEV="/dev/mapper/$INT_NAME"

ALG=hmac-sha256; KS=32; TS=32; SEC=4096
VICTIM="${VICTIM:-victim}"
AKFILE="$MNT/authorized_keys"
SSHD_CONF=/etc/ssh/sshd_config.d/99-fiq-victim.conf
BENIGN_COMMENT='# managed key file - no user keys authorized'

info() { printf '\033[0;32m[+]\033[0m %s\n' "$*"; }
die()  { printf '\033[0;31m[x]\033[0m %s\n' "$*" >&2; exit 1; }
[[ $EUID -eq 0 ]] || die "run as root in the guest"

_plant_benign() {
    python3 - "$AKFILE" "$BENIGN_COMMENT" <<'PY'
import sys
path, comment = sys.argv[1], sys.argv[2]
data = (comment + "\n").encode()
data += b"\n" * (4096 - len(data))      # one full FS block, only the comment line
open(path, "wb").write(data)
PY
    chmod 644 "$AKFILE"; chown root:root "$AKFILE"; sync
}

if [[ "$MODE" == reset ]]; then
    mountpoint -q "$MNT" || die "$MNT not mounted — run 'setup-int.sh full' first"
    _plant_benign
    info "reset $AKFILE to the benign no-key baseline"
    exit 0
fi

[[ -b "$SCRATCH_DEV" ]] || die "$SCRATCH_DEV missing — boot with scratch (tools/build.sh scratch)"
command -v integritysetup >/dev/null || {
    DEBIAN_FRONTEND=noninteractive apt-get update -y -qq
    DEBIAN_FRONTEND=noninteractive apt-get install -y -qq cryptsetup-bin e2fsprogs
}
modprobe dm-integrity 2>/dev/null || true
mkdir -p "$KEYDIR"; chmod 700 "$KEYDIR"
[[ -s "$INT_KEY" ]] || { head -c "$KS" /dev/urandom > "$INT_KEY"; chmod 600 "$INT_KEY"; info "generated $INT_KEY"; }

if [[ -b /dev/mapper/fi_crypt ]]; then
    info "dropping leftover dm-crypt layer from a previous lab"
    umount "$MNT" 2>/dev/null || true
    cryptsetup close fi_crypt 2>/dev/null || dmsetup remove fi_crypt 2>/dev/null || true
fi

fresh=0
if integritysetup dump "$SCRATCH_DEV" >/dev/null 2>&1; then
    info "dm-integrity superblock present on $SCRATCH_DEV (reuse)"
else
    ds=$(blockdev --getsz "$SCRATCH_DEV"); il=1; while (( il < ds )); do il=$((il*2)); done
    info "dm-integrity format ($ALG, tag ${TS}B, single ${il}-sector area)"
    integritysetup format "$SCRATCH_DEV" --integrity "$ALG" --integrity-key-file "$INT_KEY" \
        --integrity-key-size "$KS" --tag-size "$TS" --sector-size "$SEC" \
        --interleave-sectors "$il" --batch-mode || die "integrity format failed"
    fresh=1
fi
[[ -b "$INT_DEV" ]] || integritysetup open "$SCRATCH_DEV" "$INT_NAME" --integrity "$ALG" \
    --integrity-key-file "$INT_KEY" --integrity-key-size "$KS" --integrity-no-journal \
    --allow-discards \
    || die "integrity open failed (see dmesg)"

if (( fresh )) || [[ ! -s "$CALIB" ]]; then
    info "calibrating dm-integrity layout → $CALIB"
    python3 - "$INT_DEV" "$SCRATCH_DEV" "$INT_KEY" "$CALIB" "$SEC" "$TS" <<'PY'
import sys, os, hashlib, hmac, struct
intdev, rawdev, keyf, calibf, bs, ts = sys.argv[1:7]
bs = int(bs); ts = int(ts)
key = open(keyf, "rb").read()
sentinel = (b"CMP-FI-H-AUTHKEY-CALIB-SENTINEL\n" * 200)[:bs]
fd = os.open(intdev, os.O_RDWR); os.pwrite(fd, sentinel, 0); os.fsync(fd); os.close(fd)
os.system("sync")
raw = os.pread(os.open(rawdev, os.O_RDONLY), 256*1024*1024, 0)
if raw[:7] != b"integrt": sys.exit("calib: no dm-integrity superblock")
flags = struct.unpack_from("<I", raw, 24)[0]; salt = raw[48:64]; fixed = bool(flags & 0x10)
data0 = raw.find(sentinel)
if data0 < 0: sys.exit("calib: sentinel not found")
msg = (salt if fixed else b"") + struct.pack("<Q", 0) + raw[data0:data0+bs]
tag0 = raw.find(hmac.new(key, msg, hashlib.sha256).digest()[:ts])
if tag0 < 0: sys.exit("calib: computed tag not found")
open(calibf, "w").write("data0_off=%d\ntag0_off=%d\nblock_size=%d\ntag_size=%d\nfixed_hmac=%d\n"
                        % (data0, tag0, bs, ts, int(fixed)))
print("calib: data0_off=%d tag0_off=%d fixed_hmac=%s" % (data0, tag0, fixed))
PY
    chmod 600 "$CALIB"
fi

if [[ "$(blkid -s TYPE -o value "$INT_DEV" 2>/dev/null)" != ext4 ]]; then
    info "mkfs.ext4 on $INT_DEV (plaintext — integrity authenticates the cleartext fs)"
    mkfs.ext4 -q -F -b "$SEC" "$INT_DEV"
fi
mkdir -p "$MNT"
mountpoint -q "$MNT" || { info "mounting $INT_DEV → $MNT"; mount "$INT_DEV" "$MNT"; }

if [[ "$MODE" == open ]]; then info "opened+mounted (no provisioning)"; exit 0; fi

id "$VICTIM" >/dev/null 2>&1 || { useradd -m -s /bin/bash "$VICTIM"; info "created user $VICTIM"; }
if [[ ! -f "$SSHD_CONF" ]]; then
    cat > "$SSHD_CONF" <<EOF
# case 1 — the victim's authorized_keys is read from the
# dm-integrity (plaintext, no dm-crypt) volume mounted at $MNT.
Match User $VICTIM
    AuthorizedKeysFile $AKFILE
    PubkeyAuthentication yes
    PasswordAuthentication no
EOF
    sshd -t || die "generated sshd config is invalid"
    systemctl reload ssh 2>/dev/null || systemctl reload sshd 2>/dev/null || pkill -HUP sshd || true
    info "sshd: $VICTIM AuthorizedKeysFile → $AKFILE"
fi

[[ -f "$AKFILE" ]] || { _plant_benign; info "planted benign $AKFILE (4096B, no authorized key)"; }
info "ready: $MNT (integrity-only)  victim=$VICTIM  authorized_keys=$AKFILE"
