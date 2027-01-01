set -euo pipefail
export CARGO_TARGET_DIR="$RUNNER_TEMP/objects"
export CARGO_PROFILE_RELEASE_DEBUG=0
export CARGO_BUILD_JOBS=4
export CARGO_TERM_COLOR=never
result="$GITHUB_WORKSPACE/logs"
mkdir -p "$result"
test "$(git rev-parse HEAD)" = "$REF"
test "$(git write-tree)" = "$TREE"
echo "$DIGEST  ../qa/update.patch" | sha256sum --check
rustup default stable
rustc -Vv
lscpu|grep -E 'Model name|CPU.s.|L1d'|head -4
f=rust/bridge/src/mac_display/shader_tests.rs
make () {
    local state=$1
    cat ../qa/timing.rs >> "$f"
    cargo test -p loom-bridge --locked --release --lib --manifest-path rust/Cargo.toml --no-run --message-format json > "$result/$state.json" 2> "$result/$state.log" || { grep -i -m4 'error' "$result/$state.json" | cut -c1-384;tail -12 "$result/$state.log"; exit 1; }
    src=$(jq -r 'select(.reason=="compiler-artifact" and .executable!=null)|.executable' "$result/$state.json")
    test -x "$src"
    cp "$src" "$RUNNER_TEMP/$state"
    git restore --worktree -- "$f"
    git diff --exit-code
}
make before
git apply --index --whitespace=error ../qa/update.patch
test "$(git write-tree)" = "$AFTER"
make after
cd rust/bridge
core=$(python3 -B -c "import os;print(min(os.sched_getaffinity(0)))")
for i in {1..20};do
  if [[ $((i%2)) = 0 ]];then order='after before'; else order='before after';fi
  for phase in $order;do
    taskset -c "$core" "$RUNNER_TEMP/$phase" measure_shader_records_for_9047 --nocapture --test-threads=1 > "$result/$phase.$i.txt" 2>&1 || { tail -18 "$result/$phase.$i.txt"|cut -c1-245;exit 1; }
    test "$(grep -c 'SAMPLE ' "$result/$phase.$i.txt")" -eq 8
    echo "$phase: $i" 
  done
done
python3 -B ../../../qa/summary.py "$result" |tee "$result/summary.txt"
