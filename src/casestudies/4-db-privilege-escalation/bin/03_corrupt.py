import json
import os
import secrets
import struct
import sys


def main():
    state_path = sys.argv[1] if len(sys.argv) > 1 else "work/state.json"
    st = json.load(open(state_path))
    img, off = st["img"], st["image_abs"]

    with open(img, "r+b") as f:
        f.seek(24)
        flags = struct.unpack("<I", f.read(4))[0]
        assert flags & 0x10, "FIXED_HMAC not set - not a keyed fix_hmac volume?"
        f.seek(24)
        f.write(struct.pack("<I", (flags & ~0x10) | 0x2))
        f.seek(32)
        f.write(struct.pack("<Q", 0))

        f.seek(off)
        orig = f.read(16)
        with open(os.path.join(os.path.dirname(state_path), "orig_ciphertext_block.bin"), "wb") as b:
            b.write(orig)
        new = secrets.token_bytes(16)
        f.seek(off)
        f.write(new)
        f.flush()
        os.fsync(f.fileno())

    print("case4: devices suspended; superblock set to recalculate with FIXED_HMAC cleared; "
          "randomized the 16-byte block holding is_admin and is_staff, no key")


if __name__ == "__main__":
    main()
