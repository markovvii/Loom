set -euo pipefail
mode=$1
case "$mode" in before|after|extra|covered) ;; *) exit 2 ;; esac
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
if test "$mode" = before; then
if ! compile > "$logs/bridge-$mode.log" 2>&1; then
  tail -32 "$logs/bridge-$mode.log"; exit 1
fi
tail -6 "$logs/bridge-$mode.log"
fi
df -h .
cd Devkit/desktop
args=(--build-system native --disable-sandbox -j 4 -Xswiftc -gnone -Xswiftc -use-ld=lld -Xlinker -z -Xlinker nostart-stop-gc -Xlinker -rpath -Xlinker "$LOOM_HOST_LIBRARY")
if test "$mode" != before; then
  old=$(cat "$logs/exe.path")
  test -x "$old"
  mv "$old" "$RUNNER_TEMP/$mode-previous.xctest"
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
ldd "$exe" > "$logs/linked-$mode.log"
grep -E 'swiftCore|loom|not found' "$logs/linked-$mode.log"
grep -Fq "libloom_gpui.so => $LOOM_HOST_LIBRARY/libloom_gpui.so" "$logs/linked-$mode.log"
export TG_RUST_ONLY=0 TG_RUST_KEYS=0 TG_RUST_UI=0 TG_RUST_UI_PAGES=0
fail=0
check_one() {
  local name=$1 testlog="$logs/$mode-$1.log" status=0
  local selected
  selected=$(printf '%s' "$name" | tr '.' '/')
  timeout 480 xvfb-run -a dbus-run-session -- "$exe" LoomDesktopTests."$selected" >"$testlog" 2>&1 || status=$?
  echo "$name exit=$status"
  grep -Ei 'error: |executed [0-9]+ tests?|unexpected|fatal error:' "$testlog" | cut -c1-245 | tail -7 || true
  if test "$mode" = covered; then
    if test "$status" = 1 && grep -q 'XCTAssertEqual failed.*throughWindow =' "$testlog" && grep -q 'Executed 1 test, with 1 failure' "$testlog"; then
      echo "Menu reached a covered editor"
    elif test "$status" = 0 && grep -q 'Executed 1 test, with 0 failures' "$testlog"; then
      echo "The presenter already took this key"
    else
      fail=1
    fi
  elif test "$mode-$name" = before-DesktopStageTests.testAPressHasItsEventUntilTheDocumentHasAnswered; then
    if test "$status" = 1 && grep -q 'XCTAssertEqual failed' "$testlog" && grep -q 'secondaryDown' "$testlog" && grep -q 'Executed 1 test,' "$testlog"; then
      echo "Lost the event on the original code"
    else
      fail=1
    fi
  elif test "$name" = DesktopStageTests.testARegionHasExactlyThePixelsOfTheWholeSnapshot; then
    grep 'Executed 1 test,' "$testlog" || { fail=1; return; }
    grep ' error: ' "$testlog" | sed -E 's#^.*: error: ##' | LC_ALL=C sort > "$logs/$mode-region.txt" || true
    if test "$mode" = after; then
      diff -u "$logs/before-region.txt" "$logs/after-region.txt" || fail=1
      echo "Region assertion counts before and after:"
      wc -l "$logs/"*-region.txt
    fi
  elif ! grep -Eq 'Executed [1-9][0-9]* tests?, with ([0-9]+ tests? skipped and )?0 failures' "$testlog" || test "$status" != 0; then
    fail=1
  fi
}
if test "$mode" = covered || test "$mode" = extra; then
  check_one OpeningPressStageTests.testAWindowMenuCoversTheHostedEditor
  check_one OpeningPressStageTests.testAPresenterMenuCoversTheHostedEditor
  if test "$mode" = covered; then exit "$fail"; fi
  check_one OpeningPressStageTests.testMenuKeyUsesTheFocusedViewsWindowAndRestoresThePreviousEvent
  check_one OpeningPressStageTests.testMenuKeyDoesNotReopenThePageMenuUnderThePresenter
  check_one OpeningPressStageTests
else
  check_one DesktopStageTests.testAPressHasItsEventUntilTheDocumentHasAnswered
  check_one HostedTabGroupTests
  check_one DesktopStageTests.testARegionHasExactlyThePixelsOfTheWholeSnapshot
  for suite in KeyboardFocusTests HostedEditorMenuTests DocumentMenuTests DocumentMenuRowsTests HostedPointerTests EditMenuPlaceTests; do
    check_one "$suite"
  done
fi
exit "$fail"
