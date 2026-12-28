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
  for line in 1 2; do
    test "$(sed -n "$line p" "$logs/before.sha256" |cut -d' ' -f1)" = "$(sed -n "$line p" "$logs/after.sha256" |cut -d' ' -f1)"
  done
  test "$(sed -n '3p' "$logs/before.sha256" |cut -d' ' -f1)" != "$(sed -n '3p' "$logs/after.sha256" |cut -d' ' -f1)"
fi
ldd "$exe" > "$logs/linked-$mode.log"
grep -E 'swiftCore|loom|not found' "$logs/linked-$mode.log"
grep -Fq "libloom_gpui.so => $LOOM_HOST_LIBRARY/libloom_gpui.so" "$logs/linked-$mode.log"
probe() (
  set -euo pipefail
  local name=$1 flag=$2 rust=$3 status=0
  local log="$logs/hosted-$name.log"
  export TG_RUST_ONLY=0 TG_LOOM_SWIFT_OFF=0 TG_RUST_UI="$flag" TG_RUST_UI_PAGES="$flag" TG_RUST_KEYS=0
  export LOOM_EXPECT_RUST="$rust"
  xvfb-run -a dbus-run-session -- "$exe" LoomDesktopTests.HostedAccessProbeTests/testReadingHostedButtonsAgainStillPressesTheSecondButton > "$log" 2>&1 || status=$?
  tail -32 "$log" |cut -c1-312
  grep -F "hosted-access rust=$rust step=4 " "$log"
  if test "$name" = before-rust; then
    test "$status" = 1
    grep -F 'Different buttons need different accessibility targets' "$log"
    grep -F 'emitted=["first"]' "$log"
  else
    test "$status" = 0
    grep -F 'emitted=["second"]' "$log"
    grep -F 'Executed 1 test, with 0 failures' "$log"
  fi
)
failures=0
for path in swift rust; do
  flag=0; rust=false
  if test "$path" = rust; then flag=1; rust=true; fi
  set +e
  probe "$mode-$path" "$flag" "$rust"
  failures=$((failures+$?))
  set -e
done
if test "$mode" = after; then
  export TG_RUST_ONLY=0 TG_LOOM_SWIFT_OFF=0 TG_RUST_UI=0 TG_RUST_UI_PAGES=0 TG_RUST_KEYS=0
  for test in testAHostedRowKeepsItsPlaceForTheScreenReader testAHostedListGivesItsRowsToTheScreenReaderInPlaceOfItsDocument testAHostedViewSpeaksForItselfAndChoosesWhatIsReadInside testAnActionOnAHostedRowThatIsGoneDoesNothingAndTheRowIsLetGo testAnActionRunsOnlyOnTheRowTheReaderWasShown testAHostThatFiltersWhatItsDocumentSaysIsReadOnce testAPressOnAViewThatIsGoneNeverRunsANewOne testANamedActionOnlyRunsWhileTheRowOffersTheSameOnes testNothingInsideAnOuterSecureViewIsRead; do
    log="$logs/$test.log"
    if ! xvfb-run -a dbus-run-session -- "$exe" "LoomDesktopTests.DesktopStageTests/$test" > "$log" 2>&1 || ! grep -q 'Executed 1 test, with 0 failures' "$log"; then
      failures=$((failures+1))
      tail -18 "$log" |cut -c1-204
    else
      echo "$test passed"
    fi
  done
fi
bash "$GITHUB_WORKSPACE/checks/desktop.sh" "$mode" "$exe" "$logs" || failures=$((failures+1))
exit "$failures"
