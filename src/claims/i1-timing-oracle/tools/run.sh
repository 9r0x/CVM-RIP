#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/common.sh"

_ensure_kvm_group() {
    [[ -e /dev/kvm ]] || return 0
    [[ -r /dev/kvm && -w /dev/kvm ]] && return 0
    id -nG | tr ' ' '\n' | grep -qx kvm && return 0
    local me members
    me="$(id -un)"
    members=",$(getent group kvm 2>/dev/null | cut -d: -f4),"
    if [[ "$members" == *",${me},"* ]]; then
        info "Re-execing under 'sg kvm' (kvm group on disk but not in session)"
        exec sg kvm -c "$(printf '%q ' "$0" "$@")"
    fi
    die "User '${me}' not in 'kvm' group. Run: sudo usermod -aG kvm \$USER && newgrp kvm"
}

do_install_host() {
    info "=== Installing host kernel ==="
    [[ $EUID -eq 0 ]] || { exec sudo "$0" install-host "$@"; }
    require_dir "$HOST_BUILD_DIR" "host build dir (run: tools/build.sh host first)"
    local bzimage="${HOST_BUILD_DIR}/arch/x86/boot/bzImage"
    require_file "$bzimage" "host bzImage"

    local version
    version="$(make -C "$HOST_KERNEL_DIR" O="$HOST_BUILD_DIR" -s kernelrelease)"
    info "Kernel release: ${version}"
    make -C "$HOST_KERNEL_DIR" O="$HOST_BUILD_DIR" modules_install
    cp "$bzimage" "/boot/vmlinuz-${version}"
    [[ -f "${HOST_BUILD_DIR}/System.map" ]] && cp "${HOST_BUILD_DIR}/System.map" "/boot/System.map-${version}"
    [[ -f "${HOST_BUILD_DIR}/.config"   ]] && cp "${HOST_BUILD_DIR}/.config"     "/boot/config-${version}"

    if   command -v update-initramfs &>/dev/null; then update-initramfs -c -k "$version"
    elif command -v dracut &>/dev/null;           then dracut --force "/boot/initramfs-${version}.img" "$version"
    else warn "Neither update-initramfs nor dracut found — generate initramfs manually."
    fi

    local grub_cfg=""
    if   command -v update-grub &>/dev/null;    then update-grub;                            grub_cfg=/boot/grub/grub.cfg
    elif command -v grub-mkconfig &>/dev/null;  then grub-mkconfig  -o /boot/grub/grub.cfg;  grub_cfg=/boot/grub/grub.cfg
    elif command -v grub2-mkconfig &>/dev/null; then grub2-mkconfig -o /boot/grub2/grub.cfg; grub_cfg=/boot/grub2/grub.cfg
    else warn "No GRUB config tool found."
    fi

    if [[ -f "$grub_cfg" && -f /etc/default/grub ]]; then
        local menuentry_title
        menuentry_title=$(grep -oE "menuentry 'Ubuntu, with Linux [^']+'" "$grub_cfg" \
                          | sed -E "s/menuentry '(.*)'$/\1/" \
                          | grep -F -- "$version" | grep -vF "recovery mode" | head -1)
        if [[ -n "$menuentry_title" ]]; then
            local new_default="Advanced options for Ubuntu>${menuentry_title}"
            if grep -q '^GRUB_DEFAULT=' /etc/default/grub; then
                sed -i "s|^GRUB_DEFAULT=.*|GRUB_DEFAULT=\"${new_default}\"|" /etc/default/grub
            else
                printf 'GRUB_DEFAULT="%s"\n' "$new_default" >> /etc/default/grub
            fi
            info "GRUB default → ${menuentry_title}"
            if   command -v update-grub    &>/dev/null; then update-grub
            elif command -v grub-mkconfig  &>/dev/null; then grub-mkconfig  -o "$grub_cfg"
            elif command -v grub2-mkconfig &>/dev/null; then grub2-mkconfig -o "$grub_cfg"
            fi
        else
            warn "Could not locate menuentry for ${version}. Pick it manually at boot."
        fi
    fi
    warn ">>> Reboot into ${version} to activate <<<"
}

_qemu_base_args() {
    local serial="${QEMU_SERIAL:-mon:stdio}"
    [[ -n "${HEADLESS:-}" ]] && serial="null"
    printf '%s\n' \
        -enable-kvm \
        -cpu "$QEMU_CPU" \
        -m "$QEMU_MEM" \
        -smp "$QEMU_CPUS" \
        -no-reboot \
        -nographic \
        -serial "$serial" \
        -netdev "user,id=net0,hostfwd=tcp::${QEMU_SSH_PORT}-:22" \
        -device "virtio-net-pci,netdev=net0"
}

