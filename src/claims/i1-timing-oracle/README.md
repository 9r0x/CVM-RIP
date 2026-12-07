## Attacker model

We assume dm-integrity is used with a keyed internal_hash algorithm in standalone mode (i.e., without dm-crypt which uses proper constant-time AEAD crypto operations to validate the tags provided by dm-integrity) to create a cryptographically authenticated disk. In contrast to dm-verity, the disk can be modified. The attacker has arbitrary read-write access to the disk, e.g., through physical access or in a confidential computing scenario described below. While the disk data itself is not secret, any tampering must be detectable. We also assume that the kernel has secure access to the secret key provided to dm-integrity, e.g., through a TPM or confidential computing attestation mechanism.

## Attack workflow

Attackers can proceed as follows:

1. Make an arbitrary change to a critical file A on the integrity-protected disk.
2. Change the corresponding tag bytes, guessing the first byte of the new tag value.
3. Cause the VM to read file A, while observing the execution time of the `memcmp` call used by dm-integrity. For instance, file A may be read as part of the boot process or as part of a network-exposed service accessible to the attacker.
4. Learn whether the guessed byte was correct when observing a slightly higher execution time for `memcmp`.
5. Repeat this process for every byte, thus brute-forcing the tag in a linear instead of exponential effort.

Note that the page cache may hinder step (5) above, which can be overcome by waiting long enough or rebooting the VM.

## Achieving high temporal resolution for the attack

The resolution with which the attacker can observe the `memcmp` call is crucial for effectively exploiting this subtle leakage in practice. Therefore, we focused on confidential computing environments, supported by emerging technology like AMD SEV-SNP, Intel SGX/TDX, Arm CCA, and IBM PEF. In short, when Linux runs in a confidential VM, the attacker controls the hypervisor drastically improving the temporal resolution with which the VM can be observed. For AMD SEV-SNP, the attacker can observe the execution of the VM with instruction granularity, [as demonstrated by SEV-Step](https://tches.iacr.org/index.php/TCHES/article/view/11250). Once an attacker can accurately count  executed VM instructions per page, exploiting the attack becomes trivial.