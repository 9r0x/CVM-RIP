#!/usr/bin/env bash
set -euo pipefail

python3 - <<'PY'
buf = bytearray()
i = 0
while len(buf) < 4096:
    buf += ("filleruser%05d\n" % i).encode()
    i += 1
open("/mnt/fi/deny.list", "wb").write(buf + b"baduser\n")
PY
chmod 644 /mnt/fi/deny.list
grep -q rip-c3 /etc/pam.d/sshd || sed -i '1i auth required pam_listfile.so onerr=succeed item=user sense=deny file=/mnt/fi/deny.list # rip-c3' /etc/pam.d/sshd
id baduser >/dev/null 2>&1 || useradd -m -s /bin/bash baduser
echo 'baduser:fo-c3-test-pw' | chpasswd
printf 'Match all\nUsePAM yes\nPasswordAuthentication yes\n' > /etc/ssh/sshd_config.d/999-c3.conf
systemctl reload ssh 2>/dev/null || systemctl restart ssh
sync
