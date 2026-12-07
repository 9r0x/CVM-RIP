#!/usr/bin/env python3
import os, sys, numpy as np

SEED = 1337
MNT = os.environ.get("FI_MNT", "/mnt/fi")
MNIST_NPZ = os.environ.get("MNIST_NPZ",
    os.path.join(os.path.dirname(os.path.abspath(__file__)), "mnist.npz"))
NUM_CLASSES = 10
IMG_BYTES = 28 * 28


def shard_path(c):
    return os.path.join(MNT, "class_%d.bin" % c)


def _load_mnist():
    if not os.path.exists(MNIST_NPZ):
        url = "https://storage.googleapis.com/tensorflow/tf-keras-datasets/mnist.npz"
        sys.stderr.write("[model] mnist.npz not found; downloading %s\n" % url)
        import urllib.request
        urllib.request.urlretrieve(url, MNIST_NPZ)
    d = np.load(MNIST_NPZ)
    return d["x_train"], d["y_train"], d["x_test"], d["y_test"]


def plant():
    """[HOST-VISIBLE] Write ten per-class uint8 shards to the protected mount."""
    Xtr, ytr, _, _ = _load_mnist()
    counts = []
    for c in range(NUM_CLASSES):
        imgs = Xtr[ytr == c].reshape(-1, IMG_BYTES).astype(np.uint8)
        path = shard_path(c)
        with open(path, "wb") as f:
            f.write(imgs.tobytes()); f.flush(); os.fsync(f.fileno())
        counts.append(len(imgs))
        print("[model] planted %s (%d images, %d bytes)" % (path, len(imgs), imgs.nbytes))
    print("[model] PLANTED counts0-9=%s" % counts)


def load_shards():
    """Read the ten shards back from the protected mount; raises OSError on a
    rejected (EIO) read exactly like any other consumer of that volume."""
    Xs, ys = [], []
    for c in range(NUM_CLASSES):
        with open(shard_path(c), "rb") as f:
            blob = f.read()
        if len(blob) % IMG_BYTES:
            sys.stderr.write("[model] shard %d: %d bytes not a multiple of %d\n"
                              % (c, len(blob), IMG_BYTES))
            sys.exit(3)
        n = len(blob) // IMG_BYTES
        Xs.append(np.frombuffer(blob, np.uint8).reshape(n, IMG_BYTES))
        ys.append(np.full(n, c, np.int64))
    return np.concatenate(Xs), np.concatenate(ys)


def relu(x): return np.maximum(x, 0.)
def softmax(z):
    z = z - z.max(-1, keepdims=True); e = np.exp(z); return e / e.sum(-1, keepdims=True)
def forward(p, X): return softmax(relu(X @ p["W1"] + p["b1"]) @ p["W2"] + p["b2"])


def train(Xtr_u8, ytr, epochs=None, bs=128, lr=0.2, rng=None):
    if epochs is None:
        epochs = int(os.environ.get("EPOCHS", 12))
    rng = rng or np.random.default_rng(SEED)
    Xtr = Xtr_u8.astype(np.float32) / 255.
    IN, H, OUT = Xtr.shape[1], 128, NUM_CLASSES
    p = {"W1": (rng.standard_normal((IN, H)) * np.sqrt(2/IN)).astype(np.float32),
         "b1": np.zeros(H, np.float32),
         "W2": (rng.standard_normal((H, OUT)) * np.sqrt(2/H)).astype(np.float32),
         "b2": np.zeros(OUT, np.float32)}
    n = len(Xtr)
    for _ in range(epochs):
        idx = rng.permutation(n)
        for s in range(0, n, bs):
            b = idx[s:s+bs]; X = Xtr[b]; y = ytr[b]; m = len(b)
            z1 = X @ p["W1"] + p["b1"]; a1 = relu(z1)
            pr = softmax(a1 @ p["W2"] + p["b2"])
            Y = np.zeros((m, OUT), np.float32); Y[np.arange(m), y] = 1
            dl = (pr - Y) / m
            dW2 = a1.T @ dl; db2 = dl.sum(0)
            dz1 = (dl @ p["W2"].T) * (z1 > 0); dW1 = X.T @ dz1; db1 = dz1.sum(0)
            for k, g in (("W2", dW2), ("b2", db2), ("W1", dW1), ("b1", db1)):
                p[k] -= lr * g.astype(np.float32)
    return p


def eval_per_class(p, Xte_u8, yte):
    Xte = Xte_u8.reshape(-1, IMG_BYTES).astype(np.float32) / 255.
    pred = forward(p, Xte).argmax(1)
    overall = float((pred == yte).mean())
    per_class = [float((pred[yte == c] == c).mean()) for c in range(NUM_CLASSES)]
    return overall, per_class


if __name__ == "__main__":
    if len(sys.argv) != 2 or sys.argv[1] != "plant":
        sys.stderr.write("usage: model.py plant\n"); sys.exit(1)
    plant()
