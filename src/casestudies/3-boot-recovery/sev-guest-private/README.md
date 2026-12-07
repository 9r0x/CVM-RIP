# Technical Details

Affected project: `AMDESE/sev-guest`

https://github.com/AMDESE/sev-guest

**NOTE:** We noticed this project is archived on GitHub and marked as "deprecated" with a reference to VirTEE as a replacement. However, as `virtee/snpguest` does not provide a reference solution for storage protection, we expect this archived design to still be widely used as an open-source reference image and guidance in SEV-SNP deployments. Since the archived project remains publicly available and in use, we believe it still warrants a fix.

## Summary

An adversary who controls the disk image and launches the SEV-SNP guest can recover the tenant's full 64-byte LUKS volume key from inside the running guest, with no knowledge of the key, passphrase, or attestation secret. The key is read from kernel memory in the boot emergency shell after corrupting the rootfs and causing a mount failure. The design does not verify the encrypted rootfs at runtime, and the AES-256-XTS key schedules persist in the mapped device's crypto transform contexts, so the attacker can recover the disk key from inside the running guest.

## Steps

1. **Corrupt ext4 superblock of encrypted rootfs.** Our PoC uses `dd` to blindly write 512 random bytes onto the ciphertext sector that decrypts to the ext4 primary superblock (the LUKS2 header is 16 MiB, so encrypted data begins at sector 32768 and the superblock sits at sector 32770). The layout is public, so no key or unlock is needed, and the write causes the filesystem mount to fail on the next boot.

2. **Plant attacker payload.** To execute attacker code after the failed mount, we write our payload, a small out-of-tree kernel module together with a loader, into free/unused blocks of the unencrypted `/boot` partition, with no file entry so the blocks stay free in the ext4 bitmap. The kernel image and the attested `initramfs` remain identical, so remote attestation still passes and the planted payload is undetected.

3. **Boot.** Upon successful attestation, the `sev-guest` keyscript delivers the disk-encryption key and `cryptsetup luksOpen` succeeds. However, the corrupted superblock decrypts to garbage, so the ext4 mount fails. On mount failure the `initramfs` subsystem defaults to dropping to an emergency root shell with the failed volume still mapped. As the reference design does not disable consoles, this root shell attaches to the serial console controlled by the attacker (cloud provider). For automation we drove the serial rather than the VGA console; either is attacker-controlled.

4. **Recover the key.** With a root shell, the attacker pulls the payload back from the known free-block offset of `/boot` and loads its out-of-tree kernel module. The module walks the device-mapper core data structures of the still-mapped volume and reads the two 32-byte key halves straight out of `key_enc[]` in the transform contexts; concatenated, they are the 64-byte LUKS master key.

5. **Read offline.** The recovered key opens the disk on any machine, permanently, since the key does not change.

## Proof-of-concept

We provide a self-contained proof-of-concept as a single-command demo (`poc.sh`); it needs no upstream checkout. On a Linux/KVM host it builds an Ubuntu 22.04 guest with a LUKS-encrypted root and the reference keyscript design, then runs the full attack and verifies offline key recovery:

```shell
cd poc
./build.sh          # builds rootfs
./poc.sh            # vulnerable run -> [4/4] MATCH (key recovers image)
FIX=1 ./poc.sh      # fixed run       -> [4/4] FIX VERIFIED: panic=1
```

## Root causes and mitigations

On a failed mount the initramfs must not hand an attacker-controlled console a root shell. A minimal mitigation is to set the kernel boot parameter `panic=1` so that a failed filesystem mount triggers a guest panic instead of dropping into an emergency shell. See the documented behavior in the `initramfs-tools` code:

https://salsa.debian.org/kernel-team/initramfs-tools/-/blob/b6795cfe2545b18b30526deb7b609f74339bd6e0/scripts/functions#L37

Additionally, we observe that the current reference design only includes `dm-crypt` and does _not_ provide integrity, so a blind superblock corruption goes undetected and degrades to a root shell. Hence, the reference design should also enforce integrity protection over the root filesystem, for example with `dm-integrity`.
