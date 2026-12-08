#!/usr/bin/env python3
import os
import sys

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "common"))
import lab

MNT = "/tmp/rip-d1"
BEFORE_HARDENING = b"[Service]\n# no hardening applied\n"
HARDENED = b"[Service]\nProtectSystem=strict\nProtectHome=yes\nNoNewPrivileges=yes\n"


def pad_block(body):
    return body + b"#" * (4095 - len(body)) + b"\n"


def read_at(path, offset, size):
    with open(path, "rb") as f:
        f.seek(offset)
        return f.read(size)


def main():
    image = os.path.join(os.environ.get("IMG_DIR", "/tmp"), "rip-d1.img")
    v = lab.Volume(image, "rip-d1", 64, tag_size=32)
    v.teardown(MNT)
    v.format()
    v.attach()
    v.open()
    v.mkfs()
    v.mount(MNT)
    config = MNT + "/override.conf"
    with open(config, "wb") as f:
        f.write(pad_block(b"[Unit]\nDescription=tenant service\n") + pad_block(BEFORE_HARDENING))
    lab.sudo("sync")
    block = lab.file_blocks(config)[1]
    v.umount(MNT)
    v.close()
    data_offset, tag_offset = v.locate(block)
    captured = (read_at(v.image, data_offset, 4096), read_at(v.image, tag_offset, v.geom["tag"]))
    v.open()
    v.mount(MNT)
    with open(config, "r+b") as f:
        f.seek(4096)
        f.write(pad_block(HARDENED))
    lab.sudo("sync")
    hardened = lab.file_blocks(config)[1] == block and read_at(config, 4096, 4096) == pad_block(HARDENED)
    v.umount(MNT)
    v.close()
    lab.write_bytes(v.image, data_offset, captured[0])
    lab.write_bytes(v.image, tag_offset, captured[1])
    v.open()
    v.mount(MNT)
    replayed = read_at(config, 4096, 4096) == pad_block(BEFORE_HARDENING)
    mismatches = lab.output("dmsetup", "status", v.name).split()[3]
    v.teardown(MNT)
    print("d1: guest hardened the block (ProtectSystem=strict): %s" % lab.yes_no(hardened))
    print("d1: host put the old data and tag back; the guest reads the pre-hardening block again: %s, integrity errors: %s"
          % (lab.yes_no(replayed), mismatches))
    return hardened and replayed and mismatches == "0"


if __name__ == "__main__":
    sys.exit(0 if main() else 1)
