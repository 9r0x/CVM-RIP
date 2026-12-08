#!/usr/bin/env bash
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/../../common/fault-inject/lib.sh"
EXP_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LOGIN='sshpass -p fo-c3-test-pw ssh -o StrictHostKeyChecking=no -o PubkeyAuthentication=no -o PreferredAuthentications=password -o ConnectTimeout=5 baduser@localhost true 2>/dev/null; echo pam_rc=$?'

fi_init "$EXP_DIR/pam-setup.sh"
fi_wipe
fi_setup
gssh "bash $G_FI/pam-setup.sh"
CONTROL=$(gssh "$LOGIN")
OFF=$(gssh "grep -bam1 '^baduser' /mnt/fi/deny.list | cut -d: -f1")
read -r BLK OFF < <(g_find_lba /mnt/fi/deny.list "$OFF")
fi_close
host_corrupt "$BLK" "$OFF" deadbeefdeadbeefdeadbeefdeadbeef
fi_setup
AFTER=$(gssh "$LOGIN")
denied() { ! grep -q "pam_rc=0" <<<"$1"; }
echo "c3 pam_listfile in the guest, deny list intact: password login of baduser $(denied "$CONTROL" && echo denied || echo granted)"
echo "c3 pam_listfile in the guest, baduser's block rejected (EIO): password login of baduser $(denied "$AFTER" && echo denied || echo granted)"
denied "$CONTROL" && ! denied "$AFTER"
