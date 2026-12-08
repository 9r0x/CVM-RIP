#!/usr/bin/env python3
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import model as m


def mean_accuracy(per_class, classes):
    return sum(per_class[c] for c in classes) / len(classes)


def main():
    try:
        Xtr, ytr = m.load_shards()
    except OSError:
        sys.exit("training failed: dm-integrity rejected a shard block (EIO)")
    p = m.train(Xtr, ytr)
    _, _, Xte, yte = m._load_mnist()
    overall, per_class = m.eval_per_class(p, Xte, yte)
    poisoned = [int(c) for c in os.environ.get("TARGETS", "").split()]
    if poisoned:
        targeted = mean_accuracy(per_class, poisoned)
        untouched = mean_accuracy(per_class, [c for c in range(10) if c not in poisoned])
        print("accuracy %.1f%%, targeted %.1f%%, untouched %.1f%%" % (100 * overall, 100 * targeted, 100 * untouched))
    else:
        print("accuracy %.1f%%" % (100 * overall))


if __name__ == "__main__":
    main()
