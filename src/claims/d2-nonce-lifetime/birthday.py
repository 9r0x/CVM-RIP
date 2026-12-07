#!/usr/bin/env python3
"""
D2 — GCM random-nonce birthday timeline.

Forcing a real 96-bit collision is infeasible, so we make the danger tangible:
  1. MEASURE writes-to-first-collision at reduced effective entropy b — it tracks
     the birthday law ~1.25·2^(b/2) (pure random draws, seconds).
  2. At a reachable b, carry a real collision through to a known-plaintext recovery
     using the volume's REAL AES-256-GCM key.
  3. EXTRAPOLATE to full 96-bit and to the NIST SP 800-38D 2^32 safe budget, at the
     a measured nonce rate (see src/claims/nonce-lifetime for a no-hardware measurement).

Usage: birthday.py <volume-key-file> <measured-nonces-per-second>
"""
import sys, secrets
from gcmtool import two_time_pad
from cryptography.hazmat.primitives.ciphers.aead import AESGCM

key = open(sys.argv[1], "rb").read()
rate = float(sys.argv[2])
rate_src = sys.argv[3] if len(sys.argv) > 3 else "measured rate"
g = AESGCM(key)

def writes_to_collision(b, trials=5):
    tot = 0
    for _ in range(trials):
        seen = set(); n = 0
        while True:
            n += 1; v = secrets.randbits(b)
            if v in seen:
                tot += n; break
            seen.add(v)
    return tot / trials

print("Birthday law for random GCM nonces — measured vs theory:")
print(f"  {'eff. nonce bits':>15} {'measured writes→1st collision':>30} {'theory ~1.25·2^(b/2)':>22}")
for b in (20, 24, 28, 32, 36):
    m = writes_to_collision(b); t = 1.2533 * 2 ** (b / 2)
    print(f"  {b:>15} {m:>30,.0f} {t:>22,.0f}")

b = 24
seen = set(); nonce = None
while True:
    v = secrets.randbits(b)
    if v in seen:
        nonce = v.to_bytes(12, "big"); break
    seen.add(v)
P1 = (b"\x7fELF stock-rootfs block " + b"\x00" * 4096)[:4096]
P2 = (b"SECRET: api_token=DEADBEEFCAFEBABE " + b"\x00" * 4096)[:4096]
C1 = g.encrypt(nonce, P1, None)[:-16]; C2 = g.encrypt(nonce, P2, None)[:-16]
rec = two_time_pad(C1, P1, C2)
print(f"\n[real break @ effective {b}-bit nonce] collision reached after the draws above,")
print(f"  then known-plaintext recovery with the REAL key:")
print(f"    recovered: {rec.rstrip(chr(0).encode())[:40]!r}   MATCH={rec == P2}")

def human(s):
    for u, k in (("yr", 31557600), ("day", 86400), ("h", 3600), ("min", 60), ("s", 1)):
        if s >= k:
            return f"{s/k:.1f} {u}"
    return f"{s:.2g} s"

print(f"\nExtrapolation at {rate:,.0f} nonces/s ({rate_src}):")
for b in (96, 80, 72, 64, 56, 48):
    eta = 1.2533 * 2 ** (b / 2) / rate
    print(f"    effective {b:>2}-bit nonce → expected collision in {human(eta)}")
budget = 2 ** 32
print(f"    NIST SP 800-38D safe budget (2^32 writes/key) → reached in {human(budget/rate)} "
      f"= {budget*4096/2**40:.0f} TiB under one key")
print()
eta96 = 1.2533 * 2 ** 48 / rate
print(f"  Takeaway: at THIS rate a full 96-bit nonce lasts ~{human(eta96)} — and when the rate")
print("  is the IV-gen ceiling that's an UPPER BOUND; more cores / AES-NI push it lower still")
print("  (a busy server burns the 2^32 safe budget in minutes). The margin is entirely the")
print("  RNG's effective entropy + per-key write budget: lose ~30 bits and the break is seconds.")
