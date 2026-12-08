#!/usr/bin/env bash
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RESULTS="$ROOT/results"
COMMON="$ROOT/src/common"
CLAIMS="$ROOT/src/claims"
CASES="$ROOT/src/casestudies"
ALL="d1 d2 d3 i1 i2 i3 c1 c2 c3 case1 case2 case3 case4"
FI_PRIMITIVE="${FI_PRIMITIVE:-i3}"
GUEST_NEEDED="needs the guest VM (src/common/run.sh guest)"

usage() {
  cat <<'EOF'
Usage: ./run.sh <item> [<item> ...]   run one or more items
       ./run.sh full                  run every item, in order
       ./run.sh list                  list the items without running them

Items: d1 d2 d3  i1 i2 i3  c1 c2 c3  case1 case2 case3 case4

Env:   FI_PRIMITIVE=i1|i2|i3   integrity bypass used by the case studies (default i3)

FI_PRIMITIVE=i1 uses the timing oracle when the SEV-SNP guest of
src/claims/i1-timing-oracle runs on this host; otherwise it computes the tag offline.

With a guest running (src/common/run.sh guest), case1 and case2 also run their
attacks inside it and c3 adds the pam_listfile login; otherwise those steps are info.
EOF
}

has() { command -v "$1" >/dev/null 2>&1; }
has_module() { python3 -c "import $1" >/dev/null 2>&1; }
claim() { python3 "$CLAIMS/$1"; }

LIST=0
LABELS=() STATUSES=() NOTES=()

run_step() {
  local label="$1" logname="$2" log="$RESULTS/$2" t0 rc=0
  shift 2
  [ "$1" = "--" ] && shift
  printf '\n> %s\n' "$label"
  if [ "$LIST" = 1 ]; then LABELS+=("$label"); STATUSES+=(PLAN); NOTES+=(""); return; fi
  t0=$SECONDS
  "$@" >"$log" 2>&1 || rc=$?
  LABELS+=("$label")
  if [ "$rc" = 0 ]; then
    printf '  PASS  %ss, results/%s\n' "$((SECONDS - t0))" "$logname"
    STATUSES+=(PASS); NOTES+=("")
  else
    printf '  FAIL  rc=%d (%ss), results/%s\n' "$rc" "$((SECONDS - t0))" "$logname"
    tail -n 8 "$log" | sed 's/^/    | /'
    STATUSES+=(FAIL); NOTES+=("")
  fi
}

skip_step() { printf '\n> %s\n  SKIP  %s\n' "$1" "$2"; LABELS+=("$1"); STATUSES+=(SKIP); NOTES+=("$2"); }
info_step() { printf '\n> %s\n  INFO  %s\n' "$1" "$2"; LABELS+=("$1"); STATUSES+=(INFO); NOTES+=("$2"); }

item_d1() {
  local label="D1  replay of an old data/tag pair"
  if [ "$LIST" = 1 ] || { [ "$SUDO_OK" = 1 ] && has integritysetup && has mkfs.ext4 && has filefrag; }; then
    run_step "$label" d1-replay.log -- claim d1-incomplete-protection/poc.py
  else
    skip_step "$label" "$SUDO_REASON"
  fi
}

