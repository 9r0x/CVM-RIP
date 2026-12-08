#!/usr/bin/env bash
set -euo pipefail

FI_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
COMMON="$(cd "$FI_DIR/.." && pwd)"
RUN="$COMMON/run.sh"
SCRATCH_IMG="${GUEST_HOME:-$COMMON}/build/vm/scratch.img"
INTEGRITY_KEY="$(dirname "$SCRATCH_IMG")/integrity.key"
INJECT="$FI_DIR/inject.py"
G_FI=/root/fault-inject
G_MNT=/mnt/fi
QEMU_SSH_PORT="${QEMU_SSH_PORT:-2222}"
FI_PRIMITIVE="${FI_PRIMITIVE:-i3}"
case "$FI_PRIMITIVE" in i1|i2|i3) ;; *) echo "FI_PRIMITIVE must be i1, i2 or i3" >&2; exit 1 ;; esac
FI_TAG_SIZE="${FI_TAG_SIZE:-$([ "$FI_PRIMITIVE" = i1 ] && echo 2 || echo 32)}"

I1_DIR="$COMMON/../claims/i1-timing-oracle"
I1_FWD="hostfwd=tcp::${QEMU_SSH_PORT}-:22"
I1_PHYS_BASE="$I1_DIR/build/guest/phys_base"
I1_ORACLE=0
i1_guest_pid() {
    local pid
    for pid in $(pgrep -f "qemu-system-x86_64.*sev-snp-guest" 2>/dev/null); do
        tr '\0' ' ' </proc/"$pid"/cmdline 2>/dev/null | grep -qF -- "$I1_FWD" && { echo "$pid"; return 0; }
    done
    return 1
}
if [ "$FI_PRIMITIVE" = i1 ]; then
    [ -e /dev/npfsm ] || sudo insmod "$I1_DIR/modules/npfsm/npfsm.ko" 2>/dev/null || true
    if [ -e /dev/npfsm ] && [ -x "$I1_DIR/userland/pmc_probe" ] && [ -f "$I1_DIR/build/guest/System.map" ] && i1_guest_pid >/dev/null; then
        [ -f "$I1_PHYS_BASE" ] || "$I1_DIR/tools/run.sh" phys-base >/dev/null 2>&1 || true
        [ -f "$I1_PHYS_BASE" ] && I1_ORACLE=1
    fi
    if [ "$I1_ORACLE" = 1 ]; then echo "i1: tag recovered through the SEV-SNP timing oracle, no key on the host" >&2; fi
fi

gssh() { "$RUN" ssh "$@"; }
gscp() { "$RUN" scp "$@"; }

fi_init() {
    gssh true >/dev/null 2>&1 || { echo "guest not reachable on port $QEMU_SSH_PORT: $RUN guest" >&2; exit 1; }
    gssh "mkdir -p $G_FI"
    gscp "$FI_DIR/setup.sh" "$FI_DIR/teardown.sh" "$FI_DIR/find-lba.sh" "$FI_DIR/suspend.sh" guest:"$G_FI/"
    if [ "$#" -gt 0 ]; then gscp "$@" guest:"$G_FI/"; fi
}

fi_fetch_key() {
    if [ "$FI_PRIMITIVE" = i1 ] && [ "$I1_ORACLE" = 0 ]; then
        mkdir -p "$(dirname "$INTEGRITY_KEY")"
        gscp guest:/root/fi-keys/integrity.key "$INTEGRITY_KEY"
        chmod 600 "$INTEGRITY_KEY"
    fi
}

fi_setup() { gssh "FI_PRIMITIVE=$FI_PRIMITIVE FI_TAG_SIZE=$FI_TAG_SIZE bash $G_FI/setup.sh"; }
fi_close() { gssh "bash $G_FI/teardown.sh"; }
fi_wipe() { gssh "bash $G_FI/teardown.sh; dd if=/dev/zero of=/dev/vdb bs=1M count=8 conv=fsync status=none"; }
g_find_lba() { gssh "bash $G_FI/find-lba.sh '$1' '${2:-0}'"; }
host_corrupt() { python3 "$INJECT" "$SCRATCH_IMG" corrupt --patch "$1:$2:$3"; }

forge_begin() {
    case "$FI_PRIMITIVE" in
        i3) fi_close ;;
        i1) if [ "$I1_ORACLE" = 1 ]; then gssh "umount $G_MNT 2>/dev/null || true"; else fi_close; fi ;;
        i2) gssh "umount $G_MNT && bash $G_FI/suspend.sh suspend" ;;
    esac
}

forge_end() {
    if [ "$FI_PRIMITIVE" = i2 ]; then
        gssh "bash $G_FI/suspend.sh resume"
    elif [ "$FI_PRIMITIVE" = i1 ] && [ "$I1_ORACLE" = 1 ]; then
        gssh "sync; echo 3 > /proc/sys/vm/drop_caches"
    fi
}

forge_block() { _forge --patch "$1:$2:$3"; }
forge_rand_file() { _forge --rand-file "$1"; }
_forge() {
    if [ "$I1_ORACLE" = 1 ]; then
        python3 "$FI_DIR/i1_recover.py" "$@" --image "$SCRATCH_IMG" --pid "$(i1_guest_pid | head -1)" \
            --probe "$I1_DIR/userland/pmc_probe" --system-map "$I1_DIR/build/guest/System.map" \
            --vmlinux "$I1_DIR/build/guest/vmlinux" --phys-base "$I1_DIR/build/guest/phys_base" \
            ${I1_MAX_BLOCKS:+--max-blocks "$I1_MAX_BLOCKS"} ${I1_KEY_LOCAL:+--key "$I1_KEY_LOCAL"}
    else
        python3 "$INJECT" "$SCRATCH_IMG" forge "$@"
    fi
}
