#!/usr/bin/env bash
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RESULTS="$ROOT/results"
ALL="d1 d2 d3 i1 i2 i3 c1 c2 c3 case1 case2 case3"

D2_ARGS="--reps 8 --bits 20 24 32 --cores 1 4 --rate-seconds 1.0"

usage() {
  cat <<'EOF'
Usage: ./run.sh <item> [<item> ...]   run one or more items
       ./run.sh full                  run every item, in order
       ./run.sh list                  list the items without running them
       ./run.sh -h                    this help

Items: d1 d2 d3  i1 i2 i3  c1 c2 c3  case1 case2 case3
EOF
}

if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then
  B=$'\e[1m'; G=$'\e[32m'; R=$'\e[31m'; Y=$'\e[33m'; C=$'\e[36m'; DIM=$'\e[2m'; Z=$'\e[0m'
else B= G= R= Y= C= DIM= Z=; fi

have()    { command -v "$1" >/dev/null 2>&1; }
have_py() { python3 -c "import $1" >/dev/null 2>&1; }

LIST=0
L=() S=() N=()
record() { L+=("$1"); S+=("$2"); N+=("${3:-}"); }

do_step() {
  local label="$1" logname="$2" log="$RESULTS/$2"; shift 2; [ "$1" = "--" ] && shift
  printf '\n%s> %s%s\n' "$B" "$label" "$Z"
  if [ "$LIST" = 1 ]; then printf '  %s(would run)%s\n' "$DIM" "$Z"; record "$label" PLAN; return; fi
  local t0 t1; t0=$SECONDS
  if "$@" >"$log" 2>&1; then
    t1=$((SECONDS - t0))
    printf '  %sPASS%s  %s(%ss, log: results/%s)%s\n' "$G" "$Z" "$DIM" "$t1" "$logname" "$Z"
    record "$label" PASS
  else
    local rc=$?; t1=$((SECONDS - t0))
    printf '  %sFAIL%s  rc=%d %s(%ss, log: results/%s)%s\n' "$R" "$Z" "$rc" "$DIM" "$t1" "$logname" "$Z"
    tail -n 12 "$log" | sed "s/^/    ${DIM}| /;s/$/${Z}/"
    record "$label" FAIL "rc=$rc"
  fi
}
skip_step() {
  printf '\n%s> %s%s\n  %sSKIP%s  %s\n' "$B" "$1" "$Z" "$Y" "$Z" "$2"
  record "$1" SKIP "$2"
}
info_step() {
  printf '\n%s> %s%s\n  %sINFO%s  %s\n        %s%s%s\n' "$B" "$1" "$Z" "$C" "$Z" "$2" "$DIM" "$3" "$Z"
  record "$1" INFO "$2"
}

item_d1() {
  info_step "D1  Incomplete Default Protection" "src/claims/d1-incomplete-protection" \
    "design-level claim, no code lab -- survey of default storage configurations (tab:defaults) in README.md"
}

item_d2() {
  do_step "D2  rate ceiling + birthday validation (tab:rate, tab:bday)" d2-measure.log -- \
    bash -c "cd '$ROOT/src/claims/d2-nonce-lifetime' && python3 measure_collision.py $D2_ARGS --json '$RESULTS/d2-measure.json'"
  if have_py matplotlib && have_py numpy; then
    do_step "D2  projection plots (fig:colltime, fig:colltime-entropy)" d2-plots.log -- \
      bash -c "cd '$ROOT/src/claims/d2-nonce-lifetime' && python3 plot_collision_time_split.py"
  else
    skip_step "D2  projection plots (fig:colltime, fig:colltime-entropy)" "needs python3 -m pip install numpy matplotlib"
  fi
  if have_py cryptography; then
    head -c 32 /dev/urandom > "$RESULTS/k-key.bin"
    do_step "D2  forgery under nonce reuse (fig:collision)" d2-forgery.log -- \
      bash -c "cd '$ROOT/src/claims/d2-nonce-lifetime' && python3 forgery.py '$RESULTS/k-key.bin' /usr/bin/python3"
    do_step "D2  nonce birthday timeline + scaled break (fig:colltime)" d2-birthday.log -- \
      bash -c "cd '$ROOT/src/claims/d2-nonce-lifetime' && python3 birthday.py '$RESULTS/k-key.bin' 6600000 'default ceiling estimate'"
  else
    skip_step "D2  forgery under nonce reuse (fig:collision)" "needs python3 -m pip install cryptography"
    skip_step "D2  nonce birthday timeline + scaled break (fig:colltime)" "needs python3 -m pip install cryptography"
  fi
}

