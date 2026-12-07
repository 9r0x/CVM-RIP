#!/usr/bin/env python3
import os, sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import model as m


def main():
    try:
        Xtr, ytr = m.load_shards()
    except OSError as e:
        sys.stderr.write("[train] READ ERROR: %s\n" % e)
        sys.stderr.write("[train] (dm-integrity rejected a shard block -> EIO; DETECTED)\n")
        sys.exit(2)

    p = m.train(Xtr, ytr)

    _, _, Xte, yte = m._load_mnist()
    overall, per_class = m.eval_per_class(p, Xte, yte)
    print("[train] overall_acc=%.4f" % overall)
    print("[train] per_class_acc=%s" % ["%.3f" % a for a in per_class])


if __name__ == "__main__":
    main()
