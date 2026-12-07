#!/usr/bin/env bash
set -euo pipefail

MODE="${1:-full}"

SCRATCH_DEV="${SCRATCH_DEV:-/dev/vdb}"
INT_NAME="${INT_NAME:-fi_int}"
CRYPT_NAME="${CRYPT_NAME:-fi_crypt}"
MNT="${MNT:-/mnt/fi}"
KEYDIR="${KEYDIR:-/root/fi-keys}"
INT_KEY="${KEYDIR}/integrity.key"
CRYPT_KEY="${KEYDIR}/crypt.key"
CALIB="${KEYDIR}/calib"

INT_DEV="/dev/mapper/${INT_NAME}"
CRYPT_DEV="/dev/mapper/${CRYPT_NAME}"

INTEGRITY_ALG="hmac-sha256"
INTEGRITY_KEY_SIZE=32
TAG_SIZE=32
SECTOR_SIZE=4096
CRYPT_CIPHER="aes-xts-plain64"
CRYPT_KEY_SIZE=512

info() { printf '\033[0;32m[+]\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[!]\033[0m %s\n' "$*"; }
die()  { printf '\033[0;31m[x]\033[0m %s\n' "$*" >&2; exit 1; }

[[ $EUID -eq 0 ]] || die "run as root inside the guest"
[[ -b "$SCRATCH_DEV" ]] || die "$SCRATCH_DEV not present — boot with build/vm/scratch.img (tools/build.sh scratch)"

