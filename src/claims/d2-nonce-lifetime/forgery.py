#!/usr/bin/env python3
import os
import sys
from cryptography.exceptions import InvalidTag
from cryptography.hazmat.primitives.ciphers.aead import AESGCM

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "common"))
import lab

R = 0xE1 << 120


def as_int(block):
    return int.from_bytes(block, "big")


def gf_mul(x, y):
    z, v = 0, y
    for i in range(128):
        if (x >> (127 - i)) & 1:
            z ^= v
        lsb = v & 1
        v >>= 1
        if lsb:
            v ^= R
    return z


def gf_pow(x, n):
    r = 1 << 127
    while n:
        if n & 1:
            r = gf_mul(r, x)
        x = gf_mul(x, x)
        n >>= 1
    return r


def ghash(H, ct):
    X = 0
    data = ct + b"\0" * (-len(ct) % 16) + (len(ct) * 8).to_bytes(16, "big")
    for i in range(0, len(data), 16):
        X = gf_mul(X ^ as_int(data[i:i + 16]), as_int(H))
    return X.to_bytes(16, "big")


def recover_h(c1, t1, c2, t2):
    h2 = gf_mul(as_int(t1) ^ as_int(t2), gf_pow(as_int(c1) ^ as_int(c2), (1 << 128) - 2))
    return gf_pow(h2, 1 << 127).to_bytes(16, "big")


def xor(a, b):
    return bytes(x ^ y for x, y in zip(a, b))


def main():
    g = AESGCM(open(sys.argv[1], "rb").read())
    known = (open(sys.argv[2], "rb").read(4096) + b"\0" * 4096)[:4096]
    secret = (b"-----BEGIN OPENSSH PRIVATE KEY-----\nVICTIM-SECRET-KEY-MATERIAL\n-----END OPENSSH PRIVATE KEY-----\n"
              + b"\0" * 4096)[:4096]
    nonce = os.urandom(12)
    c1, c2 = g.encrypt(nonce, known, None)[:-16], g.encrypt(nonce, secret, None)[:-16]
    recovered = xor(xor(c1, c2), known)
    print("d2: two sectors under one key and nonce: the secret sector is recovered without the key: %s"
          % lab.yes_no(recovered == secret))
    e1, e2 = g.encrypt(nonce, os.urandom(16), None), g.encrypt(nonce, os.urandom(16), None)
    H = recover_h(e1[:-16], e1[-16:], e2[:-16], e2[-16:])
    mask = xor(e1[-16:], ghash(H, e1[:-16]))
    forged = b"FORGED-SECTOR"
    try:
        g.decrypt(nonce, forged + xor(ghash(H, forged), mask), None)
        accepted = True
    except InvalidTag:
        accepted = False
    print("d2: GHASH key recovered from the two tags; a forged tag for a new sector is accepted: %s"
          % lab.yes_no(accepted))
    return recovered == secret and accepted


if __name__ == "__main__":
    sys.exit(0 if main() else 1)
