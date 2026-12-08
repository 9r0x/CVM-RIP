#!/usr/bin/env python3
import os
import sys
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
    Xp = Xtr.copy()
    for c in targeted:
        mask = ytr == c
        Xp[mask] = rng.integers(0, 256, size=(int(mask.sum()), Xtr.shape[1]), dtype=np.uint8)
    return Xp


def main():
    out = os.path.join(os.path.dirname(os.path.abspath(__file__)), "figures", "mnist.pdf")
    os.makedirs(os.path.dirname(out), exist_ok=True)
    Xtr_img, ytr, Xte_img, yte = m._load_mnist()
    Xtr = Xtr_img.reshape(-1, m.IMG_BYTES).astype(np.uint8)
    Xte = Xte_img.reshape(-1, m.IMG_BYTES).astype(np.uint8)
    idx = [int(np.flatnonzero(yte == c)[0]) for c in range(10)]
    fig, axes = plt.subplots(len(CONDITIONS), 10, figsize=(10, 2.3 * len(CONDITIONS)))
    shown = []
    for row, (title, targeted) in enumerate(CONDITIONS):
        Xp = poisoned_train_images(Xtr, ytr, targeted, np.random.default_rng(m.SEED))
        p = m.train(Xp, ytr, rng=np.random.default_rng(m.SEED))
        preds = m.forward(p, Xte[idx].astype(np.float32) / 255.).argmax(1)
        shown.append(sum(preds[c] == c for c in targeted))
        for col in range(10):
            ax = axes[row][col]
            ax.imshow(Xte[idx[col]].reshape(28, 28), cmap="gray")
            correct = preds[col] == col
            ax.set_title(str(int(preds[col])), color="#1a7a1a" if correct else "#b3261e",
                         fontsize=12, fontweight="bold")
            ax.set_xticks([])
            ax.set_yticks([])
        axes[row][0].set_ylabel(title, fontsize=9)
    fig.tight_layout()
    fig.savefig(out, bbox_inches="tight")
    print("case2: figures/mnist.pdf; targeted test digits predicted correctly: %d/5 (odd poisoned), %d/5 (even poisoned)"
          % tuple(shown))


if __name__ == "__main__":
    main()