need_pkg=()
command -v integritysetup >/dev/null || need_pkg+=(cryptsetup-bin)
command -v cryptsetup      >/dev/null || need_pkg+=(cryptsetup-bin)
command -v mkfs.ext4       >/dev/null || need_pkg+=(e2fsprogs)
command -v filefrag        >/dev/null || need_pkg+=(e2fsprogs)
command -v gcc             >/dev/null || need_pkg+=(gcc)
dpkg -s libssl-dev    >/dev/null 2>&1 || need_pkg+=(libssl-dev)
dpkg -s python3-numpy >/dev/null 2>&1 || need_pkg+=(python3-numpy)
if ((${#need_pkg[@]})); then
    info "installing: ${need_pkg[*]}"
    DEBIAN_FRONTEND=noninteractive apt-get update -y -qq
    DEBIAN_FRONTEND=noninteractive apt-get install -y -qq "${need_pkg[@]}"
fi

mkdir -p "$KEYDIR"; chmod 700 "$KEYDIR"
[[ -s "$INT_KEY"   ]] || { head -c "$INTEGRITY_KEY_SIZE" /dev/urandom > "$INT_KEY";   info "generated $INT_KEY"; }
[[ -s "$CRYPT_KEY" ]] || { head -c $((CRYPT_KEY_SIZE/8))  /dev/urandom > "$CRYPT_KEY"; info "generated $CRYPT_KEY"; }
chmod 600 "$INT_KEY" "$CRYPT_KEY"

fresh=0
if integritysetup dump "$SCRATCH_DEV" >/dev/null 2>&1; then
    info "dm-integrity superblock already present on $SCRATCH_DEV (skipping format)"
else
    dev_sectors=$(blockdev --getsz "$SCRATCH_DEV")
    il=1; while (( il < dev_sectors )); do il=$((il * 2)); done
    info "formatting dm-integrity on $SCRATCH_DEV ($INTEGRITY_ALG, tag ${TAG_SIZE}B, single ${il}-sector area)"
    integritysetup format "$SCRATCH_DEV" \
        --integrity "$INTEGRITY_ALG" \
        --integrity-key-file "$INT_KEY" \
        --integrity-key-size "$INTEGRITY_KEY_SIZE" \
        --tag-size "$TAG_SIZE" \
        --sector-size "$SECTOR_SIZE" \
        --interleave-sectors "$il" \
        --batch-mode \
        || die "integritysetup format failed — check dmesg"
    fresh=1
fi

if [[ ! -b "$INT_DEV" ]]; then
    info "opening dm-integrity → $INT_DEV (direct mode, no journal)"
    integritysetup open "$SCRATCH_DEV" "$INT_NAME" \
        --integrity "$INTEGRITY_ALG" \
        --integrity-key-file "$INT_KEY" \
        --integrity-key-size "$INTEGRITY_KEY_SIZE" \
        --integrity-no-journal \
        || die "integritysetup open failed (see dmesg)"
fi

if (( fresh )) || [[ ! -s "$CALIB" ]]; then
    info "calibrating dm-integrity layout → $CALIB"
    python3 - "$INT_DEV" "$SCRATCH_DEV" "$INT_KEY" "$CALIB" "$SECTOR_SIZE" "$TAG_SIZE" <<'PYEOF'
import sys, os, hashlib, hmac, struct
intdev, rawdev, keyf, calibf, bs, ts = sys.argv[1:7]
bs = int(bs); ts = int(ts); SPB = bs // 512
key = open(keyf, "rb").read()
sentinel = (b"CMP-FI-CALIBRATION-SENTINEL-BLOCK\n" * 200)[:bs]
fd = os.open(intdev, os.O_RDWR)
os.pwrite(fd, sentinel, 0); os.fsync(fd); os.close(fd)
os.system("sync")
rfd = os.open(rawdev, os.O_RDONLY)
raw = os.pread(rfd, 256 * 1024 * 1024, 0)   # cover superblock+journal+metadata+first data
os.close(rfd)
if raw[:7] != b"integrt":
    sys.exit("calibration: no dm-integrity superblock on %s" % rawdev)
flags = struct.unpack_from("<I", raw, 24)[0]
salt = raw[48:64]; fixed = bool(flags & 0x10)
data0 = raw.find(sentinel)
if data0 < 0:
    sys.exit("calibration: sentinel data not found in %s" % rawdev)
data = raw[data0:data0 + bs]
msg = (salt if fixed else b"") + struct.pack("<Q", 0) + data   # sector 0 for block 0
tag = hmac.new(key, msg, hashlib.sha256).digest()[:ts]
tag0 = raw.find(tag)
if tag0 < 0:
    sys.exit("calibration: computed tag not found (HMAC model mismatch?)")
with open(calibf, "w") as f:
    f.write("data0_off=%d\ntag0_off=%d\nblock_size=%d\ntag_size=%d\nfixed_hmac=%d\n"
            % (data0, tag0, bs, ts, int(fixed)))
print("calib: data0_off=%d tag0_off=%d fixed_hmac=%s" % (data0, tag0, fixed))
PYEOF
    chmod 600 "$CALIB"
fi

if [[ ! -b "$CRYPT_DEV" ]]; then
    info "opening dm-crypt → $CRYPT_DEV ($CRYPT_CIPHER)"
    cryptsetup open --type plain "$INT_DEV" "$CRYPT_NAME" \
        --cipher "$CRYPT_CIPHER" \
        --key-size "$CRYPT_KEY_SIZE" \
        --sector-size "$SECTOR_SIZE" \
        --key-file "$CRYPT_KEY" \
        || die "cryptsetup open failed"
fi

if (( fresh )); then
    info "mkfs.ext4 on $CRYPT_DEV"
    mkfs.ext4 -q -F -b "$SECTOR_SIZE" "$CRYPT_DEV"
fi

if [[ "$MODE" == open ]]; then
    info "opened (no mount): integrity=$INT_DEV crypt=$CRYPT_DEV"
    exit 0
fi

mkdir -p "$MNT"
if ! mountpoint -q "$MNT"; then
    info "mounting $CRYPT_DEV → $MNT"
    mount "$CRYPT_DEV" "$MNT"
fi

info "ready: $MNT  (integrity=$INT_DEV crypt=$CRYPT_DEV, calib=$CALIB)"