_require_snp_qemu() {
    require_cmd "$QEMU_BIN"
    "$QEMU_BIN" -object help 2>&1 | grep -qE '^\s*sev-snp-guest\b' \
        || die "$(basename "$QEMU_BIN") lacks SEV-SNP support. Need QEMU ≥ 10 (Ubuntu 26.04+)."
}

_qemu_snp_args() {
    local debug="${1:-0}"
    local policy=$((0x30000))
    [[ "$debug" == 1 ]] && policy=$((policy | 0x80000))
    local policy_hex; policy_hex="$(printf '0x%x' "$policy")"

    local cbitpos=51
    if command -v cpuid &>/dev/null; then
        local ebx_hex
        ebx_hex=$(cpuid -r -1 -l 0x8000001f 2>/dev/null \
                  | grep -oE 'ebx=0x[0-9a-fA-F]+' | head -1 | cut -d= -f2)
        [[ -n "$ebx_hex" ]] && cbitpos=$(( ebx_hex & 0x3f ))
    elif [[ -r /dev/cpu/0/cpuid ]]; then
        local ebx
        ebx=$(dd if=/dev/cpu/0/cpuid ibs=16 count=32 skip=134217728 2>/dev/null \
              | tail -c 16 | od -An -t u4 -j 4 -N 4 | tr -d ' ')
        [[ -n "$ebx" ]] && cbitpos=$((ebx & 0x3f))
    fi
    info "SNP policy=${policy_hex} debug=$(( (policy>>19) & 1 )) cbitpos=${cbitpos}" >&2

    printf '%s\n' \
        -machine "q35,vmport=off,memory-backend=mem0,confidential-guest-support=snp0" \
        -object  "memory-backend-memfd,id=mem0,size=${QEMU_MEM},share=true,prealloc=false" \
        -object  "sev-snp-guest,id=snp0,policy=${policy_hex},cbitpos=${cbitpos},reduced-phys-bits=1" \
        -bios    "$OVMF_AMDSEV" \
        -drive   "file=${ROOTFS_IMG},if=virtio,format=qcow2"
}

