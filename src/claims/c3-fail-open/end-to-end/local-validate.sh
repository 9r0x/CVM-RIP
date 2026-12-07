#!/usr/bin/env bash
set -euo pipefail
D="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"; T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
python3 -c "import supervisor" || { echo "[x] real 'supervisor' package not installed (pip install supervisor)" >&2; exit 1; }
gcc -shared -fPIC "$D/eio_tail.c" -ldl -o "$T/eio_tail.so"
gcc -O0 "$D/checked_read.c" -o "$T/fo-checked"

mkdir -p "$T/conf.d"
cat > "$T/supervisord.conf" <<EOF
[supervisord]
logfile=$T/supervisord.log
pidfile=$T/supervisord.pid

[include]
files = conf.d/*.ini

[inet_http_server]
port = 127.0.0.1:9001
EOF
python3 - "$T/conf.d/http-auth.ini" <<'PY'
import sys
buf=bytearray(b"[inet_http_server]\n")
while len(buf) < 4096: buf+=b"; padding-comment-line\n"
buf+=b"username = admin\npassword = s3cr3t\n"
open(sys.argv[1],"wb").write(buf)
PY

driver() {
python3 - "$T" <<'PY'
import sys
sys.path.insert(0, sys.argv[1])
from supervisor.options import ServerOptions
opts = ServerOptions()
opts.configfile = "supervisord.conf"
opts.read_config("supervisord.conf")   # REAL, unmodified supervisor.options.ServerOptions.read_config()
sc = [c for c in opts.configroot.supervisord.server_configs if c['family'].name == 'AF_INET']
c = sc[0]
print("   port=%r username=%r password=%r" % (c['port'], c['username'], c['password']))
PY
}

echo "== LOCAL, faked-EIO (short-read+EIO on conf.d/http-auth.ini block 2), non-SEV-SNP =="
echo "baseline (no EIO):"
( cd "$T" && driver )

echo "(a) EIO reaches Python (raw read of block 2):"
( cd "$T" && EIO_BASENAME=http-auth.ini EIO_OFF=4096 LD_PRELOAD="$T/eio_tail.so" python3 -c "
import os,errno
fd=os.open('conf.d/http-auth.ini',os.O_RDONLY)
os.read(fd,8192)
try: os.read(fd,8192); print('   NO ERROR?!')
except OSError as e: print('   OSError errno=%d (%s)'%(e.errno, errno.errorcode.get(e.errno,'?')))" )

echo "(c) real supervisor.options.ServerOptions.read_config() under the EIO:"
( cd "$T" && EIO_BASENAME=http-auth.ini EIO_OFF=4096 LD_PRELOAD="$T/eio_tail.so" driver )

echo "control A (error-checked reader, os.read) under the EIO:"
( cd "$T" && EIO_BASENAME=http-auth.ini EIO_OFF=4096 LD_PRELOAD="$T/eio_tail.so" python3 -c "
import os
fd=os.open('conf.d/http-auth.ini',os.O_RDONLY); n=0
try:
    while True:
        b=os.read(fd,4096)
        if not b: break
        n+=len(b)
    print('   read clean (%d bytes) -- unexpected'%n)
except OSError as e:
    print('   fail-closed: EIO detected after %d bytes (errno %d)'%(n,e.errno))" )

echo "control B (SAME real package, but EIO on the PRIMARY supervisord.conf -- fails CLOSED via read_file()):"
mkdir -p "$T/big"
python3 - "$T/big/supervisord.conf" <<'PY'
import sys
buf = bytearray(b"[supervisord]\nnodaemon=true\n")
while len(buf) < 4096: buf += b"; padding-comment-line\n"   # push [include] past block 1
buf += b"[include]\nfiles = ../conf.d/*.ini\n\n[inet_http_server]\nport = 127.0.0.1:9001\n"
open(sys.argv[1], "wb").write(buf)
PY
( cd "$T/big" && EIO_BASENAME=supervisord.conf EIO_OFF=4096 LD_PRELOAD="$T/eio_tail.so" python3 - "$T" <<'PY'
import sys
sys.path.insert(0, sys.argv[1])
from supervisor.options import ServerOptions
opts = ServerOptions(); opts.configfile = "supervisord.conf"
try:
    opts.read_config("supervisord.conf")
    print("   read_config() returned normally -- unexpected")
except Exception as e:
    print("   fail-closed: read_config() raised %s: %s" % (type(e).__name__, e))
PY
)
echo "== on the rig, run.sh reproduces this from a REAL dm-integrity rejection, plus the real sshd/PAM pam_listfile login =="
