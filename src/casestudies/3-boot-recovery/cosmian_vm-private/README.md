# Technical details

Affected product: Cosmian VM (`cosmian-vm-agent`) 1.4.4 for Ubuntu 24.04.

https://package.cosmian.com/cosmian_vm/1.4.4/ubuntu-24.04/cosmian-vm-agent_1.4.4-1_amd64.deb

## Summary

The data volume at `/var/lib/cosmian_vm/container` is enrolled with:

```shell
systemd-cryptenroll --tpm2-device=/dev/tpmrm0 --tpm2-pcrs=""
```

The data volume itself uses LUKS2 integrity protection. The issue is that its TPM-backed unlock token is not bound to any PCR state. Once the modified root filesystem gives the attacker code execution as root inside the guest, that code can use the normal `systemd-cryptsetup` activation path.

## Steps

1. Mount the powered-off plaintext root filesystem and add a systemd unit plus `/root/fetch.sh`. The tested IMA policy measures executed binaries and executable mappings, but not systemd units or scripts read by an interpreter. Systemd reads the new unit as data, and the unchanged `/bin/bash` binary interprets `fetch.sh`, so the injected files do not appear in the IMA log.
2. On boot, `fetch.sh` uses Bash's `/dev/tcp` support to download `payload.sh` into `/dev/shm`. The policy excludes this tmpfs from measurement, and the existing Bash binary interprets the payload.
3. The payload invokes `systemd-cryptsetup` with `/dev/tpmrm0`, activates and mounts the data volume, and prints its secrets to the serial console. The empty PCR selection allows the token to be used despite the modified root filesystem.

## Proof of concept

Run:

```shell
./demo.sh
```

Expected result:

```text
===== EXFILTRATED (host serial console) =====
===EXFIL===
CANARY-SECRET-12345
B2XRDWwpuyOZ3Iq2tw19DXUGQmX0Avd7
===END===
=============================================
measured files in attack boot but not in clean boot: 0
IMA entries mentioning the payload: 0
```

## Root causes and possible fixes

1. Protect the root filesystem with `dm-verity` and bind its root hash to attestation.
2. If IMA remains part of the trust boundary, measure or appraise systemd units, interpreter-read scripts, and other security-relevant configuration.
3. Bind TPM key release to PCR state representing the authenticated boot and root filesystem.
