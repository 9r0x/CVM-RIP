#!/usr/bin/env bash
set -euo pipefail

source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/../../common/fault-inject/lib.sh"

EXP_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
EXP_NAME="$(basename "$EXP_DIR")"
G_EXP="$G_FI/$EXP_NAME"

TARGETS_1="${TARGETS_1:-1 3 5 7 9}"
TARGETS_2="${TARGETS_2:-0 2 4 6 8}"

BLOCK_SIZE=4096

fi_init "$EXP_DIR" 0

plant_shards() {
    phase "planting clean class-sharded MNIST on $G_MNT"
    gssh "rm -f $G_MNT/class_*.bin; cd $G_EXP && python3 model.py plant"
}

run_train() {
    gssh "cd $G_EXP && EPOCHS=${EPOCHS:-12} python3 train.py"
}

corrupt_class_scan() {
    local c="$1" target="$G_MNT/class_${c}.bin"
    local size; size="$(gssh "stat -c %s '$target'")"
    local nblocks=$(( (size + BLOCK_SIZE - 1) / BLOCK_SIZE ))
    local nextents; nextents="$(gssh "filefrag '$target' | awk '{print \$2}'")"
    [ "$nextents" = 1 ] || die "class $c shard spans $nextents extents; corrupt_class_scan assumes one (re-derive per-extent via filefrag -e)"
    read first_blk _ < <(g_find_lba "$target" 0)
    note "class $c: $target is $size bytes ($nblocks blocks starting at $first_blk)" >&2
    echo "$c $first_blk $nblocks"
}

corrupt_classes() {
    local scans=() c first_blk nblocks i
    for c in "$@"; do scans+=("$(corrupt_class_scan "$c")"); done
    fi_close
    for line in "${scans[@]}"; do
        read c first_blk nblocks <<<"$line"
        for ((i = 0; i < nblocks; i++)); do
            host_discard "$((first_blk + i))" 0 "$BLOCK_SIZE"
        done
    done
}

plant_shards
phase "baseline: train on clean shards"
run_train | tee /tmp/o-poison-baseline.out
BASELINE="$(grep -E 'per_class_acc|overall_acc' /tmp/o-poison-baseline.out | tr '\n' ' ')"
note "baseline: ${BASELINE:-<not captured>}"

first_target="$(awk '{print $1}' <<<"$TARGETS_1")"
phase "PHASE 1 (DETECTION): stale-tag one block of class_${first_target}.bin -> expect EIO"
read lba off < <(g_find_lba "$G_MNT/class_${first_target}.bin" 0)
fi_close
host_corrupt_only "$lba" "$off" deadbeefdeadbeef
fi_setup

if gssh "cd $G_EXP && EPOCHS=${EPOCHS:-12} python3 train.py"; then
    warn "train.py SUCCEEDED unexpectedly -- dm-integrity did NOT reject the stale block!"
else
    note "DETECTION confirmed: train.py exited nonzero -- dm-integrity returned EIO."
fi

phase "PHASE 2a (BYPASS): re-plant clean shards, poison classes: $TARGETS_1"
plant_shards
corrupt_classes $TARGETS_1
fi_setup

phase "victim trains on shards with {$TARGETS_1} poisoned"
run_train | tee /tmp/o-poison-round1.out
ROUND1="$(grep -E 'per_class_acc|overall_acc' /tmp/o-poison-round1.out | tr '\n' ' ')"
note "poisoned {$TARGETS_1}: ${ROUND1:-<not captured>}"

phase "PHASE 2b (BYPASS): re-plant clean shards, poison classes: $TARGETS_2"
plant_shards
corrupt_classes $TARGETS_2
fi_setup

phase "victim trains on shards with {$TARGETS_2} poisoned"
run_train | tee /tmp/o-poison-round2.out
ROUND2="$(grep -E 'per_class_acc|overall_acc' /tmp/o-poison-round2.out | tr '\n' ' ')"
note "poisoned {$TARGETS_2}: ${ROUND2:-<not captured>}"

phase "RESULT -- o-train-poison-class"
note "baseline             : ${BASELINE:-<not captured>}"
note "poisoned {$TARGETS_1} : ${ROUND1:-<not captured>}"
note "poisoned {$TARGETS_2} : ${ROUND2:-<not captured>}"
note "PASS criteria: (1) DETECTION = train.py EIO under the stale tag;"
note "               (2) each BYPASS round succeeds AND per-class accuracy"
note "                   collapses to ~chance ONLY for the targeted classes,"
note "                   while every other class stays near baseline."
note "The host chooses WHICH digits fail for free, by choosing which public"
note "class-shard file(s) it corrupts -- no chosen-plaintext, no output"
note "oracle: pure location control under AES-XTS."
