#!/usr/bin/env python3
import os
import sys

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "common"))
import lab

BLOCK, OFFSET = 7, 1500


def read_block(v):
    return lab.sudo("dd", "if=" + v.dev, "bs=4096", "count=1", "skip=%d" % BLOCK, "status=none",
                    capture_output=True).stdout


def main():
    via = lab.primitive()
    image = os.path.join(os.environ.get("IMG_DIR", "/tmp"), "rip-d3.img")
    v = lab.Volume(image, "rip-d3", 64, tag_size=32, crypt=True, discards=via == "i3")
    v.teardown()
    v.format()
    v.attach()
    v.open()
    pattern = bytes(range(256)) * 16
    lab.sudo("dd", "of=" + v.dev, "bs=4096", "count=1", "seek=%d" % BLOCK, "conv=notrunc", "status=none",
             input=pattern)
    before = read_block(v)
    v.close()
    data_offset, _ = v.locate(BLOCK)
    with open(v.image, "rb") as f:
        f.seek(data_offset + OFFSET)
        flipped_byte = bytes([f.read(1)[0] ^ 1])
    if via == "recalc":
        v.open()
    v.bypass([(BLOCK, OFFSET, flipped_byte)], via, open(v.ikey, "rb").read() if via == "i1" else None)
    after = read_block(v)
    v.teardown()
    changed = [i for i in range(4096) if before[i] != after[i]]
    confined = changed == list(range(OFFSET & ~15, (OFFSET & ~15) + 16))
    mechanism = {"i1": "i1 (valid tag)", "i3": "i3 (discard-filler tag, no key)",
                 "recalc": "i2 (re-tagged on resume, no key)"}[via]
    print("d3: bypass %s, one ciphertext byte flipped at offset %d" % (mechanism, OFFSET))
    print("d3: %d plaintext bytes changed, all inside XTS block %d: %s"
          % (len(changed), OFFSET // 16, lab.yes_no(confined)))
    return before == pattern and confined


if __name__ == "__main__":
    sys.exit(0 if main() else 1)
