set -euo pipefail
mode=$1
case "$mode" in before|after) ;; *) exit 2 ;; esac
export LOOM_RUST_LIBRARY="$PWD/rust/target/release"
export LOOM_PHYSICS_LIBRARY="$LOOM_RUST_LIBRARY"
export LOOM_HOST_LIBRARY="$PWD/Devkit/gpui/target/release"
export LD_LIBRARY_PATH="$LOOM_HOST_LIBRARY:${LD_LIBRARY_PATH:-}"
export XDG_RUNTIME_DIR="$RUNNER_TEMP/desktop"
mkdir -p "$XDG_RUNTIME_DIR"
chmod 700 "$XDG_RUNTIME_DIR"
logs="$RUNNER_TEMP/proof"
compile() (
  set -eu
  bash Scripts/build-rust.sh || return 1
  bash Scripts/build-rust.sh --check || return 1
  (cd Devkit/gpui && cargo rustc --release --locked --lib --crate-type cdylib --features capture,runtime-render --message-format=json-render-diagnostics -- -C link-arg=-Wl,-soname,libloom_gpui.so | python3 -B ../desktop/package-library.py libloom_gpui.so) > "$logs/host.path" || return 1
  libdir=$(cat "$logs/host.path")
  if [[ "$libdir" != "$LOOM_HOST_LIBRARY" ]]; then mkdir -p "$LOOM_HOST_LIBRARY"; cp "$libdir/libloom_gpui.so" "$LOOM_HOST_LIBRARY/"; fi
  test -s "$LOOM_HOST_LIBRARY/libloom_gpui.so"
  sha256sum "$LOOM_RUST_LIBRARY/libloom_bridge.a" "$LOOM_HOST_LIBRARY/libloom_gpui.so"
)
if ! compile > "$logs/bridge-$mode.log" 2>&1; then
  tail -32 "$logs/bridge-$mode.log"; exit 1
fi
tail -6 "$logs/bridge-$mode.log"
df -h .
cd Devkit/desktop
args=(--build-system native --disable-sandbox -j 4 -Xswiftc -gnone -Xswiftc -use-ld=lld -Xlinker -z -Xlinker nostart-stop-gc -Xlinker -rpath -Xlinker "$LOOM_HOST_LIBRARY")
if test "$mode" = after; then
  old=$(cat "$logs/exe.path")
  test -x "$old"
  mv "$old" "$RUNNER_TEMP/unchanged.xctest"
fi
if ! swift build --build-tests "${args[@]}" > "$logs/build-$mode.log" 2>&1; then
  grep -aiE '(^error|error:|failed to|undefined (symbol|reference)|not found|cannot find)' "$logs/build-$mode.log" |cut -c1-240 |head -24 || true
  tail -18 "$logs/build-$mode.log" |cut -c1-210
  exit 1
fi
bin=$(swift build "${args[@]}" --show-bin-path)
exe=$(find "$bin" -maxdepth 1 -type f -name '*.xctest' |head -1)
test -x "$exe"
printf '%s\n' "$exe" > "$logs/exe.path"
sha256sum "$LOOM_RUST_LIBRARY/libloom_bridge.a" "$LOOM_HOST_LIBRARY/libloom_gpui.so" "$exe" |tee "$logs/$mode.sha256"
if test "$mode" = after; then
  for line in 3; do
    test "$(sed -n "$line p" "$logs/before.sha256" |cut -d' ' -f1)" != "$(sed -n "$line p" "$logs/after.sha256" |cut -d' ' -f1)"
  done
fi
ldd "$exe" > "$logs/linked-$mode.log"
grep -E 'swiftCore|loom|not found' "$logs/linked-$mode.log"
grep -Fq "libloom_gpui.so => $LOOM_HOST_LIBRARY/libloom_gpui.so" "$logs/linked-$mode.log"
exercise() (
  set -euo pipefail
  local name=$1 test=$2 flag=1 rust=true status=0
  local log="$logs/$name-$test.log"
  if test "$name" = swift;then
    flag=0;rust=false
  else
    read -r LOOM_CLICK_X LOOM_CLICK_Y < "$logs/$test.target"
    export LOOM_CLICK_X LOOM_CLICK_Y
  fi
  export TG_RUST_ONLY=0 TG_LOOM_SWIFT_OFF=0 TG_RUST_UI="$flag" TG_RUST_KEYS="$flag" TG_RUST_UI_PAGES="$flag"
  export LOOM_EXPECT_RUST="$rust"
  xvfb-run -a dbus-run-session -- "$exe" LoomDesktopTests.LeaveWhileTypingTests/$test > "$log" 2>&1 || status=$?
  grep -E '^ime-|^ime step=([347]|5)|error:|failed|Executed' "$log" |cut -c1-238 |tail -14 || true
  test "$(grep -c '^ime-target ' "$log")" = 1
  awk '/^ime-target / {print $2,$3}' "$log" > "$logs/$name-$test.target"
  if test "$name" = swift; then cp "$logs/$name-$test.target" "$logs/$test.target"; fi
  cmp "$logs/$test.target" "$logs/$name-$test.target"
  test "$(grep -c "^ime step=.* rust=$rust " "$log")" = 8
  grep -E '^ime step=(4|5|6|7)' "$log" |sed -E 's/ rust=(true|false) typing=(true|false)//' > "$logs/$name-$test.trace"
  if test "$name" = before;then
    if test "$status" != 0;then
      test "$status" = 1
      grep -F 'XCTAssertEqual failed' "$log"
    fi
  else
    test "$status" = 0
    grep 'Executed 1 test, with 0 failures' "$log"
    if test "$name" = after;then diff -u "$logs/swift-$test.trace" "$logs/$name-$test.trace"; fi
  fi
)
failures=0
for test in testLimit testBackwards testAllowed testRefused testPlain testExplicitCommit;do
  set +e
  if test "$mode" = before;then
    exercise swift "$test"
    failures=$((failures+$?))
  fi
  exercise "$mode" "$test"
  failures=$((failures+$?))
  set -e
done
if test "$mode" = before; then
  ! cmp -s "$logs/swift-testLimit.trace" "$logs/before-testLimit.trace" || failures=$((failures+1))
fi
df -h .
exit "$failures"
