#!/usr/bin/env python3
"""GCM nonce-reuse toolkit (real AES-256 key). NIST SP 800-38D GHASH."""
from cryptography.hazmat.primitives.ciphers import Cipher, algorithms, modes
from cryptography.hazmat.primitives.ciphers.aead import AESGCM

R = 0xe1 << 120

def _aes_ecb(key, block):
    e = Cipher(algorithms.AES(key), modes.ECB()).encryptor()
    return e.update(block) + e.finalize()

def _i2b(x): return x.to_bytes(16, "big")
def _b2i(b): return int.from_bytes(b, "big")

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
    base = x
    while n:
        if n & 1:
            r = gf_mul(r, base)
        base = gf_mul(base, base)
        n >>= 1
    return r

def gf_inv(x):
    return gf_pow(x, (1 << 128) - 2)

def gf_sqrt(x):
    return gf_pow(x, 1 << 127)

def ghash(H, aad, ct):
    Hi = _b2i(H); X = 0
    def blocks(b):
        for i in range(0, len(b), 16):
            chunk = b[i:i+16]
            yield chunk + b"\x00" * (16 - len(chunk))
    for blk in blocks(aad):
        X = gf_mul(X ^ _b2i(blk), Hi)
    for blk in blocks(ct):
        X = gf_mul(X ^ _b2i(blk), Hi)
    lenblk = (len(aad)*8).to_bytes(8, "big") + (len(ct)*8).to_bytes(8, "big")
    X = gf_mul(X ^ _b2i(lenblk), Hi)
    return _i2b(X)

def H_from_key(key):
    return _aes_ecb(key, b"\x00"*16)

def ek_j0(key, nonce):
    return _aes_ecb(key, nonce + b"\x00\x00\x00\x01")

def two_time_pad(c1, p1, c2):
    return bytes(a ^ b ^ c for a, b, c in zip(c1, c2, p1))

def forbidden_recover_H(c1, t1, c2, t2):
    """Single 16-byte-block, equal-length messages, same nonce/AAD:
       ΔGHASH = ΔC ⊗ H^2 = T1⊕T2  ⇒  H = sqrt((T1⊕T2) ⊗ inv(ΔC))."""
    dC = _b2i(c1) ^ _b2i(c2)
    dT = _b2i(t1) ^ _b2i(t2)
    H2 = gf_mul(dT, gf_inv(dC))
    return _i2b(gf_sqrt(H2))

if __name__ == "__main__":
    import os
    key = os.urandom(32); nonce = os.urandom(12)
    H = H_from_key(key); EKJ0 = ek_j0(key, nonce)
    g = AESGCM(key)
    P = os.urandom(64)
    ctag = g.encrypt(nonce, P, None); ct, tag = ctag[:-16], ctag[-16:]
    assert bytes(a ^ b for a, b in zip(ghash(H, b"", ct), EKJ0)) == tag, "GHASH mismatch"
    print("[ok] GHASH/tag model matches cryptography lib")
    P1 = b"\x7fELF known rootfs block " + os.urandom(4096-24)
    P2 = b"SECRET private key " + os.urandom(4096-19)
    c1 = g.encrypt(nonce, P1, None)[:-16]; c2 = g.encrypt(nonce, P2, None)[:-16]
    assert two_time_pad(c1, P1, c2) == P2, "two-time-pad failed"
    print("[ok] keyless two-time-pad recovers the secret sector")
    m1 = os.urandom(16); m2 = os.urandom(16)
    e1 = g.encrypt(nonce, m1, None); c1b, t1 = e1[:-16], e1[-16:]
    e2 = g.encrypt(nonce, m2, None); c2b, t2 = e2[:-16], e2[-16:]
    Hrec = forbidden_recover_H(c1b, t1, c2b, t2)
    assert Hrec == H, "H recovery failed"
    EKJ0_rec = bytes(a ^ b for a, b in zip(t1, ghash(Hrec, b"", c1b)))
    forged_ct = os.urandom(16)
    forged_tag = bytes(a ^ b for a, b in zip(ghash(Hrec, b"", forged_ct), EKJ0_rec))
    g.decrypt(nonce, forged_ct + forged_tag, None)
    print("[ok] keyless H recovery + forged tag ACCEPTED by AES-GCM verify")
    print("ALL GCM-NONCE-REUSE PRIMITIVES VALIDATED")
