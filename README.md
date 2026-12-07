# Rest in Peace — Artifact

Open science artifact for *"Rest in Peace: Subverting
Data-at-Rest Integrity in Confidential Virtual Machines"* (USENIX Security submission).
Organized by paper claim (`src/claims/`) and case study (`src/casestudies/`);

## `./run.sh` — reproduce one claim or case study by name

```sh
./run.sh <item> [<item> ...]   # run one or more items
./run.sh full                  # run every item, in order
./run.sh list                  # list the items without running them
./run.sh -h                    # help
```

Items: `d1 d2 d3 i1 i2 i3 c1 c2 c3 case1 case2 case3`.

## Where each item lives and what it needs

| Item | Paper claim | Location | Hardware / software required |
|---|---|---|---|
| **D1** | Incomplete Default Protection | N/A | None (design-only) |
| **D2** | Unenforced GCM Nonce Lifetime | `src/claims/d2-nonce-lifetime` | `python3`; `numpy`+`matplotlib`+`cryptography` |
| **D3** | XTS as an Impact Amplifier | `src/claims/d3-xts-amplifier` | `python3`+`numpy`+`matplotlib` |
| **I1** | Non-Constant-Time Tag Comparison | `src/claims/i1-timing-oracle` | AMD SEV-SNP |
| **I2** | Host-Controlled Superblock Policy | `src/claims/i2-superblock-downgrade` | `integritysetup` + `losetup` |
| **I3** | Discard-Filler Bypass | `src/claims/i3-discard-filler` | `integritysetup` + `losetup` |
| **C1** | Ceding Control | `src/claims/c1-ceding-control` | AMD SEV-SNP / Intel TDX / KVM+swtpm |
| **C2** | Leaking Secrets | `src/claims/c2-leaking-secrets` | AMD SEV-SNP / Intel TDX / KVM+swtpm |
| **C3** | Silent Truncation (fail-open) | `src/claims/c3-fail-open` | `make` + `cc`/`c++`/`go`/`python3`/`perl`; the `end-to-end/` PAM demo needs a guest VM |
| **Case 1** | Standalone SSH `authorized_keys` | `src/casestudies/1-standalone-ssh` | a Linux guest VM |
| **Case 2** | Model poisoning (MNIST) | `src/casestudies/2-model-poisoning` | `python3`+`numpy`+`matplotlib`; the on-disk poison PoC needs a guest VM |
| **Case 3** | Boot key-recovery | `src/casestudies/3-boot-recovery` | AMD SEV-SNP / Intel TDX / KVM+swtpm |
