#!/bin/bash
set -euo pipefail
checks="$(cd "$(dirname "$0")" && pwd)"
test ! -e .git
test -f Package.swift
test -d Tests/LoomUITests
bash "$checks/isolate.sh"
pages=Tests/LoomUITests/RustPageChangeTests.swift
suite=OpacityTests/RustPageChangeTests.swift
cat "$checks/OpacityPixels.swift" >> "$suite"

# Run the proposed repository regression alongside the unchanged test, on both builds.
stage="$(mktemp -d)"
trap 'rm -rf "$stage"' EXIT
mkdir -p "$stage/Tests/LoomUITests"
cp "$pages" "$stage/$pages"
testpatch=row-test.patch
helper=publish
if [ -f "$checks/row-only.patch" ]; then
  testpatch=row-only.patch
  helper=set
fi
(cd "$stage" && git apply --no-index --whitespace=error "$checks/$testpatch")
{
  printf '\n#if DEBUG && os(macOS)\nextension RustPageChangeTests {\n'
  grep -F "    private func $helper(_ name: String, _ value: Value, in view: LoomView)" "$stage/$pages"
  sed -n '/^    func testConditionalMediaOnlyNeedsAHostWhenItsRustRowAppears()/,/^    }$/p' "$stage/$pages" |
    sed 's/testConditionalMediaOnlyNeedsAHostWhenItsRustRowAppears/testQAPixelsUpdatedControl/'
  printf '}\n#endif\n'
} >> "$suite"
test "$(grep -c '^    func test' "$suite")" = 10
test "$(grep -c "^    private func $helper(" "$suite")" = 1
if [ "$#" = 1 ] && [ "$1" = --prepare-only ]; then exit 0; fi

out="$RUNNER_TEMP/opacity"
mkdir "$out"
export LOOM_RUST_LIBRARY="$PWD/rust/target/release" LOOM_PHYSICS_LIBRARY="$PWD/rust/target/release"
modes=(before)
if [ -f "$checks/complete.patch" ]; then
  git apply --no-index --whitespace=error --check "$checks/complete.patch"
  modes+=(after)
fi
for mode in "${modes[@]}"; do
  if [ "$mode" = after ]; then git apply --no-index --whitespace=error "$checks/complete.patch"; fi
  bash Scripts/build-rust.sh
  bash Scripts/build-rust.sh --check
  export QA_PIXEL_DIR="$out/$mode"
  mkdir "$QA_PIXEL_DIR"
  log="$out/$mode.log"
  status=0
  swift test --scratch-path "$RUNNER_TEMP/swift-$mode" -j 4 -Xswiftc -gnone \
    -Xswiftc -target -Xswiftc x86_64-apple-macosx14.0 --filter RustPageChangeTests \
    > "$log" 2>&1 || status=$?
  echo "$status" > "$out/$mode.status"
  echo "$mode exit $status"
  grep -E '^QA-RGBA |^QA-LIST |Test Case .* (passed|failed)|error:' "$log" | cut -c1-300 | tail -160 || true
  tail -6 "$log"
done
for mode in "${modes[@]}"; do
  log="$out/$mode.log"
  test "$(grep -Ec 'Test Case .* (passed|failed)' "$log")" = 10
  grep -Eq 'Test Case .*testConditionalMediaOnlyNeedsAHostWhenItsRustRowAppears.*passed' "$log"
  grep -Eq 'Test Case .*testAViewOfTheAppTakesItsOwnOpacityOnceAsInSwift.*passed' "$log"
  test "$(grep -c '^QA-LIST rows=' "$log")" = 24
  grep '^QA-RGBA ' "$log" > "$out/$mode.frames"
  test "$(wc -l < "$out/$mode.frames")" -eq 100
  test "$(find "$out/$mode" -name '*.png' | wc -l)" -eq 168
  if grep 'path=ordinary' "$out/$mode.frames" | grep -v 'different=0$'; then
    echo "$mode ordinary Media differs from direct AppKit reference"
    exit 1
  fi
done
grep -Eq 'QA-RGBA independent-own scale=1 path=list .*different=1536$' "$out/before.frames"
grep -Eq 'QA-RGBA reader-swipe scale=1 path=list .*different=256$' "$out/before.frames"
grep -Eq 'Test Case .*testQAPixelsUpdatedControl.*failed' "$out/before.log"
if [ -f "$checks/complete.patch" ]; then exit "$(cat "$out/after.status")"; fi
exit "$(cat "$out/before.status")"
