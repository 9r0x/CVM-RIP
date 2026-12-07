# D1 — Incomplete Default Protection

| Stack | Encryption | Integrity mechanism | Integ. | Fresh. |
|---|---|---|---|---|
| Intel CCZoo | xts-plain64 | — | none | none |
| AMD SEV-Guest | xts-plain64 | — | none | none |
| tdx-init | xts-plain64 | LUKS header only | partial | none |
| Cosmian | xts-plain64 (data) | partial IMA + dm-integrity (data) | partial | none |
| Dstack | xts-plain64 | dm-verity | partial | partial |
| SNPGuard | xts-random | dm-integrity | full | none |
| Constellation | xts-plain64 | dm-verity + dm-integrity | full | partial |
| Oasis ROFL | xts-plain64 | dm-verity + dm-integrity | full | partial |
| Salmiac | xts-plain64 | dm-verity + dm-integrity | full | partial |
