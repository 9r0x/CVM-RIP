#!/usr/bin/env python3
"""
D2 — shared-key GCM nonce reuse → keyless break.

Models the #3 condition: one master/volume key reused across volumes/sectors, so
the per-sector random nonces are drawn from ONE key's pool. The moment two sectors
draw the same 96-bit nonce (union birthday), an attacker who knows what an
off-the-shelf rootfs looks like recovers the secret sector AND can forge tags —
without the key.

Usage: attack.py <volume-key-file> <known-rootfs-block-file>
Uses the volume's REAL AES-256 key (dumped via cryptsetup luksDump). The nonce
reuse itself is the modeled event; everything after it is a real attack.
"""
import sys, os
from gcmtool import two_time_pad, forbidden_recover_H, ghash
from cryptography.hazmat.primitives.ciphers.aead import AESGCM

key = open(sys.argv[1], "rb").read()
g = AESGCM(key)
print(f"[*] using the volume's REAL AES-{len(key)*8}-GCM key ({len(key)} bytes)")

P1 = (open(sys.argv[2], "rb").read(4096) + b"\x00" * 4096)[:4096]
P2 = (b"-----BEGIN OPENSSH PRIVATE KEY-----\n"
      b"b3BlbnNzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQAAAA-VICTIM-SECRET-KEY-MATERIAL\n"
      b"-----END OPENSSH PRIVATE KEY-----\n" + b"\x00" * 4096)[:4096]

nonce = os.urandom(12)
C1 = g.encrypt(nonce, P1, None)[:-16]
C2 = g.encrypt(nonce, P2, None)[:-16]
print(f"[*] two sectors written under the SAME (key, nonce={nonce.hex()})")

rec = two_time_pad(C1, P1, C2)
conf_ok = rec == P2
print(f"[*] keyless recovery of the secret sector (knowing only the stock block):")
print(f"      {rec.rstrip(chr(0).encode())[:64]!r} ...")
print(f"    CONFIDENTIALITY BREAK: {'PASS' if conf_ok else 'FAIL'}")

m1, m2 = os.urandom(16), os.urandom(16)
e1, e2 = g.encrypt(nonce, m1, None), g.encrypt(nonce, m2, None)
H = forbidden_recover_H(e1[:-16], e1[-16:], e2[:-16], e2[-16:])
ekj0 = bytes(a ^ b for a, b in zip(e1[-16:], ghash(H, b"", e1[:-16])))
forged_ct = b"ATTACKER-OWNS-IT"
forged_tag = bytes(a ^ b for a, b in zip(ghash(H, b"", forged_ct), ekj0))
try:
    g.decrypt(nonce, forged_ct + forged_tag, None)
    forge_ok = True
except Exception:
    forge_ok = False
print(f"[*] keyless GHASH-key (H) recovery from two same-nonce tags, then forge a tag")
print(f"    INTEGRITY FORGERY: {'PASS (forged tag accepted by AES-GCM verify)' if forge_ok else 'FAIL'}")

sys.exit(0 if (conf_ok and forge_ok) else 1)