item_d3() {
  info_step "D3  XTS as an Impact Amplifier" "src/claims/d3-xts-amplifier -> src/casestudies/2-model-poisoning" \
    "demonstrated by Case 2 (symlink); run 'case2' to reproduce the MNIST figure (fig:mnist)"
}

item_i1() {
  info_step "I1  tag-compare timing oracle (NPFSM)" "src/claims/i1-timing-oracle" \
    "needs a patched SEV-SNP host kernel + AMD PMU; contains host-/guest-kernel patches, the npfsm module, userland probes, tools/"
}

item_i2() {
  if [ "$LIST" = 1 ] || { [ "$ROOT_OK" = 1 ] && have integritysetup && have losetup; }; then
    do_step "I2  superblock tag-size downgrade (tab:impl)" i2-poc.log -- \
      bash -c "cd '$ROOT/src/claims/i2-superblock-downgrade' && python3 poc.py"
    do_step "I2  downgrade vs. authenticated superblock (poc_hardened)" i2-hardened.log -- \
      bash -c "cd '$ROOT/src/claims/i2-superblock-downgrade' && python3 poc_hardened.py"
  else
    skip_step "I2  superblock tag-size downgrade (tab:impl)" "$ROOT_REASON"
    skip_step "I2  downgrade vs. authenticated superblock (poc_hardened)" "$ROOT_REASON"
  fi
}

item_i3() {
  if [ "$LIST" = 1 ] || { [ "$ROOT_OK" = 1 ] && have integritysetup && have losetup; }; then
    do_step "I3  discard-filler bypass (tab:impl)" i3-poc.log -- \
      bash -c "cd '$ROOT/src/claims/i3-discard-filler' && python3 poc.py"
  else
    skip_step "I3  discard-filler bypass (tab:impl)" "$ROOT_REASON"
  fi
}

item_c1() {
  info_step "C1  Ceding Control" "src/claims/c1-ceding-control -> src/casestudies/3-boot-recovery" \
    "demonstrated by the boot key-recovery case study (symlink); needs SEV-SNP/TDX/KVM+swtpm; run 'case3'"
}

item_c2() {
  info_step "C2  Leaking Secrets" "src/claims/c2-leaking-secrets -> src/casestudies/3-boot-recovery" \
    "demonstrated by the boot key-recovery case study (symlink); needs SEV-SNP/TDX/KVM+swtpm; run 'case3'"
}

item_c3() {
  if ! make -C "$ROOT/src/claims/c3-fail-open/common" >"$RESULTS/c3-build.log" 2>&1; then
    skip_step "C3  fail-open userspace survey (tab:failopen)" "make -C src/claims/c3-fail-open/common failed (see results/c3-build.log)"
    return
  fi
  local us_cases=(
    "01-line-readers/glibc-stdio:cc"
    "01-line-readers/cpp-getline:c++"
    "01-line-readers/go-bufio-scanner:go"
    "02-metadata-guards/py-configparser:python3"
    "02-metadata-guards/py-ospath-exists:python3"
    "03-directory-enum/perl-readdir:perl"
    "03-directory-enum/py-oswalk:python3"
    "03-directory-enum/py-glob:python3"
  )
  local entry dir need label log
  for entry in "${us_cases[@]}"; do
    dir="${entry%%:*}"; need="${entry##*:}"
    label="C3  fail-open: $dir"
    log="c3-$(echo "$dir" | tr '/' '-').log"
    if have "$need"; then
      do_step "$label" "$log" -- bash "$ROOT/src/claims/c3-fail-open/$dir/run.sh"
    else
      skip_step "$label" "needs $need"
    fi
  done
}

