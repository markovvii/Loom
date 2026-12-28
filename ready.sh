#!/usr/bin/env bash
set -euo pipefail
export PYTHONDONTWRITEBYTECODE=1
test "$GITHUB_REPOSITORY" = markovvii/Loom
test "$(git rev-parse HEAD)" = "$ENGINE"
mkdir -p ../report
echo 'c8f1b065a16e881d1f4137b2f2a8721e67c2dbd2cd63164d7de3a1cff8162566  ../checks/indexed.patch' | sha256sum --check
case "$1" in
before)
  git apply --check --index ../checks/indexed.patch
  git apply --index ../checks/edge-test.patch
  git apply --index ../checks/tests.patch
  git diff --cached --exit-code -- rust/runtime/src
  cp ../checks/measure.rs rust/runtime/examples/measure_more.rs
  cp ../checks/isolatedM2.rs rust/runtime/examples/first_show.rs
  rustc -Vv; uname -a
  ;;
after)
  git apply --reverse --index ../checks/edge-test.patch
  git apply --reverse --index ../checks/tests.patch
  git diff --exit-code HEAD
  git apply --index ../checks/indexed.patch
  git diff --cached --check
  git diff --cached |bash scripts/unsafe-diff.sh -
  git diff --cached --stat
  git apply --index ../checks/tests.patch
  cmp ../checks/measure.rs rust/runtime/examples/measure_more.rs
  ;;
*) exit 2 ;;
esac
cd rust
cargo test --locked --offline -p loom-bridge --lib a_second_target_with_the_same_token_does_not_repeat_a_list_request > "../../report/bridge-$1.log" 2>&1 || { tail -32 "../../report/bridge-$1.log"; exit 1; }
grep -F '1 passed; 0 failed' "../../report/bridge-$1.log"
cargo test --locked --offline --release -p loom-runtime --test load_more
cargo build --offline --locked --release -p loom-runtime --example measure_more --example first_show
suffix=''
if [[ $RUNNER_OS = Windows ]];then suffix='.exe'; fi
cp "target/release/examples/first_show$suffix" "../../phase-$1$suffix"
cp "target/release/examples/measure_more$suffix" "../../$1$suffix"
"../../$1$suffix" 1000 proof 4096
if test "$1" = after;then
  (cd ..; git apply --reverse --index ../checks/tests.patch)
  git diff --cached --exit-code -- bridge
  for area in runtime bridge; do
    code=0
    args=()
    if test "$area" = bridge;then args+=(--lib); fi
    cargo test --offline --locked -p "loom-$area" --no-fail-fast "${args[@]}" --quiet > "../../report/$area.log" 2>&1 || code=$?
    grep -E 'error:|FAILED|panicked at|failed to|^failures:' "../../report/$area.log" | cut -c1-245 |tail -14 || true
    awk '/^test result:/ {ok+=$4;bad+=$6;skip+=$8} END{print "passed",ok,"failed",bad,"ignored",skip}' "../../report/$area.log"
    test "$code" = 0
  done
  cd ../..
  sha256sum "before$suffix" "after$suffix"
  python -Bu checks/bench.py "$suffix"
  python -Bu checks/series.py "$suffix"
fi
