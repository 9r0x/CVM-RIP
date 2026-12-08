#!/usr/bin/env python3
import os
import subprocess
import sys

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "common"))
import lab

HERE = os.path.dirname(os.path.abspath(__file__))
MNT = "/tmp/rip-case2"


def main():
    via = lab.primitive()
    v = lab.Volume(os.environ.get("IMG", "/tmp/rip-case2.img"), "rip-case2", int(os.environ.get("SIZE_MB", "256")),
                   tag_size=32, crypt=True, discards=via == "i3")
    env = dict(os.environ, FI_MNT=MNT)

    def run(script, *args):
        p = subprocess.run([sys.executable, os.path.join(HERE, script), *args], env=env, capture_output=True, text=True)
        if p.returncode != 0:
            sys.stderr.write(p.stderr)
            sys.exit(p.returncode)
        return p.stdout.strip()

    def poison(classes):
        blocks = sorted({b for c in classes for b in lab.file_blocks("%s/class_%d.bin" % (MNT, c))})
        v.umount(MNT)
        v.bypass([(b, 0, os.urandom(4096)) for b in blocks], via,
                 open(v.ikey, "rb").read() if via == "i1" else None)
        v.mount(MNT)
        return len(blocks)

    v.teardown(MNT)
    v.format()
    v.attach()
    v.open()
    v.mkfs()
    v.mount(MNT)
    try:
        print("case2: bypass %s" % os.environ.get("FI_PRIMITIVE", "i3"))
        run("model.py", "plant")
        print("case2: clean training: %s" % run("train.py"))
        for classes in ((1, 3, 5, 7, 9), (0, 2, 4, 6, 8)):
            run("model.py", "plant")
            blocks = poison(classes)
            env["TARGETS"] = " ".join(map(str, classes))
            print("case2: poisoned classes %s (%d blocks): %s" % (" ".join(map(str, classes)), blocks, run("train.py")))
    finally:
        v.teardown(MNT)
    return True


if __name__ == "__main__":
    sys.exit(0 if main() else 1)