item_d2() {
  local rate="D2  IV generation rate (tab:rate)" forgery="D2  forgery under nonce reuse (fig:collision)"
  local birthday="D2  birthday check (tab:bday)" plots="D2  projection plots (fig:colltime)"
  if [ "$LIST" = 1 ] || { [ "$SUDO_OK" = 1 ] && { [ -d "/lib/modules/$(uname -r)/build" ] || sudo test -d "/lib/modules/$(uname -r)/build"; }; }; then
    run_step "$rate" d2-rate.log -- python3 "$CLAIMS/d2-nonce-lifetime/rate.py" "$RESULTS/d2-rate.json"
  else
    skip_step "$rate" "needs sudo and kernel headers (apt install linux-headers-\$(uname -r))"
  fi
  [ -f "$RESULTS/d2-rate.json" ] && D2_RATES="$RESULTS/d2-rate.json"
  run_step "$birthday" d2-birthday.log -- claim d2-nonce-lifetime/birthday.py
  if [ "$LIST" = 1 ] || has_module cryptography; then
    [ "$LIST" = 1 ] || head -c 32 /dev/urandom > "$RESULTS/k-key.bin"
    run_step "$forgery" d2-forgery.log -- \
      python3 "$CLAIMS/d2-nonce-lifetime/forgery.py" "$RESULTS/k-key.bin" /usr/bin/python3
  else
    skip_step "$forgery" "needs the python3 cryptography module"
  fi
  if [ "$LIST" = 1 ] || { has_module matplotlib && has_module numpy; }; then
    run_step "$plots" d2-plots.log -- \
      python3 "$CLAIMS/d2-nonce-lifetime/plot_collision_time_split.py" ${D2_RATES:+"$D2_RATES"}
  else
    skip_step "$plots" "needs the python3 numpy and matplotlib modules"
  fi
}

item_d3() {
  local label="D3  one XTS block stays within 16 bytes (bypass=$FI_PRIMITIVE)"
  if [ "$LIST" = 1 ] || { [ "$SUDO_OK" = 1 ] && has integritysetup && has cryptsetup; }; then
    run_step "$label" d3-xts.log -- claim d3-xts-amplifier/poc.py
  else
    skip_step "$label" "$SUDO_REASON"
  fi
}

item_i1() {
  info_step "I1  timing oracle (tab:impl)" "needs an AMD SEV-SNP host (src/claims/i1-timing-oracle)"
}

item_i2() {
  local label="I2  superblock downgrade: tag size 1, and recalculation on resume"
  if [ "$LIST" = 1 ] || { [ "$SUDO_OK" = 1 ] && has integritysetup; }; then
    run_step "$label" i2-poc.log -- claim i2-superblock-downgrade/poc.py
  else
    skip_step "$label" "$SUDO_REASON"
  fi
}

item_i3() {
  local label="I3  discard-filler tag, no key"
  if [ "$LIST" = 1 ] || { [ "$SUDO_OK" = 1 ] && has integritysetup; }; then
    run_step "$label" i3-poc.log -- claim i3-discard-filler/poc.py
  else
    skip_step "$label" "$SUDO_REASON"
  fi
}

item_c1() {
  local label="C1  root=UUID= substitution"
  if [ "$LIST" != 1 ] && { guest_up && { [ -w /dev/kvm ] || id -nG | tr ' ' '\n' | grep -qx kvm; }; }; then
    run_step "$label" c1-root-substitution.log -- bash "$CLAIMS/c1-ceding-control/run.sh"
  else
    info_step "$label" "$GUEST_NEEDED and KVM"
  fi
}

item_c2() {
  info_step "C2  key recovery from the failed-boot shell" "see case3"
}

