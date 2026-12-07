## Attacker model

We assume dm-integrity is configured with a keyed HMAC as its `internal_hash`, either standalone or stacked beneath dm-crypt in non-AEAD mode. The purpose of such a setup is to provide a disk whose contents are authenticated against undetected modification. The attacker has read-write access to the underlying block device while the volume is inactive. For example, through physical access to the storage (evil maid), or as a malicious hypervisor in a confidential-computing scenario (Intel SGX/TDX, AMD SEV, Arm CCA, etc). When using dm-integrity in cryptographic integrity mode, the goal is that any tampering with the protected data must be detectable on access.

For Issue 2 we additionally assume only that the volume was legitimately activated with discard support (i.e., `integritysetup open --allow-discards`), so that SSD TRIM can propagate to the underlying device.

## Issue 2: A forgeable discard filler bypasses per-sector integrity

### Discard internals

When a block is discarded, dm-integrity overwrites its per-sector tag area with a fixed filler byte, `DISCARD_FILLER` (`0xf6`). On the verification path (`dm_integrity_rw_tag`), a stored tag is accepted if it either matches the expected keyed tag *or* consists entirely of the filler byte; only when _both_ of those fail is the sector reported as an integrity failure and and a non-zero value is returned. In case the cryptographic tag comparison fails, but the attacker trivially overwrote the tag with filler bytes the function silently returns 0 and data will be returned to user space. Forging the discard filler is fully deterministic: it requires no knowledge of the key and no search at all.

### Cryptographic tag verification bypass attack

We developed a proof-of-concept to forcibly read tampered data by overwriting the tag with filler bytes as follows:

1. Write the attacker-chosen tampered contents to the target data sector(s).
2. Overwrite the corresponding per-sector integrity tag(s) in the metadata area with the discard filler pattern, i.e. set every tag byte to `0xf6`.
3. Boot the victim. This causes the volume to be activated.
4. When user space later triggers a read of the targeted sector(s), dm-integrity observes an all-filler tag, classifies the sector as discarded, skips the keyed integrity check, and returns the tampered data without raising an integrity error.

### Mitigation option

A proper mitigation should cryptographically bind the discard marker to the key and to the sector number. On discard, we write `HMAC_k(DISCARD_FILLER || sector_nb)` instead of plain `DISCARD_FILLER` bytes. Importantly, on read, the fast path remains unaffected when tags match. The slow path, when the tags mismatch, we compute `HMAC_k(sector_nb)` and do another comparison to decide if it is a discarded sector (no need to raise integrity alarms) or not.
