#!/usr/bin/env bash
set -euo pipefail
mode=$1
test -n "$RUNNER_TEMP"
export LOOM_PORTABLE=1 LOOM_HOST_CAPTURE=1 LOOM_NO_SWIFT_ENGINE=0
case "$mode" in before|after) ;; *) exit 2 ;; esac
export LOOM_RUST_LIBRARY="$PWD/rust/target/release"
export LOOM_PHYSICS_LIBRARY="$LOOM_RUST_LIBRARY"
export LOOM_HOST_LIBRARY="$PWD/Devkit/gpui/target/release"
export LD_LIBRARY_PATH="$LOOM_HOST_LIBRARY:${LD_LIBRARY_PATH:-}"
export XDG_RUNTIME_DIR="$RUNNER_TEMP/desktop"
mkdir -p "$XDG_RUNTIME_DIR"
chmod 700 "$XDG_RUNTIME_DIR"
logs="$RUNNER_TEMP/proof"
mkdir -p "$logs"
build_window_libraries() (
  set -eu
  bash Scripts/build-rust.sh || return 1
  bash Scripts/build-rust.sh --check || return 1
  (cd Devkit/gpui && cargo rustc --release --locked --lib --crate-type cdylib --features capture,runtime-render --message-format=json-render-diagnostics -- -C link-arg=-Wl,-soname,libloom_gpui.so | python3 -B ../desktop/package-library.py libloom_gpui.so) > "$logs/host.path" || return 1
  libdir=$(cat "$logs/host.path")
  if [[ "$libdir" != "$LOOM_HOST_LIBRARY" ]]; then mkdir -p "$LOOM_HOST_LIBRARY"; cp "$libdir/libloom_gpui.so" "$LOOM_HOST_LIBRARY/"; fi
  test -s "$LOOM_HOST_LIBRARY/libloom_gpui.so"
  sha256sum "$LOOM_RUST_LIBRARY/libloom_bridge.a" "$LOOM_HOST_LIBRARY/libloom_gpui.so"
)
if ! build_window_libraries > "$logs/bridge-$mode.log" 2>&1; then
  tail -32 "$logs/bridge-$mode.log"; exit 1
fi
tail -6 "$logs/bridge-$mode.log"
df -h .
cd Devkit/desktop
args=(-c release -Xswiftc -enable-testing --build-system native --disable-sandbox -j 4 -Xswiftc -gnone -Xswiftc -use-ld=lld -Xlinker -z -Xlinker nostart-stop-gc -Xlinker -rpath -Xlinker "$LOOM_HOST_LIBRARY")
if test "$mode" = after && test -f "$logs/exe.path"; then
  old=$(cat "$logs/exe.path")
  test -x "$old"
  # Force SwiftPM to relink the static bridge in this disposable checkout.
  [[ "$old" == "$PWD"/.build/*/*.xctest ]]
  mv "$old" "$(dirname "$old")/unchanged.xctest"
  client="$(dirname "$old")/LoomDesktop"
  if test -f "$client"; then mv "$client" "$RUNNER_TEMP/unchanged-client"; fi
fi
if ! swift build --build-tests "${args[@]}" > "$logs/build-$mode.log" 2>&1; then
  grep -aiE '(:[0-9]+:[0-9]+: error:|^error:|failed to|undefined (symbol|reference)|cannot find )' "$logs/build-$mode.log" |cut -c1-240 |head -24 || true
  tail -18 "$logs/build-$mode.log" |cut -c1-210
  exit 1
fi
bin=$(swift build "${args[@]}" --show-bin-path)
exe=$(find "$bin" -maxdepth 1 -type f ! -name unchanged.xctest -name '*.xctest' |head -1)
test -x "$exe"
printf '%s\n' "$exe" > "$logs/exe.path"
sha256sum "$LOOM_RUST_LIBRARY/libloom_bridge.a" "$LOOM_HOST_LIBRARY/libloom_gpui.so" "$exe" |tee "$logs/$mode.sha256"
ldd "$exe" > "$logs/linked-$mode.log"
grep -E 'swiftCore|loom|not found' "$logs/linked-$mode.log"
grep -Fq "libloom_gpui.so => $LOOM_HOST_LIBRARY/libloom_gpui.so" "$logs/linked-$mode.log"
if grep -q 'not found' "$logs/linked-$mode.log"; then exit 1; fi
export TG_LOOM_SWIFT_OFF=0 TG_RUST_UI=1 TG_RUST_WHEEL=1 TG_RUST_UI_PAGES=1
for path in auto rust; do
  if test "$path" = auto; then export TG_RUST_ONLY=0; else export TG_RUST_ONLY=1; fi
  method=RustHostedAppScrollTests/testReplacingTheOnlyLiveObserverBetweenGestures
  log="$logs/$mode-$path-gesture.log"
  status=0
  timeout -k 15s 110s xvfb-run -a dbus-run-session -- "$exe" "LoomDesktopTests.$method" > "$log" 2>&1 || status=$?
  grep -E 'RULE |REPLACED |error:|Test Case .* (passed|failed)' "$log" | tail -10 | cut -c1-213 || true
  if test "$mode" = before; then
    test "$status" = 1
    grep -Fq 'RULE end=0' "$log"
    test "$(grep -cF 'REPLACED first=[true] second=[false]' "$log")" = 2
    grep -Fq 'XCTAssertNil failed' "$log"
    grep -Fq 'REPLACED first=[true] second=[false]' "$log"
    grep -Fq "Test Case 'RustHostedAppScrollTests.testReplacingTheOnlyLiveObserverBetweenGestures' failed" "$log"
  else
    test "$status" = 0
    grep -Fq 'RULE end=3' "$log"
    test "$(grep -cF 'REPLACED first=[true] second=[true, false]' "$log")" = 2
    grep -Fq 'REPLACED first=[true] second=[true, false]' "$log"
    grep -Fq "Test Case 'RustHostedAppScrollTests.testReplacingTheOnlyLiveObserverBetweenGestures' passed" "$log"
  fi
  for suite in LiveScrollTests ScrollEventTests RustHostedAppScrollTests; do
    tests=$(sed -n 's/^    func \(test[A-Za-z0-9_]*\)().*/\1/p' "Tests/LoomDesktopTests/$suite.swift")
    test -n "$tests"
    for topic in $tests; do
      if test "$topic" = testReplacingTheOnlyLiveObserverBetweenGestures; then continue; fi
      log="$logs/$mode-$path-$suite-$topic.log"
      status=0
      timeout -k 15s 110s xvfb-run -a dbus-run-session -- "$exe" "LoomDesktopTests.$suite/$topic" > "$log" 2>&1 || status=$?
      if test "$status" = 0 && grep -Fq "Test Case '$suite.$topic' passed" "$log"; then
        echo "$path $suite $topic" >> "$logs/$mode.pass"
      elif test "$status" = 1 && grep -Fq "Test Case '$suite.$topic' failed" "$log"; then
        echo "$path $suite $topic" >> "$logs/$mode.fail"
      else
        tail -10 "$log"
        exit 1
      fi
    done
  done
done
test -s "$logs/$mode.pass"
touch "$logs/$mode.fail"
LC_ALL=C sort -u "$logs/$mode.fail" -o "$logs/$mode.fail"
wc -l "$logs/$mode.pass" "$logs/$mode.fail"
