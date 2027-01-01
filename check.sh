set -euo pipefail
export CARGO_TARGET_DIR="$RUNNER_TEMP/objects"
result="$GITHUB_WORKSPACE/logs"
mkdir -p "$result"
cp "$RUNNER_TEMP/adapter" "$result"
test "$(git rev-parse HEAD)" = "$REF"
echo "$DIGEST  ../qa/update.patch" | sha256sum --check
export LOOM_RENDER_OUT="$RUNNER_TEMP/shots"
mkdir -p "$LOOM_RENDER_OUT"
command=(cargo test --locked --manifest-path Devkit/gpui/Cargo.toml -p loom-gpui --features capture --lib)
run () {
    name="$1"; shift; rc=0
    timeout -k 15 18m xvfb-run -a "${command[@]}" -- "$@" --test-threads=1 > "$result/$name.log" 2>&1 || rc=$?
    grep -E '^(running [0-9]+ tests|test result:|test .* (FAILED|ignored)|test .*grid_cells|test .*a_shader_without|error|thread |assertion| +left| +right)' "$result/$name.log"|cut -c1-202|tail -32 || true
    if [[ $rc != 0 && $rc != 101 ]]; then tail -42 "$result/$name.log" |cut -c1-191; exit "$rc"; fi
    grep '^test result:' "$result/$name.log"
    awk '/^test .* FAILED$/ {print $2}' "$result/$name.log"|sort > "$result/$name.err"
}
run before window_shots:: shader texture a_shader_without_its_image_still_draws
git apply --index --whitespace=error ../qa/update.patch
git diff --stat --cached
git diff --check --cached
test "$(git write-tree)" = "$AFTER"
git diff --cached | bash scripts/unsafe-diff.sh -
run after window_shots:: shader texture a_shader_without_its_image_still_draws
grep 'test .*grid_cells_sample_their_own_region ... ok' "$result/after.log"
grep 'test .*a_shader_without_its_image_still_draws ... ok' "$result/after.log"
diff -u "$result/before.err" "$result/after.err"
if [[ -s "$result/before.err" ]]; then
 echo "::warning::Both revisions report exactly the failures listed below"
 cat "$result/before.err"
fi
git diff --exit-code