item_c3() {
  local c
  local -A TOOL=( [glibc-stdio]=cc [cpp-getline]=c++ [go-bufio-scanner]=go [py-configparser]=python3
                  [py-ospath-exists]=python3 [perl-readdir]=perl [py-oswalk]=python3 [py-glob]=python3 )
  local -A API=( [glibc-stdio]="glibc getline/fgets/fread" [cpp-getline]="C++ std::getline" [go-bufio-scanner]="Go bufio.Scanner"
                 [py-configparser]="configparser.read" [py-ospath-exists]="os.path.exists" [perl-readdir]="Perl readdir"
                 [py-oswalk]="os.walk" [py-glob]="glob.glob" )
  for c in glibc-stdio cpp-getline go-bufio-scanner py-configparser py-ospath-exists perl-readdir py-oswalk py-glob; do
    if [ "$LIST" = 1 ] || { [ "$SUDO_OK" = 1 ] && has integritysetup && has mkfs.ext4 && has debugfs && has "${TOOL[$c]}"; }; then
      run_step "C3  ${API[$c]} on a real dm-integrity EIO" "c3-$c.log" -- python3 "$CLAIMS/c3-fail-open/survey.py" "$c"
    else
      skip_step "C3  ${API[$c]} on a real dm-integrity EIO" "$SUDO_REASON, e2fsprogs and ${TOOL[$c]}"
    fi
  done
  if [ "$LIST" = 1 ] || { [ "$SUDO_OK" = 1 ] && has integritysetup && has mkfs.ext4 && python3 -c "import venv" >/dev/null 2>&1; }; then
    run_step "C3  supervisord on a real dm-integrity EIO" c3-supervisord.log -- python3 "$CLAIMS/c3-fail-open/supervisord.py"
  else
    skip_step "C3  supervisord on a real dm-integrity EIO" "$SUDO_REASON and python3 venv/pip"
  fi
  if [ "$LIST" != 1 ] && guest_up; then
    run_step "C3  pam_listfile on a real dm-integrity EIO, in the guest" c3-pam.log -- bash "$CLAIMS/c3-fail-open/pam.sh"
  else
    info_step "C3  pam_listfile in the guest" "$GUEST_NEEDED"
  fi
}

guest_up() { bash "$COMMON/run.sh" ssh true >/dev/null 2>&1; }
guest_booting() {
  local pid
  read -r pid 2>/dev/null <"${GUEST_HOME:-$COMMON}/build/vm/guest.pid" && [ -n "$pid" ] && [ -d "/proc/$pid" ] && return 0
  pgrep -f "qemu-system-x86_64.*hostfwd=tcp:[0-9.]*:${QEMU_SSH_PORT:-2222}-:22" >/dev/null
}
wait_guest() {
  local i
  for i in $(seq 1 60); do
    guest_up && return 0
    guest_booting || return 0
    sleep 2
  done
}

item_case1() {
  local label="Case 1  authorized_keys injection (bypass=$FI_PRIMITIVE)"
  if [ "$LIST" != 1 ] && guest_up; then
    run_step "$label" case1-ssh.log -- bash "$CASES/1-standalone-ssh/run.sh"
  else
    info_step "Case 1  authorized_keys injection" "$GUEST_NEEDED"
  fi
}

item_case2() {
  local figure="Case 2  poisoning figure (fig:mnist)"
  local loop="Case 2  poisoning on loop devices (bypass=$FI_PRIMITIVE)"
  local guest="Case 2  poisoning in the guest (bypass=$FI_PRIMITIVE)"
  if [ "$LIST" = 1 ] || { has_module numpy && has_module matplotlib; }; then
    run_step "$figure" case-mnist.log -- bash -c "cd '$CASES/2-model-poisoning' && python3 plot_mnist.py"
  else
    skip_step "$figure" "needs the python3 numpy and matplotlib modules"
  fi
  if [ "$LIST" = 1 ] || { [ "$SUDO_OK" = 1 ] && has_module numpy && has integritysetup && has cryptsetup \
        && has filefrag && has mkfs.ext4; }; then
    run_step "$loop" case2-poison.log -- bash -c "cd '$CASES/2-model-poisoning' && python3 poison-disk.py"
  else
    skip_step "$loop" "$SUDO_REASON, cryptsetup, e2fsprogs and numpy"
  fi
  if [ "$LIST" != 1 ] && guest_up; then
    run_step "$guest" case2-guest.log -- bash "$CASES/2-model-poisoning/run.sh"
  else
    info_step "Case 2  poisoning in the guest" "$GUEST_NEEDED"
  fi
}

item_case3() {
  info_step "Case 3  boot key recovery" "needs SEV-SNP / TDX / KVM+swtpm (src/casestudies/3-boot-recovery)"
}