do_guest() {
    _ensure_kvm_group "guest" "$@"
    info "=== Launching SEV-SNP guest ==="
    local debug="${SNP_DEBUG:-0}"
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --debug)    debug=1 ;;
            --no-debug) debug=0 ;;
            *) die "Unknown option to 'guest': $1" ;;
        esac
        shift
    done

    _require_snp_qemu
    require_file "$ROOTFS_IMG" "rootfs image (run: tools/build.sh rootfs)"
    [[ -n "$OVMF_AMDSEV" ]] || die "OVMF.amdsev.fd not found — install the ovmf-amdsev package."
    mkdir -p "$VM_DIR"

    local base=() snp=()
    mapfile -t base < <(_qemu_base_args)
    mapfile -t snp  < <(_qemu_snp_args "$debug")
    [[ ${#base[@]} -gt 0 && ${#snp[@]} -gt 0 ]] || die "qemu arg generation failed"
    local args=("${base[@]}" "${snp[@]}")
    [[ -n "${EXTRA_DRIVE:-}" ]] && args+=(-drive "$EXTRA_DRIVE")
    info "SSH: ssh -p ${QEMU_SSH_PORT} root@localhost    Exit: Ctrl-A X"
    exec "$QEMU_BIN" "${args[@]}"
}

do_guest_raw() {
    _ensure_kvm_group "guest-raw"
    info "=== Launching plain KVM guest (no SNP) ==="
    require_cmd "$QEMU_BIN"
    require_file "$ROOTFS_IMG" "rootfs image (run: tools/build.sh rootfs)"
    local args=()
    mapfile -t args < <(_qemu_base_args)
    args+=(-machine "q35" -drive "file=${ROOTFS_IMG},if=virtio,format=qcow2")
    info "SSH: ssh -p ${QEMU_SSH_PORT} root@localhost    Exit: Ctrl-A X"
    exec "$QEMU_BIN" "${args[@]}"
}

do_oracle_guest() {
    local scratch="${SCRATCH_IMG:-${PROJECT_ROOT}/../../common/build/vm/scratch.img}"
    require_file "$scratch" "scratch disk (run: src/common/build.sh scratch)"
    info "Attaching the fault-inject scratch disk ${scratch} as guest /dev/vdb"
    EXTRA_DRIVE="file=${scratch},if=virtio,format=raw,cache=none" do_guest "$@"
}

do_guest_stop() {
    local pids
    pids=$(pgrep -f "qemu-system-x86_64.*hostfwd=tcp::${QEMU_SSH_PORT}" 2>/dev/null || true)
    [[ -n "$pids" ]] || { warn "No running guest on port ${QEMU_SSH_PORT}"; return 0; }
    info "Sending SIGTERM to ${pids}"
    kill $pids 2>/dev/null || true
    sleep 2
    if kill -0 $pids 2>/dev/null; then
        warn "SIGTERM insufficient; sending SIGKILL"
        kill -9 $pids 2>/dev/null || true
    fi
    info "Guest stopped."
}

_ssh_opts=(
    -o StrictHostKeyChecking=no
    -o UserKnownHostsFile=/dev/null
    -o LogLevel=ERROR
)

do_ssh() { exec ssh -p "$QEMU_SSH_PORT" "${_ssh_opts[@]}" root@localhost "$@"; }

do_phys_base() {
    local sysmap="${GUEST_BUILD_DIR}/System.map"
    require_file "$sysmap" "guest System.map (run: tools/build.sh guest)"
    local text_va; text_va="$(awk '$3=="_text"{print $1; exit}' "$sysmap")"
    [[ -n "$text_va" ]] || die "no _text symbol in ${sysmap}"
    local line; line="$(ssh -p "$QEMU_SSH_PORT" "${_ssh_opts[@]}" root@localhost \
        'grep -m1 "Kernel code" /proc/iomem' 2>/dev/null)"
    local code_phys="${line%%-*}"; code_phys="${code_phys//[^0-9a-fA-F]/}"
    [[ -n "$code_phys" ]] || die "could not read 'Kernel code' from guest /proc/iomem (booted + ssh up?)"
    local pb
    pb="$(python3 -c "print('0x%x' % (0x${code_phys} - (0x${text_va} - 0xffffffff80000000)))")"
    mkdir -p "$GUEST_BUILD_DIR"
    printf '%s\n' "$pb" > "${GUEST_BUILD_DIR}/phys_base"
    info "guest phys_base = ${pb}  (cached -> ${GUEST_BUILD_DIR}/phys_base; auto-used by lab)"
    printf '%s\n' "$pb"
}

do_scp() {
    [[ $# -ge 2 ]] || die "scp: need at least one source and one destination"
    local args=()
    local a
    for a in "$@"; do
        case "$a" in
            guest:*) args+=("root@localhost:${a#guest:}") ;;
            *)       args+=("$a") ;;
        esac
    done
    exec scp -P "$QEMU_SSH_PORT" "${_ssh_opts[@]}" "${args[@]}"
}

do_gen_patch() {
    "$SCRIPT_DIR/fetch-kernels.sh" host
    cd "$HOST_KERNEL_DIR"
    git rev-parse --verify --quiet "$KERNEL_BASE_TAG" >/dev/null \
        || die "Base tag ${KERNEL_BASE_TAG} not found in host-kernel."
    mkdir -p "$PATCHES_DIR"
    rm -f "${PATCHES_DIR}"/*.patch "${PATCHES_DIR}/series"
    info "Generating patch series: ${KERNEL_BASE_TAG}..HEAD → ${PATCHES_DIR}"
    git format-patch --no-signature -o "$PATCHES_DIR" "${KERNEL_BASE_TAG}..HEAD" >/dev/null
    ( cd "$PATCHES_DIR" && ls -1 *.patch 2>/dev/null | sort > series )
    info "Wrote $(ls -1 "${PATCHES_DIR}"/*.patch 2>/dev/null | wc -l) patch(es)."
}

do_apply_patches() {
    "$SCRIPT_DIR/fetch-kernels.sh" host
    cd "$HOST_KERNEL_DIR"
    git rev-parse --verify --quiet "$KERNEL_BASE_TAG" >/dev/null \
        || die "Base tag ${KERNEL_BASE_TAG} not found in host-kernel."
    git diff --quiet && git diff --cached --quiet \
        || die "host-kernel has uncommitted changes. Commit or stash first."
    info "Resetting host-kernel to ${KERNEL_BASE_TAG}"
    git checkout "$KERNEL_BASE_TAG"
    local patches=()
    if [[ -f "${PATCHES_DIR}/series" ]]; then
        mapfile -t patches < <(grep -v '^[[:space:]]*#' "${PATCHES_DIR}/series" | sed '/^$/d')
        patches=("${patches[@]/#/${PATCHES_DIR}/}")
    else
        mapfile -t patches < <(ls -1 "${PATCHES_DIR}"/*.patch | sort)
    fi
    [[ ${#patches[@]} -gt 0 ]] || die "No patches found in ${PATCHES_DIR}."
    info "Applying ${#patches[@]} patch(es) via git am"
    git am "${patches[@]}"
    info "Done. HEAD: $(git log -1 --oneline)"
}

do_switch_kernel() {
    local release="" do_reboot=0
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --reboot) do_reboot=1 ;;
            -*)       die "switch-kernel: unknown flag: $1" ;;
            *)        release="$1" ;;
        esac
        shift
    done

    if [[ -z "$release" ]]; then
        info "Installed kernels:"
        for v in /boot/vmlinuz-*; do
            [[ -e "$v" ]] || continue
            local rel="${v#/boot/vmlinuz-}"
            local marker=""; [[ "$rel" == "$(uname -r)" ]] && marker="  ← running"
            info "  ${rel}${marker}"
        done
        grep "^GRUB_DEFAULT" /etc/default/grub | sed 's/^/  /'
        info "Usage: $0 switch-kernel <release> [--reboot]"
        return 0
    fi

    require_file "/boot/vmlinuz-${release}" "kernel /boot/vmlinuz-${release}"
    local grub_cfg=/boot/grub/grub.cfg
    [[ -f "$grub_cfg" ]] || die "GRUB config not found at $grub_cfg"
    local menuentry_title
    menuentry_title=$(sudo grep -oE "menuentry 'Ubuntu, with Linux [^']+'" "$grub_cfg" \
                      | sed -E "s/menuentry '(.*)'$/\1/" \
                      | grep -F -- "$release" | grep -vF "recovery mode" | head -1)
    [[ -n "$menuentry_title" ]] || die "No menuentry for '${release}'. Did you forget update-grub?"

    local grub_reboot=""
    if   command -v grub-reboot  &>/dev/null; then grub_reboot=grub-reboot
    elif command -v grub2-reboot &>/dev/null; then grub_reboot=grub2-reboot
    else die "neither grub-reboot nor grub2-reboot is installed"
    fi
    info "Queueing next-boot kernel: ${menuentry_title}"
    sudo "$grub_reboot" "Advanced options for Ubuntu>${menuentry_title}"
    (( do_reboot )) && { warn "Rebooting now."; do_guest_stop || true; sleep 2; sudo systemctl reboot; }
    info "One-shot queued. After reboot: uname -r should print ${release}"
}

_pin_vcpu() {
    local qemu_pid="$1" cpu="${NPFSM_VCPU_CPU-15}" i tid comm
    [[ -z "$cpu" || "$cpu" == none ]] && return 0
    command -v taskset >/dev/null 2>&1 || { info "taskset not found; vCPU left unpinned"; return 0; }
    for i in $(seq 1 25); do
        for tid in /proc/"$qemu_pid"/task/*/; do
            tid="$(basename "$tid")"
            comm="$(cat "/proc/$qemu_pid/task/$tid/comm" 2>/dev/null || true)"
            if [[ "$comm" == "CPU 0/KVM" ]]; then
                if taskset -pc "$cpu" "$tid" >/dev/null 2>&1; then
                    info "pinned vCPU thread (tid=$tid) to host cpu ${cpu}"
                else
                    info "vCPU pin to cpu ${cpu} failed (tid=$tid); continuing unpinned"
                fi
                return 0
            fi
        done
        sleep 0.2
    done
    info "vCPU thread not found within timeout; continuing unpinned"
}

_lab_cleanup() {
    local pid="$1" sock="$2" log="$3" nbd="${4:-}" i
    if [[ -n "$pid" ]] && kill -0 "$pid" 2>/dev/null; then
        kill "$pid" 2>/dev/null || true
        for i in 1 2 3 4 5 6 7 8 9 10; do kill -0 "$pid" 2>/dev/null || break; sleep 0.3; done
        kill -9 "$pid" 2>/dev/null || true
    fi
    timeout 30 sudo rmmod npfsm 2>/dev/null || sudo rmmod npfsm 2>/dev/null || true
    rm -f "$sock" ${nbd:+"$nbd"}
    if [[ -n "$log" && -s "$log" ]]; then
        info "boot log preserved: $log"
    fi
}

do_lab() {
    _ensure_kvm_group "lab" "$@"
    local module="${MODULE_DIR}/npfsm.ko"
    local labpy="${PROJECT_ROOT}/userland/lab.py"
    require_file "$module" "npfsm.ko (run: tools/build.sh module)"

    local mode="match" debug="" attach_pid="" dm_int="" lab_args=()
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --debug)    debug=1; shift ;;
            --no-debug) debug=0; shift ;;
            --mode)     [[ $# -ge 2 ]] || die "lab: --mode needs a value"; mode="$2"; lab_args+=(--mode "$2"); shift 2 ;;
            --pid)      [[ $# -ge 2 ]] || die "lab: --pid needs a value"; attach_pid="$2"; shift 2 ;;
            --dm-int)   dm_int=1; shift ;;
            *)          lab_args+=("$1"); shift ;;
        esac
    done
    [[ -z "$debug" ]] && { [[ "$mode" == profile ]] && debug=1 || debug=0; }

    if [[ " ${lab_args[*]} " == *" --alpha-sym "* || " ${lab_args[*]} " == *" --beta-sym "* ]] \
       && [[ " ${lab_args[*]} " != *" --system-map "* ]]; then
        local sysmap="${GUEST_BUILD_DIR}/System.map"
        if [[ -f "$sysmap" ]]; then lab_args+=(--system-map "$sysmap")
        else warn "no ${sysmap}; pass --system-map for symbol resolution"; fi
    fi
    if [[ " ${lab_args[*]} " != *" --phys-base "* && -f "${GUEST_BUILD_DIR}/phys_base" ]]; then
        lab_args+=(--phys-base "$(cat "${GUEST_BUILD_DIR}/phys_base")")
    elif [[ " ${lab_args[*]} " != *" --phys-base "* ]]; then
        warn "no measured phys_base (run: tools/run.sh phys-base); lab.py default may be wrong"
    fi

    info "(Re)loading npfsm module..."
    sudo rmmod npfsm 2>/dev/null || true
    sudo insmod "$module" || die "insmod npfsm failed"
    trap 'timeout 30 sudo rmmod npfsm 2>/dev/null || sudo rmmod npfsm 2>/dev/null || true' EXIT INT TERM

    if [[ -n "$attach_pid" ]]; then
        [[ -n "$dm_int" ]] && die "--dm-int needs spawn mode (the NBD disk is added at QEMU launch); drop --pid"
        sudo python3 "$labpy" --pid "$attach_pid" "${lab_args[@]}"
        return
    fi

    _require_snp_qemu
    require_file "$ROOTFS_IMG" "rootfs image (run: tools/build.sh rootfs)"
    [[ -n "$OVMF_AMDSEV" ]] || die "OVMF.amdsev.fd not found — install ovmf-amdsev."
    mkdir -p "$VM_DIR"

    local qmp_sock="${VM_DIR}/npfsm-qmp.$$.sock"
    local boot_log="${VM_DIR}/npfsm-boot.$$.log"
    rm -f "$qmp_sock"

    local base=() snp=()
    mapfile -t base < <(QEMU_SERIAL="file:${boot_log}" QEMU_CPUS=1 _qemu_base_args)
    mapfile -t snp  < <(_qemu_snp_args "$debug")
    [[ ${#base[@]} -gt 0 && ${#snp[@]} -gt 0 ]] || die "qemu arg generation failed"
    local qargs=("${base[@]}" "${snp[@]}"
                 -S -qmp "unix:${qmp_sock},server=on,wait=off")
    [[ -n "${EXTRA_DRIVE:-}" ]] && qargs+=(-drive "$EXTRA_DRIVE")

    local nbd_sock=""
    if [[ -n "$dm_int" ]]; then
        local dmint_img="${VM_DIR}/dmint.raw" dmint_key="${VM_DIR}/dmint.key"
        require_file "$dmint_img" "dm-integrity image (run: sudo tools/build.sh dm-int)"
        nbd_sock="${VM_DIR}/npfsm-nbd.$$.sock"
        rm -f "$nbd_sock"
        qargs+=(-blockdev "driver=nbd,node-name=vdb_nbd,server.type=unix,server.path=${nbd_sock},open-timeout=30"
                -blockdev "driver=raw,node-name=vdb,file=vdb_nbd"
                -device  "virtio-blk-pci,drive=vdb,id=vdb_dev,serial=npfsmdmint")
        lab_args+=(--nbd-sock "$nbd_sock" --nbd-image "$dmint_img")
        info "dm-int trigger: NBD(${dmint_img}) -> guest /dev/disk/by-id/virtio-npfsmdmint."
        info "After boot + 'ARMED', in the guest (fixed key, no scp):"
        info "  printf '123456' > /key && integritysetup open /dev/disk/by-id/virtio-npfsmdmint int0 \\"
        info "    --integrity hmac-sha256 --integrity-key-file /key --integrity-key-size 6 \\"
        info "  && dd if=/dev/mapper/int0 of=/dev/null bs=512 count=1   # drives dm_integrity_rw_tag"
    fi

    info "Launching SEV-SNP guest PAUSED (boot trace); serial -> ${boot_log}"
    "$QEMU_BIN" "${qargs[@]}" &
    local qemu_pid=$!
    trap "_lab_cleanup ${qemu_pid} '${qmp_sock}' '${boot_log}' '${nbd_sock}'" EXIT INT TERM

    _pin_vcpu "$qemu_pid"

    info "QEMU pid=${qemu_pid}; lab.py arms then releases it via QMP."
    sudo python3 "$labpy" --pid "$qemu_pid" --qmp "$qmp_sock" "${lab_args[@]}"
}

usage() {
    cat >&2 <<EOF
Usage: $0 <command> [options]

PRIMARY — NPFSM instrument (C fast-path; self-contained boot+measure+teardown):
  profile         Boot a guest and PROFILE the dm_integrity->memcmp hop: print the clean
                  retired-instruction histogram. The MODE is the memcmp instruction count
                  (tag16 full match = 140). No args.
  lab [N] [K]     Recover the dm-integrity tag BYTE-BY-BYTE via the memcmp side channel:
                  for each position 0..N-1, try K candidate bytes (one correct); the pmc
                  reveals the correct one (correct extends the match => 140; a wrong byte
                  => pmc(pos)). Proves the tool works for an ARBITRARY tag value/position.
                  Default N=16 K=4 (~minutes); e.g. 'lab 4 3' for a quick check.
                  (profile + lab wrap tools/tagprobe.sh + userland/pmc_probe.)
  phys-base       Measure the guest's kernel load address (phys_base) from a
                  BOOTED, ssh-up guest and cache it (build/guest/phys_base) so
                  'lab' resolves symbol GFNs to the right physical pages.
GUEST:
  guest [--debug] Launch SEV-SNP guest (QEMU + OVMF). --debug => profile mode
                  (POLICY.DEBUG=1, host may decrypt VMSA); default => match mode.
  oracle-guest    Same, with the fault-inject scratch disk as /dev/vdb: the guest for
                  FI_PRIMITIVE=i1 ./run.sh case1|case2 (then tools/run.sh phys-base once).
  guest-raw       Plain KVM guest (no SNP) for smoke tests.
  guest-stop      Kill the background guest (by SSH port ${QEMU_SSH_PORT}).
  ssh [cmd]       SSH into the running guest.
  scp <src> <dst> Copy files; use 'guest:' prefix for guest-side path.

HOST KERNEL:
  install-host    Install patched host kernel + update GRUB (needs sudo + reboot).
  gen-patch       Emit host-kernel diff vs ${KERNEL_BASE_TAG} → build/patches/.
  apply-patches   Reset host-kernel to ${KERNEL_BASE_TAG} and git am the series.
  switch-kernel [<rel>] [--reboot]
                  Queue one-shot next-boot kernel (no arg: list installed kernels).
EOF
    exit 1
}

case "${1:-}" in
    install-host)  shift; do_install_host   "$@" ;;
    guest)         shift; do_guest          "$@" ;;
    oracle-guest)  shift; do_oracle_guest   "$@" ;;
    guest-raw)     do_guest_raw ;;
    guest-stop)    do_guest_stop ;;
    ssh)           shift; do_ssh            "$@" ;;
    scp)           shift; do_scp            "$@" ;;
    phys-base)     do_phys_base ;;
    gen-patch)     do_gen_patch ;;
    apply-patches) do_apply_patches ;;
    switch-kernel) shift; do_switch_kernel  "$@" ;;
    profile)       shift; exec "$SCRIPT_DIR/tagprobe.sh" profile "$@" ;;
    lab)           shift; exec "$SCRIPT_DIR/tagprobe.sh" lab     "$@" ;;
    labpy)         shift; do_lab            "$@" ;;
    *)             usage ;;
esac
