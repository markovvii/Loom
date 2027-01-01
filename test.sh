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
test "$(git write-tree)" = "$TREE"
if [ "$name" = after ]; then
    git apply --index ../qa/morph.patch
    git diff --cached --stat
    git diff --cached --check
    git diff --cached | bash scripts/unsafe-diff.sh -
    test "$(git write-tree)" = "$AFTER"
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
unset LOOM_PORTABLE
test "$system" = mac
run rules cargo test --manifest-path rust/Cargo.toml --release --locked -p loom-bridge --lib text_morph:: || failed=1
run lint python3 -B tools/lint-bridges --ci || failed=1
run linttest python3 -B tools/test_lint_bridges.py || failed=1
run library bash Scripts/build-rust.sh || exit 1
bash Scripts/build-rust.sh --check
run target swift build --target LoomUI --jobs 3 || failed=1
f=Tests/LoomUITests/TextStreamRouteProbeTests.swift
test ! -e "$f"
cp ../qa/TextStreamRouteProbeTests.swift "$f"
match='TextStreamRouteProbeTests|TextMorphTests|TextKit|TextPath|TextInk|HostText|StreamedText|TextStream|TextAtlasPlan|TextAlongPath|GlyphAtlas|LetterMorph|GlyphPacking|HostInk|HostRuns|TextMorphGlyph|TextGeometry'
if ! run tests swift test --jobs 3 --filter "$match"; then
    log="$logs/$name-tests.log"
    if grep -q 'LayerScrollPhysicsTests.swift:.*error: the compiler is unable to type-check this expression' "$log" && ! grep -E '\.swift:[0-9]+:[0-9]+: error:' "$log" |grep -v 'LayerScrollPhysicsTests.swift:' > "$logs/$name-other-errors.txt"; then
        echo 'The Intel compiler could not infer the result of the scroll test filter. Retry with an explicit row and return type on the test runner.'
        file=Tests/LoomUITests/LayerScrollPhysicsTests.swift
        python3 - "$file" <<'PY'
from pathlib import Path
import sys
p=Path(sys.argv[1])
a='        let passed = (12..<end).filter { plan.time(reaching: Double($0 * 100 + 100)) - plan.time(reaching: Double($0 * 100 - 400)) < 0.09 }'
b='''        let passed: [Int] = (12..<end).filter { (row: Int) -> Bool in
            let y = row * 100
            let finish = plan.time(reaching: Double(y + 100))
            let first = plan.time(reaching: Double(y - 400))
            return finish - first < 0.09
        }'''
s=p.read_text()
assert s.count(a)==1
p.write_text(s.replace(a,b))
PY
        git diff -- "$file"
        run typed swift test --jobs 3 --filter "$match" || failed=1
        git restore --worktree -- "$file"
    else
        failed=1
    fi
fi
grep -h 'STREAM-ROUTE ' "$logs/"*.log |tail -55 || true
git diff --exit-code
df -h .
exit "$failed"