item_case4() {
  local label="Case 4  admin-flag flip in PostgreSQL + Django"
  local pgbin="${PGBIN:-/usr/lib/postgresql/18/bin}"
  if [ "$LIST" = 1 ] || { [ "$SUDO_OK" = 1 ] && has integritysetup && has cryptsetup && has dmsetup && has filefrag \
        && has fallocate && has rsync && has curl && [ -x "$pgbin/initdb" ] && [ -x "$pgbin/pg_ctl" ] \
        && python3 -c "import venv" >/dev/null 2>&1; }; then
    run_step "$label" case4-admin.log -- bash "$CASES/4-db-privilege-escalation/run.sh"
  else
    skip_step "$label" \
      "$SUDO_REASON, cryptsetup, PostgreSQL 18 binaries (PGBIN=/usr/lib/postgresql/18/bin), python3 venv/pip, rsync, curl"
  fi
}

[ "$#" -eq 0 ] && { usage; exit 2; }

SELECTED=()
for a in "$@"; do
  case "$a" in
    -h|--help) usage; exit 0 ;;
    list|--list) LIST=1 ;;
    full|all) for i in $ALL; do SELECTED+=("$i"); done ;;
    d1|d2|d3|i1|i2|i3|c1|c2|c3|case1|case2|case3|case4) SELECTED+=("$a") ;;
    *) echo "unknown item: '$a' (try: ./run.sh -h)" >&2; exit 2 ;;
  esac
done
case "$FI_PRIMITIVE" in i1|i2|i3) ;; *) echo "FI_PRIMITIVE must be i1, i2 or i3" >&2; exit 2 ;; esac
export FI_PRIMITIVE
if [ "$LIST" = 1 ] && [ "${#SELECTED[@]}" -eq 0 ]; then for i in $ALL; do SELECTED+=("$i"); done; fi
[ "${#SELECTED[@]}" -eq 0 ] && { usage; exit 2; }

mkdir -p "$RESULTS"

SUDO_OK=0
SUDO_REASON="needs sudo"
needs_root=0
for it in "${SELECTED[@]}"; do case "$it" in d1|d2|d3|i2|i3|c3|case2|case4) needs_root=1 ;; esac; done
if [ "$needs_root" = 1 ] && [ "$LIST" = 0 ]; then
  if ! has integritysetup; then
    SUDO_REASON="needs integritysetup + losetup (cryptsetup-bin)"
  elif sudo -n true 2>/dev/null; then
    SUDO_OK=1
  elif [ -t 0 ]; then
    echo "These steps use loop devices and need sudo. Caching credentials..."
    sudo -v 2>/dev/null && sudo -n true 2>/dev/null && SUDO_OK=1
  fi
  [ "$SUDO_OK" = 0 ] && SUDO_REASON="no passwordless sudo"
fi

[ "$LIST" = 0 ] && echo "Rest in Peace -- reproduction"
[ "$LIST" = 0 ] && wait_guest

for it in "${SELECTED[@]}"; do "item_$it"; done

echo
echo "================ summary ================"
pass=0 fail=0 skip=0 info=0 plan=0
for i in "${!LABELS[@]}"; do
  case "${STATUSES[$i]}" in
    PASS) pass=$((pass + 1)) ;;
    FAIL) fail=$((fail + 1)); printf '  FAIL  %s\n' "${LABELS[$i]}" ;;
    SKIP) skip=$((skip + 1)); printf '  SKIP  %s  (%s)\n' "${LABELS[$i]}" "${NOTES[$i]}" ;;
    INFO) info=$((info + 1)); printf '  INFO  %s  (%s)\n' "${LABELS[$i]}" "${NOTES[$i]}" ;;
    PLAN) plan=$((plan + 1)) ;;
  esac
done
echo "----------------------------------------"
if [ "$LIST" = 1 ]; then
  echo "  $plan runnable, $info info-only. Drop 'list' to run."
  exit 0
fi
echo "  $pass passed, $fail failed, $skip skipped, $info info   (logs in results/)"
exit "$fail"
