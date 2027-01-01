set -euo pipefail
export CARGO_TARGET_DIR="$RUNNER_TEMP/objects"
result="$GITHUB_WORKSPACE/logs"
mkdir -p "$result"
cp "$RUNNER_TEMP/adapter" "$result"
git rev-parse HEAD | tee "$result/head"
test "$(git rev-parse HEAD:rust/render/window_shots/records.rs)" = f4f1633f2605dc7a7014d2b1e29d757b230b13ab
test "$(git rev-parse HEAD:rust/runtime/src/display/shader.rs)" = e7c55c98240afc32c63159f8d40273b4085d55c5
git apply --check ../qa/grid.patch
git apply ../qa/grid.patch
python3 -B ../qa/observe.py
git diff --stat HEAD
git diff HEAD > "$result/tests-only.patch"
command=(cargo test --locked --manifest-path Devkit/gpui/Cargo.toml -p loom-gpui --features capture --lib)
if ! "${command[@]}" --no-run > "$RUNNER_TEMP/build.log" 2>&1; then
    tail -62 "$RUNNER_TEMP/build.log" | tee "$result/compile.txt"; exit 1
fi
tail -6 "$RUNNER_TEMP/build.log"
export LOOM_RENDER_OUT="$RUNNER_TEMP/shots"
mkdir -p "$LOOM_RENDER_OUT"
code=0
timeout -k 15 5m xvfb-run -a "${command[@]}" -- window_shots::records:: --test-threads=1 --nocapture > "$result/tests.log" 2>&1 || code=$?
grep -E '^(running [0-9]+ tests|test |error|thread |test result:|OBSERVE|assertion| +left| +right)' "$result/tests.log" |tail -45
test "$(grep -c OBSERVE "$result/tests.log")" = 8
grep 'test .*grid_cells_sample_their_own_region ' "$result/tests.log"
test "$(git diff --name-only HEAD)" = rust/render/window_shots/records.rs
git diff HEAD | cmp - "$result/tests-only.patch"
git restore --source=HEAD --worktree -- rust/render/window_shots/records.rs
git diff --exit-code HEAD
exit "$code"
