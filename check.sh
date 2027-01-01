set -euo pipefail
export CARGO_TARGET_DIR="$RUNNER_TEMP/objects"
result="$GITHUB_WORKSPACE/logs"
mkdir -p "$result"
cp "$RUNNER_TEMP/adapter" "$result"
git rev-parse HEAD | tee "$result/head"
git apply --index ../qa/cells3.patch
git diff --cached --stat
git diff --cached --check
test "$(git write-tree)" = "56f29dc2d4c39242839e4051b7a94cdd43ff9e4e"
run() {
    local name="$1" code=0
    shift
    echo "$name"
    "$@" > "$result/$name.log" 2>&1 || code=$?
    grep -E '^error|^warning|^test result:|^test .+ FAILED|^OBSERVE|^ *Finished' "$result/$name.log" |tail -35 || true
    if [[ $code != 0 ]]; then
        tail -44 "$result/$name.log" |cut -c1-170
        exit "$code"
    fi
}
if [[ $1 = core ]]; then
    cmd=(cargo test --locked --manifest-path rust/Cargo.toml)
    run libraries "${cmd[@]}" -p loom-runtime -p loom-scene-3d -p loom-render --lib --no-fail-fast
    run reference "${cmd[@]}" -p loom-render --test shader_reference
    run shader-bridge "${cmd[@]}" -p loom-bridge --lib -- shader
else
    command=(cargo test --locked --manifest-path Devkit/gpui/Cargo.toml -p loom-gpui --features capture --lib)
    export LOOM_RENDER_OUT="$RUNNER_TEMP/shots"
    mkdir -p "$LOOM_RENDER_OUT"
    run build "${command[@]}" --no-run
    run precise timeout -k 15 5m xvfb-run -a "${command[@]}" -- window_shots::records:: --test-threads=1
    python3 -B ../qa/observe.py
    run observations timeout -k 15 5m xvfb-run -a "${command[@]}" -- window_shots::records:: --test-threads=1 --nocapture
    test "$(grep -c OBSERVE "$result/observations.log")" = 8
    test "$(git diff --name-only)" = rust/render/window_shots/records.rs
    git restore --worktree -- rust/render/window_shots/records.rs
fi
git diff --exit-code
test "$(git write-tree)" = "56f29dc2d4c39242839e4051b7a94cdd43ff9e4e"
