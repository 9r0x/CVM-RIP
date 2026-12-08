# Rest in Peace Artifact

Open science artifact for *"Rest in Peace: Subverting
Data-at-Rest Integrity in Confidential Virtual Machines"* (USENIX Security '27).

## Setup

```sh
src/common/init.sh && src/common/build.sh all
src/common/run.sh guest </dev/null >/dev/null 2>&1 &
./run.sh full
```

## Reproduce one claim or case study by name

```sh
./run.sh <item> [<item> ...]   # run one or more items
./run.sh full                  # run every item, in order
./run.sh list                  # list the items without running them
./run.sh -h                    # help
```

Items: `d1 d2 d3 i1 i2 i3 c1 c2 c3 case1 case2 case3 case4`.

## Items

`FI_PRIMITIVE=i1|i2|i3` selects the integrity bypass for the Case 1 and Case 2 attacks (default `i3`).

| Item | Effect | Location |
|---|---|---|
| **D1** | Incomplete Default Protection | `src/claims/d1-incomplete-protection` |
| **D2** | Unenforced GCM Nonce Lifetime | `src/claims/d2-nonce-lifetime` |
| **D3** | XTS as an Impact Amplifier | `src/claims/d3-xts-amplifier` |
| **I1** | Non-Constant-Time Tag Comparison | `src/claims/i1-timing-oracle` |
| **I2** | Host-Controlled Superblock Policy | `src/claims/i2-superblock-downgrade` |
| **I3** | Discard-Filler Bypass | `src/claims/i3-discard-filler` |
| **C1** | Ceding Control | `src/claims/c1-ceding-control` |
| **C2** | Leaking Secrets | `src/claims/c2-leaking-secrets` |
| **C3** | Silent Truncation (fail-open) | `src/claims/c3-fail-open` |
| **Case 1** | Standalone SSH `authorized_keys` | `src/casestudies/1-standalone-ssh` |
| **Case 2** | Model poisoning (MNIST) | `src/casestudies/2-model-poisoning` |
| **Case 3** | Boot key-recovery | `src/casestudies/3-boot-recovery` |
| **Case 4** | I2 + D3 (appendix "Database Privilege-Escalation") | `src/casestudies/4-db-privilege-escalation` |
