#!/usr/bin/env bash
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/../../common/fault-inject/lib.sh"
EXP_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TARGETS_1="${TARGETS_1:-1 3 5 7 9}"
TARGETS_2="${TARGETS_2:-0 2 4 6 8}"
IMAGES_PER_CLASS="${IMAGES_PER_CLASS:-$([ "$FI_PRIMITIVE" = i1 ] && [ "$I1_ORACLE" = 1 ] && echo 2 || echo 0)}"
STAGED_FILES=("$EXP_DIR/model.py" "$EXP_DIR/train.py")
[ -f "$EXP_DIR/mnist.npz" ] && STAGED_FILES+=("$EXP_DIR/mnist.npz")

train() { gssh "cd $G_FI && TARGETS='$1' EPOCHS=${EPOCHS:-12} python3 train.py"; }
plant() { gssh "rm -f $G_MNT/class_*.bin && cd $G_FI && IMAGES_PER_CLASS='$IMAGES_PER_CLASS' python3 model.py plant"; }

shard_layout() {
    local shard="$G_MNT/class_$1.bin"
    gssh "echo \$(bash $G_FI/find-lba.sh $shard 0 | cut -d' ' -f1) \$(( (\$(stat -c %s $shard) + 4095) / 4096 )) \$(filefrag $shard | awk '{print \$2}')"
}

poison() {
    local class first_block block_count extents blocks=()
    for class in "$@"; do
        read -r first_block block_count extents < <(shard_layout "$class")
        [ "$extents" = 1 ] || { echo "FAIL: class $class shard spans $extents extents" >&2; exit 1; }
        for ((i = 0; i < block_count; i++)); do blocks+=($((first_block + i))); done
    done
    forge_begin
    forge_rand_file <(printf '%s\n' "${blocks[@]}") >/dev/null
    forge_end
    POISONED=${#blocks[@]}
}

fi_init "${STAGED_FILES[@]}"
fi_wipe
fi_setup
fi_fetch_key

echo "case2: bypass $FI_PRIMITIVE"
plant
echo "case2: clean training: $(train "")"

read -r block offset < <(g_find_lba "$G_MNT/class_${TARGETS_1%% *}.bin" 0)
fi_close
host_corrupt "$block" "$offset" deadbeefdeadbeefdeadbeefdeadbeef
fi_setup
if train "" >/dev/null 2>&1; then echo "FAIL: dm-integrity served a stale tag" >&2; exit 1; fi
echo "case2: one shard block corrupted with its stale tag: training failed with EIO"

for targets in "$TARGETS_1" "$TARGETS_2"; do
    plant
    poison $targets
    fi_setup
    echo "case2: poisoned classes $targets ($POISONED blocks): $(train "$targets")"
done
