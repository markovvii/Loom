set -euo pipefail
export CARGO_TARGET_DIR="$RUNNER_TEMP/objects"
result="$GITHUB_WORKSPACE/logs"
mkdir -p "$result"
cp "$RUNNER_TEMP/adapter" "$result"
test "$(git rev-parse HEAD)" = "$REF"
echo "$DIGEST  ../qa/update.patch" | sha256sum --check
f=rust/render/window_shots/records.rs
for stage in before after; do
    if [[ "$stage" = after ]]; then
        git apply --index --whitespace=error ../qa/update.patch
        test "$(git write-tree)" = "$AFTER"
        export CHECK_CELLS=1
    fi
    export LOOM_RENDER_OUT="$result/$stage"
    cat ../qa/card.rs >> "$f"
    code=0
    timeout -k 15 18m xvfb-run -a cargo test --locked --manifest-path Devkit/gpui/Cargo.toml -p loom-gpui --features capture --lib -- show_the_eight_regions_of_a_sheet --test-threads=1 --nocapture > "$result/$stage.log" 2>&1 || code=$?
    git restore --worktree -- "$f"
    git diff --exit-code
    tail -29 "$result/$stage.log" | cut -c1-179
    test "$code" = 0
    test "$(find "$LOOM_RENDER_OUT" -name '*.png'|wc -l)" = 18
done
for image in "$result/before"/whole-*.png; do cmp -s "$image" "$result/after/$(basename "$image")"; done
for image in "$result/after"/atlas-*.png; do cmp -s "$image" "$result/after/$(basename "$image"|sed s/atlas/tiles/)"; done
