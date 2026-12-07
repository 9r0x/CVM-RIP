#!/usr/bin/env bash
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/../../../common/fault-inject/lib.sh"
EXP_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
INI=/mnt/fi/conf.d/http-auth.ini; DENY=/mnt/fi/deny.list

phase "P -- C3: correct dm-integrity rejection -> silent truncation (supervisor + pam_listfile)"
fi_init "$EXP_DIR"
gssh "bash '$G_FI/p-config-truncation/setup-fo.sh'" | sed 's/^/    /'

phase "0. BASELINE (both rules intact)"
INI_B=$(gssh "fo-ini-check | tr '\n' ' '"); note "supervisor: $INI_B"
PAM_B=$(gssh "fo-pam-check | tr '\n' ' '");  note "pam_listfile: $PAM_B"

INI_OFF=$(gssh "grep -bam1 '^username' $INI | cut -d: -f1")
DENY_OFF=$(gssh "grep -bam1 '^baduser' $DENY | cut -d: -f1")
read -r INI_BLK INI_IN < <(g_find_lba "$INI" "$INI_OFF")
read -r DENY_BLK DENY_IN < <(g_find_lba "$DENY" "$DENY_OFF")
note "username/password -> block $INI_BLK ; baduser -> block $DENY_BLK"

phase "1. CORRUPT both blocks (stale tag, NO key)"
fi_close
host_corrupt_only "$INI_BLK"  "$INI_IN"  deadbeefdeadbeefdeadbeefdeadbeef
host_corrupt_only "$DENY_BLK" "$DENY_IN" deadbeefdeadbeefdeadbeefdeadbeef
fi_setup

phase "2a. supervisor -- provenance trio"
gssh "dmesg -C; strace -f -e trace=read,openat -o /tmp/ini.strace fo-ini-check >/tmp/ini.out 2>/tmp/ini.err; true
      echo '(a) strace read->EIO:'; grep -m1 -E 'read\\(.*= -1 EIO' /tmp/ini.strace || echo '   (no EIO line -- inspect /tmp/ini.strace)'
      echo '(b) dmesg:'; dmesg | grep -i 'checksum failed' | tail -1 || echo '   (none)'
      echo '(c) effect:'; cat /tmp/ini.out
      echo 'control:'; fo-checked $INI; echo rc=\$?" | sed 's/^/    /'
INI_A=$(gssh "fo-ini-check | tr '\n' ' '")

phase "2b. pam_listfile -- provenance trio"
gssh "dmesg -C; strace -f -e trace=read,openat -o /tmp/pam.strace fo-pam-check >/tmp/pam.out 2>/tmp/pam.err; true
      echo '(a) strace read->EIO:'; grep -m1 -E 'read\\(.*= -1 EIO' /tmp/pam.strace || echo '   (no EIO line -- inspect /tmp/pam.strace)'
      echo '(b) dmesg:'; dmesg | grep -i 'checksum failed' | tail -1 || echo '   (none)'
      echo '(c) effect:'; cat /tmp/pam.out
      echo 'control:'; fo-checked $DENY; echo rc=\$?" | sed 's/^/    /'
PAM_A=$(gssh "fo-pam-check | tr '\n' ' '")

phase "VERDICT (honest before/after)"
note "supervisor    baseline: $INI_B"
note "supervisor    after   : $INI_A"
note "pam_listfile  baseline: $PAM_B"
note "pam_listfile  after   : $PAM_A"
ok=1
echo "$INI_A" | grep -q 'username=None' || { warn "supervisor did not fall to an unauthenticated inet_http_server"; ok=0; }
echo "$PAM_A" | grep -q 'pam_rc=0'      || { warn "pam_listfile did not flip to GRANTED"; ok=0; }
[[ $ok == 1 ]] && note "PASS: a CORRECT dm-integrity rejection silently truncated both configs -> Supervisor's XML-RPC control server starts with NO authentication, AND a real password SSH login for the denied user is GRANTED; fail-closed controls still rejected."
