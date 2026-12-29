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
args=(--build-system native --disable-sandbox -j 4 -Xswiftc -gnone -Xswiftc -use-ld=lld -Xlinker -z -Xlinker nostart-stop-gc -Xlinker -rpath -Xlinker "$LOOM_HOST_LIBRARY")
if test "$mode" != before && test -f "$logs/exe.path"; then
  old=$(cat "$logs/exe.path")
  test -x "$old"
  # Force SwiftPM to relink the static bridge in this disposable checkout.
  [[ "$old" == "$PWD"/.build/*/*.xctest ]]
  mv "$old" "$RUNNER_TEMP/unchanged.xctest"
  client="$(dirname "$old")/LoomDesktop"
  if test -f "$client"; then mv "$client" "$RUNNER_TEMP/unchanged-client"; fi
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
if grep -q 'not found' "$logs/linked-$mode.log"; then exit 1; fi
if test "$mode" = after; then
  for artifact in 1 3; do
    before=$(awk -v n="$artifact" 'NR == n {print $1}' "$logs/before.sha256")
    after=$(awk -v n="$artifact" 'NR == n {print $1}' "$logs/after.sha256")
    test -n "$before" && test -n "$after" && test "$before" != "$after" || {
      echo "Missing or unchanged bridge/test executable, line $artifact"; exit 1;
    }
  done
fi
# The new tests assert the actual Rust page and editor. Existing upstream
# controls have their own rendering modes and are not a live Swift oracle.
export TG_RUST_ONLY=0 TG_LOOM_SWIFT_OFF=0 TG_RUST_UI=1 TG_RUST_KEYS=1 TG_RUST_UI_PAGES=1
probes=(
  SubmitEventsBusyParentSwift SubmitEventsBusyParentRust
  SubmitEventsComposer SubmitEventsReportDetails SubmitEventsComposition
  SubmitEventsReplacedBinding SubmitEventsPlainSiblingReturnsToWindow
  SubmitEventsMarkedReturnRepeats SubmitEventsPickerHexReplacement
  SubmitEventsRemovedField SubmitEventsCommitReplacesField SubmitEventsMovesToNextField
  BackspaceCallsRemoveOnlyInAnEmptyTextField EmptyBackspaceMovesFocusToThePreviousTextField
)
controls=(
  ReturnAndEscapeInAFieldOfAPage ReplacingAnEmojiKeepsTheSessionUntilFocusChanges
  ALetterTypedAtAControlGoesToTheNextFieldThatTakesText
  TheAppMovesTheCursorAndShakesAsInSwift APressOnAFieldOfARustPageTakesTheFocusFromAButton
  TheRingOfTheKeyboardFocusIsDrawnByRustAsInSwift AKeyEntryTellsItsDocumentTheSameAsInSwift
  ATimePickerTakesClicksDigitsTabAndEscapeAsInSwift ACodeFieldTakesDigitsKeysAndPastesAsInSwift
)
summary="$logs/$mode.tsv"
printf 'group\ttest\tresult\tstatus\n' > "$summary"
failed=0
run_window_case() {
  local group="$1" topic="$2" suite=RustHostedPageTests log status result method
  case "$topic" in
    ALetterTypedAtAControlGoesToTheNextFieldThatTakesText) suite=DesktopStageTests ;;
    ReturnAndEscapeInAFieldOfAPage) suite=ReturnKeyTests ;;
  esac
  method="LoomDesktopTests.$suite/test$topic"
  log="$logs/$mode-$topic.log"
  status=0
  result=invalid
  timeout -k 15s 110s xvfb-run -a dbus-run-session -- "$exe" "$method" > "$log" 2>&1 || status=$?
  if test "$status" = 0 && grep -Fq 'Executed 1 test, with 0 failures' "$log" &&
     grep -Fq "Test Case '$suite.test$topic' passed" "$log"; then
    result=pass
  elif test "$status" = 1 && grep -Eq 'Executed 1 test, with [1-9][0-9]* failures? \(0 unexpected\)' "$log" &&
       grep -Fq "Test Case '$suite.test$topic' failed" "$log"; then
    result=assertion
  fi
  printf '%s\t%s\t%s\t%s\n' "$group" "$topic" "$result" "$status" | tee -a "$summary"
  grep -Ei 'error:|failed|Executed|XCTAssert|BUSY |SUBMIT Rust' "$log" | cut -c1-245 | tail -9 || true
  if test "$result" = invalid; then
    tail -10 "$log" | cut -c1-245
    failed=1
  elif test "$mode" = after && test "$result" != pass; then
    if test "$group" = upstream &&
       grep -Fq $'upstream\t'"$topic"$'\tassertion\t' "$logs/before.tsv"; then
      # Keep existing control failures visible. Only identical assertions count as pre-existing.
      local phase
      for phase in before after; do
        grep -F 'error:' "$logs/$phase-$topic.log" > "$logs/$phase-$topic.errors" || true
      done
      if test -s "$logs/after-$topic.errors" && cmp -s "$logs/before-$topic.errors" "$logs/after-$topic.errors"; then
        echo "UNCHANGED failing upstream control $topic"
      else
        failed=1
      fi
    else
      failed=1
    fi
  fi
}
for topic in "${probes[@]}"; do run_window_case probe "$topic"; done
for topic in "${controls[@]}"; do run_window_case upstream "$topic"; done
composer="$logs/$mode-SubmitEventsComposer.log"
if test "$mode" = before; then
  grep -Fq $'probe\tSubmitEventsComposer\tassertion\t' "$summary" || {
    echo 'Stock did not reproduce the composer failure'; failed=1;
  }
  grep -Fq 'SUBMIT Rust composer plain field=composer-field textUnits=2 bindingUnits=2 selection=2..2 marked=false emits=0 direct=[] actions=0 window=0 returned=1' "$composer" || {
    echo 'Stock did not show the missing submit followed by a window return'; failed=1;
  }
else
  grep -Fq 'SUBMIT Rust composer plain field=composer-field textUnits=2 bindingUnits=2 selection=2..2 marked=false emits=1 direct=[true] actions=1 window=0 returned=0' "$composer" || {
    echo 'Expected exactly one direct submit without a window return'; failed=1;
  }
fi
printf 'Window test summary for %s\n' "$mode"
cat "$summary"
exit "$failed"
