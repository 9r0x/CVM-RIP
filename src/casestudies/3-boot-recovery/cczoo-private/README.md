# Technical Details

Affected project: `cczoo/tdx-encrypted-tdvm-image`

https://github.com/intel/confidential-computing-zoo/tree/main/cczoo/tdx-encrypted-tdvm-image


## Summary

An adversary who controls the disk image and launches the TDVM can recover the tenant's full 64-byte `dm-crypt` master key from inside the running TD, with no knowledge of the key, passphrase, or attestation secret. The key is read from `/proc/kcore` in the boot emergency shell after corrupting the rootfs and causing a mount failure.

## Steps

1. **Corrupt ext4 superblock of encrypted rootfs.** Our PoC simply uses `dd` to blindly corrupt the first 512 bytes after the LUKS header in the encrypted `encrypted-td.img` volume with random data. This will cause the file system mount to fail upon next boot.

2. **Plant attacker payload.** In order to execute arbitrary attacker code after the failed mount, we inject an attacker "payload" executable into free/unused block of the `/boot` partition. Importantly, the kernel image itself and the attested `initrd.img` remain identical, so remote attestation still passes and the attacker payload residing in the unused/free blocks is undetected.

3. **Boot.** Upon successful attestation, `getting_key.sh` inside the TDVM will get the disk-encryption key and `luksOpen` succeeds. However, after decrypting the filesystem the corrupted ext4 superblock will decrypt into garbled data and the mount will fail. Crucially, upon a failed mount, the `initramfs` subsystem defaults to dropping to an emergency root shell with the failed volume still mapped. As the reference TDVM does not disable the serial console, this root shell attaches to the serial console controlled by the attacker (cloud provider).

4. **Recover the key.** Now the attacker has a root shell and launches their planted payload from step (2): they read the raw bytes back from the known free-block offset of the `/boot` partition and execute them. The payload we use is a simple scanner program that reads `/proc/kcore`, which exposes the guest's physical memory (including kernel pages), and finds the AES-256-XTS expanded key schedules by their FIPS-197 key-expansion recurrence.

5. **Read offline.** The recovered key opens the disk on any machine, permanently, since the key does not change.

## Proof-of-concept

We provide 2 patches that should apply cleanly on the latest commit `2d40d7b` of the confidential-computing-zoo Git repository. The first patch contains small convenience changes for our test system (replacing the interactive attestation server with a fixed disk-encryption key for testing and  TDX 1.5 host compatibility changes). The second patch contains the actual attack logic.

After applying both patches, run as follows:

```shell
cd cczoo/tdx-encrypted-tdvm-image/poc
./build.sh          # builds work/encrypted-td.qcow2
./poc.sh            # vulnerable run -> [4/4] MATCH (key recovers image)
FIX=1 ./poc.sh      # fixed run       -> [4/4] PANIC (key NOT exposed)
```

In addition to the existing scripts `create-encrypted-td-img.sh` and `start-tdvm.sh`, we made the following changes:

1. Modified `getting_key.sh` to return a fixed key instead of contacting the RA server.
2. Replaced the RA client with non-interactive luksFormat/open operations.
3. For compatibility, used the Intel TDX QEMU fork, TDX 1.5 memory-backend + `-bios`, and masked AVX/AVX-512 in the guest CPUID.

## Root causes and mitigations

On a failed mount the initramfs must not hand an attacker-controlled console a root shell. Our patch also includes a recommended minimal mitigation that sets the kernel boot parameter `panic=1` in `grub/grub.cfg`, so that a failed filesystem mount triggers a guest panic instead of dropping into an emergency shell. See the documented behavior in the `initramfs-tools` code:

https://salsa.debian.org/kernel-team/initramfs-tools/-/blob/b6795cfe2545b18b30526deb7b609f74339bd6e0/scripts/functions#L37

Additionally, we observe that the current reference image only include `dm-crypt` but does _not_ provide integrity. Hence, the reference image should also enforce integrity protection over the root filesystem, for example with `dm-integrity`.
