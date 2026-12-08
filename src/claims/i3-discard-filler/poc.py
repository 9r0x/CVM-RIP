#!/usr/bin/env python3
import os
import sys

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "common"))
import lab

PATCH = b"HOST-WRITTEN: keyless discard-filler tamper, no integrity key"


def served_prefix(v):
    return lab.sudo("dd", "if=" + v.int_dev, "iflag=skip_bytes,count_bytes", "skip=0", "count=%d" % len(PATCH),
                    "status=none", capture_output=True).stdout


def main():
    image = os.path.join(os.environ.get("IMG_DIR", "/tmp"), "rip-i3.img")
    v = lab.Volume(image, "rip-i3", 64, discards=True)
    v.teardown()
    v.format()
    v.attach()
    data_offset, tag_offset = v.locate(0)
    lab.write_bytes(v.image, data_offset, PATCH)
    v.open()
    stale_rejected = not v.read(0)
    v.close()
    lab.write_bytes(v.image, tag_offset, bytes([lab.FILLER]) * v.geom["tag"])
    v.open()
    served = served_prefix(v) if v.read(0) else b""
    v.close()
    v.detach()
    print("i3: patched sector with its stale tag: %s" % ("EIO" if stale_rejected else "served"))
    print("i3: tag replaced by the 0xf6 filler: the patched sector was served, no key: %s"
          % lab.yes_no(served == PATCH))
    return stale_rejected and served == PATCH


if __name__ == "__main__":
    sys.exit(0 if main() else 1)
