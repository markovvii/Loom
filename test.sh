set -euo pipefail
name=$1
system=$2
root=$GITHUB_WORKSPACE
logs=$root/logs
cd "$root/source"
mkdir -p "$logs"
export CARGO_TERM_COLOR=never
export LOOM_RENDER_OUT="$RUNNER_TEMP/frames/$name"
mkdir -p "$LOOM_RENDER_OUT"
export XDG_RUNTIME_DIR="$RUNNER_TEMP/desktop"
if [ "$system" != mac ]; then
    export VK_ICD_FILENAMES="$(find /usr/share/vulkan/icd.d -name 'lvp*.json' -print -quit)"
    test -f "$VK_ICD_FILENAMES"
    export WGPU_BACKEND=vulkan
fi
if [[ $system = core ]]; then
    compare_lists() {
        local file=rust/render/src/shader_chain.rs
        python3 -B - "$file" <<'PY'
import sys,pathlib
p=pathlib.Path(sys.argv[1])
s=p.read_text()
assert s.rstrip().endswith("}")
p.write_text(s.rstrip()[:-1]+pathlib.Path("../qa/cases.rs").read_text()+"}\n")
PY
        LOOM_WRITE_COMMANDS="$RUNNER_TEMP/$1.bin" cargo test --manifest-path rust/Cargo.toml -p loom-render --locked --lib exact_list_of_shader_commands_for_9047 -- --test-threads=1 --nocapture
        test -s "$RUNNER_TEMP/$1.bin"
        wc -c "$RUNNER_TEMP/$1.bin"
        sha256sum "$RUNNER_TEMP/$1.bin"
        git restore --worktree -- "$file"
    }
    test "$(git write-tree)" = "$TREE"
    compare_lists before
fi
if [ "$name" = after ]; then
    git apply --index ../qa/list.patch
    git diff --cached --stat
    git diff --cached --check
    git diff --cached | bash scripts/unsafe-diff.sh -
    test "$(git write-tree)" = "$AFTER"
else
    test "$(git write-tree)" = "$TREE"
fi
git write-tree |tee "$logs/$name.tree"
run() {
    local step="$1" code=0
    shift
    echo "$name / $step"
    "$@" > "$logs/$name-$step.log" 2>&1 || code=$?
    grep -E '^error|^test result:|^test .+ FAILED|^ *Finished|^Build complete|^Test Suite .+(passed|failed)|^ *Executed' "$logs/$name-$step.log" |tail -14 || true
    if [[ $code != 0 ]]; then
        grep -m8 -E ': error:|^error' "$logs/$name-$step.log" |cut -c1-195 || true
        tail -20 "$logs/$name-$step.log" |cut -c1-174
    fi
    return "$code"
}
failed=0
if [[ $system = core ]]; then
    compare_lists after
    cmp "$RUNNER_TEMP/before.bin" "$RUNNER_TEMP/after.bin"
    run bridges python3 -B tools/lint-bridges --ci || failed=1
    run script python3 -B tools/test_lint_bridges.py || failed=1
    run internal cargo test --manifest-path rust/Cargo.toml --locked -p loom-bridge --lib -- shader --test-threads=2 || failed=1
    run shaders cargo test --manifest-path rust/Cargo.toml --locked -p loom-render -p loom-runtime -p loom-scene-3d --lib -- --test-threads=3 || failed=1
    run render cargo test --manifest-path rust/Cargo.toml --locked -p loom-render --test shader_reference || failed=1
else
  if [[ $system = desktop ]]; then
    export LOOM_HOST_LIBRARY=$PWD/Devkit/gpui/target/release
    export LD_LIBRARY_PATH="$LOOM_HOST_LIBRARY${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
    run host cargo rustc --manifest-path Devkit/gpui/Cargo.toml --release --locked --lib --crate-type cdylib --features capture,loom-bridge/language-server || exit 1
    run desktop xvfb-run -a swift test --package-path Devkit/desktop --jobs 3 --filter 'InstanceRecordTests|ShaderInstanceTests|ShaderFillTests|ShaderPassTests' || failed=1
  else
    run library bash Scripts/build-rust.sh || exit 1
    bash Scripts/build-rust.sh --check
    run target swift build --target LoomUI --jobs 3 || failed=1
    run tests swift test --jobs 3 --filter 'Shader|SoftwarePass|EffectPass|TextureSpec' || failed=1
  fi
fi
git diff --exit-code
df -h .
exit "$failed"