item_case1() {
  info_step "Case 1  standalone SSH authorized_keys injection" "src/casestudies/1-standalone-ssh" \
    "needs a Linux guest VM (boot via src/common/run.sh guest); contains run.sh, setup-int.sh"
}

item_case2() {
  if have_py numpy && have_py matplotlib; then
    do_step "Case 2  MNIST model poisoning figure (fig:mnist)" case-mnist.log -- \
      bash -c "cd '$ROOT/src/casestudies/2-model-poisoning' && python3 plot_mnist.py"
  else
    skip_step "Case 2  MNIST model poisoning figure (fig:mnist)" "needs python3 -m pip install numpy matplotlib"
  fi
}

item_case3() {
  info_step "Case 3  boot key-recovery" "src/casestudies/3-boot-recovery" \
    "needs AMD SEV-SNP / Intel TDX / KVM+swtpm; contains the format-patch series + README.md for cczoo-private, cosmian_vm-private, sev-guest-private"
}

[ "$#" -eq 0 ] && { usage; exit 2; }

SEL=()
for a in "$@"; do
  case "$a" in
    -h|--help)     usage; exit 0 ;;
    list|--list)   LIST=1 ;;
    full|all)      for i in $ALL; do SEL+=("$i"); done ;;
    d1|d2|d3|i1|i2|i3|c1|c2|c3|case1|case2|case3) SEL+=("$a") ;;
    *) echo "unknown item: '$a' (try: ./run.sh -h)" >&2; exit 2 ;;
  esac
done
if [ "$LIST" = 1 ] && [ "${#SEL[@]}" -eq 0 ]; then for i in $ALL; do SEL+=("$i"); done; fi
[ "${#SEL[@]}" -eq 0 ] && { usage; exit 2; }

mkdir -p "$RESULTS"

ROOT_OK=0
ROOT_REASON="needs sudo + integritysetup + losetup"
needs_root=0
for it in "${SEL[@]}"; do case "$it" in i2|i3) needs_root=1;; esac; done
if [ "$needs_root" = 1 ] && [ "$LIST" = 0 ]; then
  if ! { have integritysetup && have losetup; }; then
    ROOT_REASON="needs integritysetup + losetup (not installed)"
  else
    if sudo -n true 2>/dev/null; then ROOT_OK=1
    elif [ -t 0 ]; then
      echo "${DIM}I2/I3 use loop devices and need sudo. Caching credentials...${Z}"
      sudo -v 2>/dev/null && sudo -n true 2>/dev/null && ROOT_OK=1
    fi
    [ "$ROOT_OK" = 0 ] && ROOT_REASON="no sudo (run as a user with sudo)"
  fi
fi

echo "${B}Rest in Peace -- reproduction${Z}"
echo "${DIM}repo: $ROOT${Z}"
[ "$LIST" = 1 ] && echo "${DIM}mode: list (nothing is executed)${Z}"

for it in "${SEL[@]}"; do "item_$it"; done

echo
echo "${B}================ summary ================${Z}"
pass=0 fail=0 skip=0 info=0 plan=0
for i in "${!L[@]}"; do
  case "${S[$i]}" in
    PASS) c="$G" pass=$((pass+1));;
    FAIL) c="$R" fail=$((fail+1));;
    SKIP) c="$Y" skip=$((skip+1));;
    INFO) c="$C" info=$((info+1));;
    PLAN) c="$DIM" plan=$((plan+1));;
  esac
  note=""; [ -n "${N[$i]}" ] && note="  ${DIM}${N[$i]}${Z}"
  printf '  %s%-4s%s %s%s\n' "$c" "${S[$i]}" "$Z" "${L[$i]}" "$note"
done
echo "${B}----------------------------------------${Z}"
if [ "$LIST" = 1 ]; then
  echo "  ${plan} runnable, ${info} info-only. Drop 'list' to run."
  exit 0
fi
echo "  ${G}${pass} passed${Z}, ${R}${fail} failed${Z}, ${Y}${skip} skipped${Z}, ${C}${info} info${Z}   (logs in results/)"
exit "$fail"
