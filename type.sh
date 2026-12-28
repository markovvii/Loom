set -euo pipefail
mode=$1
case "$mode" in before|focus|remove|together) ;; *) exit 2 ;; esac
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
if test "$mode" != before && test -f "$logs/exe.path"; then
  old=$(cat "$logs/exe.path")
  test -x "$old"
  mv "$old" "$RUNNER_TEMP/unchanged.xctest"
  mv "$(dirname "$old")/LoomDesktop" "$RUNNER_TEMP/unchanged-client"
fi
if ! swift build --build-tests "${args[@]}" > "$logs/build-$mode.log" 2>&1; then
  grep -aiE '(:[0-9]+:[0-9]+: error:|^error:|failed to|undefined (symbol|reference)|cannot find )' "$logs/build-$mode.log" |cut -c1-240 |head -24 || true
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
failed=0
export TG_RUST_ONLY=0 TG_LOOM_SWIFT_OFF=0 TG_RUST_UI=1 TG_RUST_KEYS=1 TG_RUST_UI_PAGES=1
version=original
if test "$mode" = remove || test "$mode" = together; then version=fixed;fi
if test "$mode" = before || test "$mode" = remove; then
for route in swift rust;do
  export OUT_BASE="$logs/$mode-$route"
  if ! timeout 90 bash "$GITHUB_WORKSPACE/checks/immediate.sh" "$bin/LoomDesktop" "$route" "$version" > "$OUT_BASE-remove.log" 2>&1;then failed=1;fi
  tail -19 "$OUT_BASE-remove.log"|cut -c1-220
done
fi
tests=(TheAppMovesTheCursorAndShakesAsInSwift QAFieldWishOwners BackspaceCallsRemoveOnlyInAnEmptyTextField EmptyBackspaceMovesFocusToThePreviousTextField APressOnAFieldOfARustPageTakesTheFocusFromAButton TheRingOfTheKeyboardFocusIsDrawnByRustAsInSwift TheFocusMovesAListThatRustScrolls AKeyEntryTellsItsDocumentTheSameAsInSwift ATimePickerTakesClicksDigitsTabAndEscapeAsInSwift ACodeFieldTakesDigitsKeysAndPastesAsInSwift RustArtworkKeepsItsHandleWhenTheSourceChanges)
for topic in "${tests[@]}";do
  log="$logs/$mode-$topic.log"
  rc=0
  timeout 135 xvfb-run -a dbus-run-session -- "$exe" LoomDesktopTests.RustHostedPageTests/test"$topic" > "$log" 2>&1 || rc=$?
  printf '%s %s exit %s\n' "$mode" "$topic" "$rc"
  grep -Ei 'error:|failed|Executed|XCTAssert|FOCUS-SHIFT' "$log" |cut -c1-230 |tail -6 || true
  verdict=pass
  case "$topic" in
    RustArtworkKeepsItsHandleWhenTheSourceChanges)
      verdict=control;;
    QAFieldWishOwners)
      if test "$mode" = before || test "$mode" = remove;then verdict=control;fi;;
    TheAppMovesTheCursorAndShakesAsInSwift)
      if test "$mode" = before || test "$mode" = remove;then verdict=red;fi;;
    BackspaceCallsRemoveOnlyInAnEmptyTextField)
      if test "$version" = original;then verdict=red;fi;;
    EmptyBackspaceMovesFocusToThePreviousTextField)
      if test "$mode" != together;then verdict=control;fi;;
  esac
  case "$verdict" in
    control) if test "$rc" -gt 1 || ! grep -Fq 'Executed 1 test' "$log";then failed=1;fi;;
    red) if ! test "$rc" = 1 || ! grep -Fq 'XCTAssert' "$log";then failed=1;fi;;
    pass) if ! test "$rc" = 0 || ! grep -Fq 'Executed 1 test, with 0 failures' "$log";then failed=1;fi;;
  esac
done
exit "$failed"
