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
test "$system" = mac
run library bash Scripts/build-rust.sh || exit 1
bash Scripts/build-rust.sh --check
grep -qF ".macOS(.v10_13)" Package.swift
sed -i "" "s/\.macOS(\.v10_13)/.macOS(.v14)/" Package.swift
grep -qF ".macOS(.v14)" Package.swift
git diff -- Package.swift
run target swift build --target LoomUI --jobs 3 || failed=1
run tests swift test --jobs 3 --filter "Shader|SoftwarePass|EffectPass|TextureSpec" || failed=1
git restore --worktree -- Package.swift
git diff --exit-code
df -h .
exit "$failed"
