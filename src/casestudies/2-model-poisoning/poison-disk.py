#!/usr/bin/env python3
import os, sys, subprocess, shutil
from pathlib import Path

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "common"))
import dm_integrity as dmi

HERE      = Path(__file__).resolve().parent
IMG       = Path(os.environ.get("IMG", "/tmp/case2.img"))
IKEY      = Path("/tmp/case2-integrity.key")
CKEY      = Path("/tmp/case2-crypt.key")
INT_NAME  = "case2_int"
CRYPT_NAME= "case2_crypt"
MNT       = Path("/tmp/case2-mnt")
SIZE_MB   = int(os.environ.get("SIZE_MB", 256))
ALG       = "hmac-sha256"
TAG_SIZE  = 32
KEY_SIZE  = 32
BLOCK     = 4096
DISCARD_FILLER = 0xf6
INT_DEV   = f"/dev/mapper/{INT_NAME}"
CRYPT_DEV = f"/dev/mapper/{CRYPT_NAME}"

TARGETS   = [int(x) for x in os.environ.get("TARGETS", "1 3 5 7 9").split()]


def sh(*cmd, **kw):
    return subprocess.run(["sudo", *cmd], check=True, **kw)


def sh_q(*cmd):
    return subprocess.run(["sudo", *cmd], capture_output=True, text=True)


LOOP = None


def teardown():
    subprocess.run(["sudo", "umount", str(MNT)], capture_output=True)
    subprocess.run(["sudo", "cryptsetup", "close", CRYPT_NAME], capture_output=True)
    subprocess.run(["sudo", "integritysetup", "close", INT_NAME], capture_output=True)
    if LOOP:
        subprocess.run(["sudo", "losetup", "-d", LOOP], capture_output=True)


def loop_attach():
    global LOOP
    LOOP = sh_q("losetup", "-f", "--show", str(IMG)).stdout.strip()
    return LOOP


def int_open():
    sh("integritysetup", "open", LOOP, INT_NAME, "--integrity", ALG,
       "--integrity-key-file", str(IKEY), "--integrity-key-size", str(KEY_SIZE),
       "--integrity-no-journal", "--allow-discards", capture_output=True)


def crypt_open():
    sh("cryptsetup", "open", "--type", "plain", "--cipher", "aes-xts-plain64",
       "--key-file", str(CKEY), "--key-size", "512", "--sector-size", str(BLOCK),
       INT_DEV, CRYPT_NAME, capture_output=True)


def stack_up(mkfs=False):
    int_open(); crypt_open()
    if mkfs:
        sh("mkfs.ext4", "-q", "-F", "-b", str(BLOCK), CRYPT_DEV, capture_output=True)
    MNT.mkdir(exist_ok=True)
    sh("mount", CRYPT_DEV, str(MNT))
    sh("chmod", "0777", str(MNT))


def stack_down():
    sh("umount", str(MNT))
    sh("cryptsetup", "close", CRYPT_NAME)
    sh("integritysetup", "close", INT_NAME)


def env_mnt():
    e = dict(os.environ); e["FI_MNT"] = str(MNT); return e


def plant():
    subprocess.run([sys.executable, str(HERE / "model.py"), "plant"],
                   check=True, env=env_mnt())


def train_and_report(label):
    out = subprocess.run([sys.executable, str(HERE / "train.py")],
                         capture_output=True, text=True, env=env_mnt())
    sys.stdout.write(out.stdout)
    if out.returncode != 0:
        sys.stderr.write(out.stderr)
    line = next((l for l in out.stdout.splitlines() if "per_class_acc" in l), "")
    print(f"  [{label}] rc={out.returncode}  {line.strip()}")
    return out.returncode, line


def file_blocks(path):
    r = sh_q("filefrag", "-e", "-b4096", str(path))
    blocks = []
    for ln in r.stdout.splitlines():
        ln = ln.strip()
        if not ln[:1].isdigit() or ":" not in ln:
            continue
        parts = ln.replace("..", " ").replace(":", " ").split()
        try:
            p0, p1 = int(parts[3]), int(parts[4])
        except (IndexError, ValueError):
            continue
        blocks.extend(range(p0, p1 + 1))
    return blocks


def corrupt_classes(L, classes):
    targets = {}
    for c in classes:
        targets[c] = file_blocks(MNT / f"class_{c}.bin")
    stack_down()
    with open(IMG, "r+b") as f:
        for c, blks in targets.items():
            for b in blks:
                data_off, tag_off = dmi.block_locations(L, b)
                f.seek(data_off); f.write(os.urandom(BLOCK))
                f.seek(tag_off);  f.write(bytes([DISCARD_FILLER]) * L["tag_size"])
            print(f"  class {c}: randomized {len(blks)} ciphertext blocks + 0xf6 tags (no key)")
        f.flush(); os.fsync(f.fileno())


def main():
    sys.stdout.reconfigure(line_buffering=True)
    if sh_q("true").returncode != 0:
        sys.exit("need sudo (losetup/integritysetup/cryptsetup/mount)")
    for tool in ("integritysetup", "cryptsetup", "mkfs.ext4", "filefrag"):
        if not shutil.which(tool):
            sys.exit(f"missing {tool} (install cryptsetup-bin / e2fsprogs)")

    teardown()
    print(f"→ create {IMG} ({SIZE_MB} MiB) + victim keys (attack uses NEITHER key)")
    with open(IMG, "wb") as f:
        f.truncate(SIZE_MB * 1024 * 1024)
    for k in (IKEY, CKEY):
        if not k.exists():
            k.write_bytes(os.urandom(64 if k is CKEY else KEY_SIZE)); k.chmod(0o600)
    sh("integritysetup", "format", str(IMG), "--integrity", ALG,
       "--integrity-key-file", str(IKEY), "--integrity-key-size", str(KEY_SIZE),
       "--sector-size", str(BLOCK), "--tag-size", str(TAG_SIZE),
       input=b"YES\n", capture_output=True)
    L = dmi.compute_layout(dmi.read_sb(IMG))
    loop_attach()

    try:
        stack_up(mkfs=True)
        print("\n== BASELINE: plant clean shards, victim trains ==")
        plant()
        train_and_report("baseline")

        odd = TARGETS
        print(f"\n== POISON classes {odd} (keyless discard-filler on their shard blocks) ==")
        corrupt_classes(L, odd)
        stack_up()
        train_and_report(f"poisoned {odd}")

        even = [c for c in range(10) if c not in odd]
        print(f"\n== RE-PLANT + POISON classes {even} ==")
        plant()
        corrupt_classes(L, even)
        stack_up()
        train_and_report(f"poisoned {even}")
    finally:
        teardown()

    print("\nPASS if: each poison round SUCCEEDS (no EIO -- keyless bypass) and the")
    print("per-class accuracy collapses to ~chance ONLY for the poisoned digits,")
    print("while every other digit stays near its baseline accuracy.")


if __name__ == "__main__":
    main()
