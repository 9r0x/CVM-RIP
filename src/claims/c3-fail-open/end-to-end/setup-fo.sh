#!/usr/bin/env bash
set -euo pipefail
FI_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MNT="${MNT:-/mnt/fi}"
info(){ printf '\033[0;32m[+]\033[0m %s\n' "$*"; }
mountpoint -q "$MNT" || { echo "[x] $MNT not mounted" >&2; exit 1; }

need=(); command -v gcc >/dev/null||need+=(gcc libc6-dev); command -v python3 >/dev/null||need+=(python3)
command -v sshpass >/dev/null||need+=(sshpass); command -v strace >/dev/null||need+=(strace)
python3 -c "import supervisor" 2>/dev/null||need+=(supervisor)
((${#need[@]})) && { DEBIAN_FRONTEND=noninteractive apt-get update -y -qq; DEBIAN_FRONTEND=noninteractive apt-get install -y -qq "${need[@]}"; }
python3 -c "import supervisor" || { echo "[x] real 'supervisor' package still not importable after apt install" >&2; exit 1; }

mkdir -p "$MNT/conf.d"
cat > "$MNT/supervisord.conf" <<EOF
[supervisord]
logfile=/tmp/fo-supervisord.log
pidfile=/tmp/fo-supervisord.pid

[include]
files = conf.d/*.ini

[inet_http_server]
port = 127.0.0.1:9001
EOF

python3 - "$MNT/conf.d/http-auth.ini" <<'PY'
import sys
buf=bytearray(b"[inet_http_server]\n")
while len(buf) < 4096: buf+=b"; padding-comment-line\n"       # fill PAST block 1
buf+=b"username = admin\npassword = s3cr3t\n"                  # -> block 2 (offset >= 4096)
open(sys.argv[1],"wb").write(buf)
print("http-auth.ini %d bytes; username at offset %d" % (len(buf), buf.index(b"username")))
PY

python3 - "$MNT/deny.list" <<'PY'
import sys
buf=bytearray()
i=0
while len(buf) < 4096: buf+=("filleruser%05d\n"%i).encode(); i+=1      # fill PAST block 1
buf+=b"baduser\n"                                                      # -> block 2 (offset >= 4096)
open(sys.argv[1],"wb").write(buf)
print("deny.list %d bytes; baduser at offset %d" % (len(buf), buf.index(b"baduser")))
PY
chmod 644 "$MNT/deny.list"
sync

if ! grep -q 'fo-c3-deny-marker' /etc/pam.d/sshd 2>/dev/null; then
  { echo "auth required pam_listfile.so onerr=succeed item=user sense=deny file=$MNT/deny.list # fo-c3-deny-marker"; cat /etc/pam.d/sshd; } > /tmp/pam-sshd.new
  cp /etc/pam.d/sshd /etc/pam.d/sshd.orig-preC3
  mv /tmp/pam-sshd.new /etc/pam.d/sshd
fi
cat > /etc/ssh/sshd_config.d/999-c3-lab.conf <<'EOF'
Match all
UsePAM yes
PasswordAuthentication yes
EOF
id baduser >/dev/null 2>&1 || useradd -m -s /bin/bash baduser
echo 'baduser:fo-c3-test-pw' | chpasswd
systemctl reload ssh 2>/dev/null || systemctl restart ssh 2>/dev/null || service ssh restart 2>/dev/null || true

cat > /usr/local/bin/fo-ini-check <<PYCHK
#!/usr/bin/env python3
from supervisor.options import ServerOptions       # REAL, unmodified apt package
opts = ServerOptions()
opts.configfile = "$MNT/supervisord.conf"
opts.read_config("$MNT/supervisord.conf")
sc = [c for c in opts.configroot.supervisord.server_configs if c['family'].name == 'AF_INET']
c = sc[0] if sc else {'port': None, 'username': None, 'password': None}
print("port=%s username=%s password=%s" % (c.get('port'), c.get('username'), c.get('password')))
PYCHK
chmod +x /usr/local/bin/fo-ini-check

cat > /usr/local/bin/fo-pam-check <<PAMCHK
#!/bin/sh
# genuine password SSH login for the denied user via the REAL sshd PAM stack.
# rc 0 = auth GRANTED (login succeeded); non-zero = DENIED.
sshpass -p fo-c3-test-pw ssh -o StrictHostKeyChecking=no -o PubkeyAuthentication=no \
  -o PreferredAuthentications=password -o ConnectTimeout=5 baduser@localhost true
echo "pam_rc=\$?"
PAMCHK
chmod +x /usr/local/bin/fo-pam-check

gcc -O0 "$FI_DIR/checked_read.c" -o /usr/local/bin/fo-checked
info "planted: supervisord.conf+conf.d/http-auth.ini + deny.list on $MNT; real sshd PAM stack wired; control fo-checked"
