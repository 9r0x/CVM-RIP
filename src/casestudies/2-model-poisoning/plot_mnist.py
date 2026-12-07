#!/usr/bin/env python3
import os, sys, argparse
import numpy as np
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import model as m
import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt

CONDITIONS = [
    ("Odd poisoned (1,3,5,7,9)", (1, 3, 5, 7, 9)),
    ("Even poisoned (0,2,4,6,8)", (0, 2, 4, 6, 8)),
]


def poisoned_train_images(Xtr, ytr, targeted, rng):
    """Same corruption the real attack performs: each targeted class's
    training images become independent uniform random uint8 noise; every
    other class's bytes are untouched."""
    Xp = Xtr.copy()
    for c in targeted:
        mask = ytr == c
        Xp[mask] = rng.integers(0, 256, size=(int(mask.sum()), Xtr.shape[1]), dtype=np.uint8)
    return Xp


def one_test_image_per_digit(Xte, yte):
    return [int(np.flatnonzero(yte == c)[0]) for c in range(10)]


def main():
    ap = argparse.ArgumentParser()
    default_out = os.path.join(os.path.dirname(os.path.abspath(__file__)), "figures", "mnist.pdf")
    ap.add_argument("--out", default=default_out)
    args = ap.parse_args()
    os.makedirs(os.path.dirname(args.out), exist_ok=True)

    Xtr_img, ytr, Xte_img, yte = m._load_mnist()
    Xtr = Xtr_img.reshape(-1, m.IMG_BYTES).astype(np.uint8)
    Xte = Xte_img.reshape(-1, m.IMG_BYTES).astype(np.uint8)
    idx = one_test_image_per_digit(Xte, yte)

    fig, axes = plt.subplots(len(CONDITIONS), 10, figsize=(10, 2.3 * len(CONDITIONS)))
    for row, (title, targeted) in enumerate(CONDITIONS):
        Xp = poisoned_train_images(Xtr, ytr, targeted, np.random.default_rng(m.SEED))
        p = m.train(Xp, ytr, rng=np.random.default_rng(m.SEED))
        preds = m.forward(p, (Xte[idx].astype(np.float32) / 255.)).argmax(1)
        print("[plot_mnist] %-28s targeted digits shown correct=%d/%d"
              % (title, sum(preds[c] == c for c in targeted), len(targeted)))
        for col in range(10):
            ax = axes[row][col]
            ax.imshow(Xte[idx[col]].reshape(28, 28), cmap="gray")
            correct = preds[col] == col
            ax.set_title(str(int(preds[col])), color=("#1a7a1a" if correct else "#b3261e"),
                         fontsize=12, fontweight="bold")
            ax.set_xticks([]); ax.set_yticks([])
        axes[row][0].set_ylabel(title, fontsize=9)
    fig.tight_layout()
    fig.savefig(args.out, bbox_inches="tight")
    print("saved", args.out)


if __name__ == "__main__":
    main()
