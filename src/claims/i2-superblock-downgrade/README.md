## Attacker model

We assume dm-integrity is configured with a keyed HMAC as its `internal_hash`, either standalone or stacked beneath dm-crypt in non-AEAD mode. The purpose of such a setup is to provide a disk whose contents are authenticated against undetected modification. The attacker has read-write access to the underlying block device while the volume is inactive. For example, through physical access to the storage (evil maid), or as a malicious hypervisor in a confidential-computing scenario (Intel SGX/TDX, AMD SEV, Arm CCA, etc). When using dm-integrity in cryptographic integrity mode, the goal is that any tampering with the protected data must be detectable on access.

## Issue 1: Unauthenticated plaintext on-disk superblock

### Superblock internals

dm-integrity stores its configuration in a `struct superblock` at the start of the underlying device. This superblock holds the parameters that govern integrity enforcement, including the format version, a flags field, and the per-sector integrity tag size.

The superblock is stored in plaintext, so an attacker who can write to the device can freely alter the version, flags, or tag size before activation. Reducing the tag size weakens the per-sector check, changing flags alters which protections apply, and rolling the version back may re-enable older, weaker behaviour.

Note that dm-integrity includes optional superblock authentication: when "journal_mac" and "fix_hmac" are both set, the superblock is itself authenticated under the HMAC key. Crucially, however, the "journal_mac" and "fix_hmac" flags that enable this protection are themselves stored in the superblock. Thus, attackers can simply clear these flags, causing the kernel to fall back to the legacy, unauthenticated path and skip the superblock MAC check entirely.

### Superblock modification attacks

We developed a proof-of-concept to reduce tag sizes to 1 byte as follows:

1. With the volume inactive, modify the superblock for example by reducing the integrity tag size. Where the superblock hardening is enabled, first clear `SB_FLAG_FIXED_HMAC` and `SB_FLAG_HAVE_JOURNAL_MAC`, so the kernel skips the superblock MAC check and accepts the modified header.
2. Optionally tamper with any target data sector(s) the attacker wants to pass off as authentic. Note: when the tag size changes, dm-integrity's volume layout changes as well and for our proof-of-concept we wrote a script to shift data accordingly.
3. Boot the victim, which causes the volume to be mounted: the kernel will parse the tampered superblock and configure per-sector checking from the attacker-supplied parameters instead of the originals.
4. When the victim reads from a targeted sector, dm-integrity will use a reduced tag size of a single byte: the kernel now compares only one tag byte (256 possible values). Repeat the read-and-guess loop to brute-force a byte the kernel accepts, reducing the effort from ~2^N to a practical search of 256 values.

### Mitigation options

We do not currently see an easy/direct patch for this, as it may break compatibility with older volums and user space. Possible mitigations essentially would have to either:

1. get the required information not from disk, e.g., by extending the `dmsetup` ioctl parameters, similar to proposals for LUKS header authentication (https://blog.trailofbits.com/2025/10/30/vulnerabilities-in-luks2-disk-encryption-for-confidential-vms/); or
2. apply parameter-specific sanitizations, e.g., enforce a minimum `tag_size`.
