set -euo pipefail
test "$(git rev-parse HEAD)" = "$BASE"
export CARGO_TERM_COLOR=never CARGO_INCREMENTAL=0 CARGO_PROFILE_TEST_DEBUG=0
rustc -Vv
cargo -V
mkdir ../logs
file=Devkit/gpui/src/desktop/pasteboard/board.rs
test "$(git hash-object "$file")" = "$(git rev-parse HEAD:$file)"
cmd=(cargo test --locked --manifest-path Devkit/gpui/Cargo.toml -p loom-gpui --features capture --lib)
runner=()
if [ "$RUNNER_OS" = Linux ]; then
  export XDG_RUNTIME_DIR="$RUNNER_TEMP/desktop"
  mkdir -m700 -p "$XDG_RUNTIME_DIR"
  runner=(xvfb-run -a)
  python3 -B - "$file" <<'PY'
from pathlib import Path
import sys
p=Path(sys.argv[1])
s=p.read_text()
needle='    #[test]\n    fn a_copy_that_fails_keeps_the_previous_contents()'
assert s.count(needle)==1
s=s.replace('        reads: Vec<String>,','        reads: Vec<String>,\n        last_limit: usize,')
s=s.replace('                state.reads.push(format.to_owned());','                state.reads.push(format.to_owned());\n                state.last_limit = limit;')
p.write_text(s.replace(needle,Path('../qa/case.rs').read_text()+needle))
PY
  code=0
  "${runner[@]}" "${cmd[@]}" -- desktop::pasteboard --test-threads=1 > ../logs/before.txt 2>&1 || code=$?
  tail -18 ../logs/before.txt
  git restore --worktree -- "$file"
  test "$code" = 101
  grep -F 'assertion failed: std::ptr::eq' ../logs/before.txt
  grep -E 'test result: FAILED\. [0-9]+ passed; 1 failed;' ../logs/before.txt
  git diff --exit-code
fi
git apply --index --whitespace=error ../qa/share2.patch
git diff --cached --check
test "$(git write-tree)" = "$AFTER_TREE"
"${runner[@]}" "${cmd[@]}" -- desktop::pasteboard --test-threads=1 > ../logs/after.txt 2>&1 || { tail -48 ../logs/after.txt;exit 1; }
tail -14 ../logs/after.txt
grep -E 'test result: ok\. [1-9][0-9]* passed; 0 failed;' ../logs/after.txt
if [ "$RUNNER_OS" = Linux ]; then
  grep -F 'a_local_read_and_the_system_offer_share_the_image ... ok' ../logs/after.txt
  diff -u <(awk '/^test desktop::pasteboard/{print $2}' ../logs/before.txt |sort) <(awk '/^test desktop::pasteboard/{print $2}' ../logs/after.txt|sort)
fi
git status --short