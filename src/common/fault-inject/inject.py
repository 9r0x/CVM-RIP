#!/usr/bin/env python3
import os
import sys

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
import lab


def main():
    image, command, option, spec = sys.argv[1:5]
    geom = lab.layout(lab.read_superblock(image))
    if option == "--patch":
        block, offset, hex_bytes = spec.split(":")
        targets = [(int(block), int(offset), bytes.fromhex(hex_bytes))]
    else:
        block_size = geom["spb"] * 512
        targets = [(int(line), 0, os.urandom(block_size)) for line in open(spec) if line.strip()]
    via = lab.primitive() if command == "forge" else "stale"
    key = open(os.path.join(os.path.dirname(image), "integrity.key"), "rb").read() if via == "i1" else None
    lab.write_targets(image, targets, via, key)


if __name__ == "__main__":
    main()
