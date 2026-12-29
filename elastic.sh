#!/usr/bin/env bash
set -euo pipefail
mode=$1
test -n "$RUNNER_TEMP"
export LOOM_PORTABLE=1 LOOM_HOST_CAPTURE=1 LOOM_NO_SWIFT_ENGINE=0
case "$mode" in before|after|control) ;; *) exit 2 ;; esac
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
if [[ "$mode" = control ]]; then
  export TG_RUST_ONLY=0 TG_LOOM_SWIFT_OFF=0 TG_RUST_UI=1 TG_RUST_WHEEL=1 TG_RUST_UI_PAGES=1
  log="$logs/without-stretch-guard.log"
  rc=0
  timeout -k 15s 110s xvfb-run -a dbus-run-session -- "$exe" LoomDesktopTests.RustHostedAppScrollTests/testObserverListKeepsTheNativeStretch > "$log" 2>&1 || rc=$?
  grep -E '^STRETCH|: error:|Executed' "$log" |cut -c1-204
  [[ "$rc" = 0 || "$rc" = 1 ]]
  grep -q 'Executed 1 test' "$log"
  exit 0
fi
summary="$logs/$mode.tsv"
printf 'engine\tsuite\ttest\tresult\tstatus\trust\tswift\n' > "$summary"
failed=0
export TG_RUST_ONLY=0 TG_LOOM_SWIFT_OFF=0 TG_RUST_UI=1 TG_RUST_WHEEL=1
for path in swift rust; do
  if test "$path" = swift; then export TG_RUST_UI_PAGES=0; else export TG_RUST_UI_PAGES=1; fi
  for suite in LiveScrollTests ScrollEventTests DesktopStageTests RustHostedAppScrollTests RustHeldSwipesTests SwipeTests GlideTests HostedWheelTests WheelTests; do
    case "$suite" in
      DesktopStageTests) tests="testAHostedViewHearsWhenTheUserScrollsAndGlides testAWheelTellsTheDocumentButNotTheHostThatItScrolls testAHostScrollsItsDocumentAndHearsAboutIt";;
      *) tests=$(sed -n 's/^    func \(test[A-Za-z0-9_]*\)().*/\1/p' "Tests/LoomDesktopTests/$suite.swift");;
    esac
    test -n "$tests"
    for topic in $tests; do
      method="LoomDesktopTests.$suite/$topic"
      log="$logs/$mode-$path-$suite-$topic.log"
      status=0
      result=invalid
      timeout -k 15s 110s xvfb-run -a dbus-run-session -- "$exe" "$method" > "$log" 2>&1 || status=$?
      if test "$status" = 0 && grep -Fq 'Executed 1 test, with 0 failures' "$log" &&
         grep -Fq "Test Case '$suite.$topic' passed" "$log"; then
        result=pass
      elif test "$status" = 1 && grep -Eq 'Executed 1 test, with [1-9][0-9]* failures? \(0 unexpected\)' "$log" &&
           grep -Fq "Test Case '$suite.$topic' failed" "$log"; then
        result=assertion
      elif test "$status" = 1 && grep -Eq 'Executed 1 test, with [1-9][0-9]* failures? \([1-9][0-9]* unexpected\)' "$log" &&
           grep -Fq "Test Case '$suite.$topic' failed" "$log"; then
        result=threw
      else
        failed=1
      fi
      printf '%s\t%s\t%s\t%s\t%d\t%s\t%s\n' "$path" "$suite" "$topic" "$result" "$status" "$(grep -c 'OBSERVER wheel rust=true' "$log" || true)" "$(grep -c 'OBSERVER wheel rust=false' "$log" || true)" | tee -a "$summary"
    done
  done
done
test "$(wc -l < "$summary")" -ge 60
test "$(grep -c 'testObserverList' "$summary")" -ge 16
if test "$mode" = after; then
  for path in rust swift; do
    if test "$path" = swift; then export TG_RUST_UI_PAGES=0; else export TG_RUST_UI_PAGES=1; fi
    for sequence in 1before 2after 3after 4before 5after 6before 7before 8after 9before 10after; do
      binary="$exe"
      if [[ "$sequence" == *before ]]; then binary="$bin/unchanged.xctest"; fi
      log="$logs/cost-$path-$sequence.log"
      timeout -k 15s 130s xvfb-run -a dbus-run-session -- "$binary" "LoomDesktopTests.RustHostedAppScrollTests/testWheelSampleCost" > "$log" 2>&1 || { tail -12 "$log"; exit 1; }
      grep '^SCROLL ' "$log"
      test "$(grep -c '^TICK ' "$log")" = 30
    done
  done
  python3 -B - "$logs" <<'PY'
import csv, sys
from pathlib import Path
def outcomes(side):
    with (Path(sys.argv[1])/(side+'.tsv')).open() as f:
        rows=list(csv.DictReader(f, delimiter='\t'))
        keys={(q['engine'],q['suite'],q['test']):q['result'] for q in rows}
        assert len(keys)==len(rows) and len(keys)>270
        return keys
stock,changed=map(outcomes,['before','after'])
assert stock.keys()==changed.keys()
worse=[k for k in stock if stock[k]=='pass' and changed[k]!='pass']
print('New failures:',worse)
print('Corrected:',[k for k in stock if stock[k]!='pass' and changed[k]=='pass'])
assert not worse
assert not any(status=='invalid' for status in (*stock.values(),*changed.values()))
print('Existing assertions:',[k for k in stock if stock[k]!='pass' and changed[k]!='pass'])
for k in stock:
    if stock[k]!='pass' and changed[k]!='pass':
        def diagnostics(mode):
            log=Path(sys.argv[1])/('-'.join([mode,*k])+'.log')
            return [x for x in log.read_text(errors='replace').splitlines() if ': error: ' in x]
        old=diagnostics('before')
        new=diagnostics('after')
        if new!=old:
            print('Different assertions',k, len(old),len(new))
            assert len(new)<=len(old),(k,old[:3],new[:3])
decisive = ('testTheAppFollowsTheShownOffsetAsRowsArriveDuringAGlide','testObserverListWheelTiming','testObserverListWheelAndTrackpad','testObserverListReplacedBetweenGestures','testAGestureReportsItsStartItsStepsAndItsEnd','testAWheelStepEndsSoon')
must_pass = decisive + ('testEveryOffsetOfAScrollIsReportedBeforeItsEnd','testObserverListHandoffCallback','testObserverListHandoffWithoutLift','testObserverListWhileTheKeyOrLayoutMovesTheFeed','testObserverListDesktopWheelWithALateFrame','testObserverListCancelInBegan','testObserverListTinyNotch','testObserverListLastEightPoints','testObserverListFirstPixelInTheFrame','testObserverListLastPixelInTheFrame','testObserverListKeepsTheNativeStretch')
for name in must_pass:
    matching=[k for k in stock if k[2]==name]
    assert len(matching)==2, name
    assert all(changed[k]=='pass' for k in matching), name
    if name in decisive: assert any(stock[k]=='assertion' for k in matching), name
PY
  for v in before after; do
    grep -hE '^OBS-|: error: .*ObserverList' "$logs/$v"-*ObserverList{ReplacedBetweenGestures,InTheCallback,MomentumAfterLift}*.log |cut -c1-245 |head -35 || true
  done
fi
grep -E 'testObserverList.*assertion' "$summary" || :
exit "$failed"
