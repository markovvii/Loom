set -euo pipefail
export CARGO_TARGET_DIR="$RUNNER_TEMP/objects"
result="$GITHUB_WORKSPACE/logs"
mkdir -p "$result"
cp "$RUNNER_TEMP/adapter" "$result"
git rev-parse HEAD | tee "$result/head"
echo "$DIGEST  ../qa/update.patch" | sha256sum --check
git apply --index --whitespace=error ../qa/update.patch
git diff --stat --cached
git diff --check --cached
test "$(git write-tree)" = "$AFTER"
git diff --cached | bash scripts/unsafe-diff.sh -
command=(cargo test --locked --manifest-path Devkit/gpui/Cargo.toml -p loom-gpui --features capture --lib)
if ! "${command[@]}" --no-run > "$RUNNER_TEMP/build.log" 2>&1; then
    tail -65 "$RUNNER_TEMP/build.log" | tee "$result/compile.txt"; exit 1
fi
tail -6 "$RUNNER_TEMP/build.log"
export LOOM_RENDER_OUT="$RUNNER_TEMP/shots"
mkdir -p "$LOOM_RENDER_OUT"
run () {
    name="$1"; shift; rc=0
    timeout -k 15 13m xvfb-run -a "${command[@]}" -- "$@" --test-threads=1 > "$result/$name.log" 2>&1 || rc=$?
    grep -E '^(running [0-9]+ tests|test result:|test .* (FAILED|ignored)|test .*grid_cells|test .*a_shader_without|error|thread |assertion| +left| +right)' "$result/$name.log"|cut -c1-202|tail -32
    return "$rc"
}
failed=0
run records window_shots::records:: a_shader_without_its_image_still_draws a_texture_of_a_shot_gets_a_dot || failed=1
grep 'test .*grid_cells_sample_their_own_region ' "$result/records.log"
grep 'test .*a_shader_without_its_image_still_draws ' "$result/records.log"
run shaders window_shots:: shader texture || failed=1
git diff --exit-code
exit "$failed"
