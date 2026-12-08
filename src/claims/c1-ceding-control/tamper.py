#!/usr/bin/env python3
import os
import sys

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "common"))
import lab


def main():
    image, block, mode = sys.argv[1], int(sys.argv[2]), sys.argv[3]
    geom = lab.layout(lab.read_superblock(image))
    if mode == "stale":
        lab.write_targets(image, [(block, 1024, os.urandom(1024))], "stale")
    else:
        tag_offset = lab.locate(geom, block)[1]
        lab.write_bytes(image, tag_offset, bytes([lab.FILLER]) * geom["tag"])


if __name__ == "__main__":
    main()
