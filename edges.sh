set -euo pipefail
mode=$1
case "$mode" in before|interim|after) ;; *) exit 2 ;; esac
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
  mv "$old" "$RUNNER_TEMP/previous-$mode.xctest"
  mv "$(dirname "$old")/LoomDesktop" "$RUNNER_TEMP/old-$mode-client"
fi
if ! swift build --build-tests "${args[@]}" > "$logs/build-$mode.log" 2>&1; then
  grep -aiE ':[0-9]+:[0-9]+: error:|^error:|failed to|undefined (symbol|reference)|cannot find ' "$logs/build-$mode.log" |cut -c1-240 |head -24 || true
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
for rust in false true; do
  flag=0; if test "$rust" = true; then flag=1; fi
  export TG_RUST_ONLY=0 TG_LOOM_SWIFT_OFF=0 TG_RUST_UI="$flag" TG_RUST_KEYS="$flag" TG_RUST_UI_PAGES="$flag"
  export LOOM_EXPECT_RUST="$rust"
  log="$logs/field-offer-$mode-$rust.log"
  rc=0
  xvfb-run -a dbus-run-session -- "$exe" LoomDesktopTests.FieldDragOfferTests/testNativeTextOffer > "$log" 2>&1 || rc=$?
  grep -E '^field-drag|error:|failed|Executed' "$log" |cut -c1-310|tail -35 || true
  if test "$mode-$rust" = before-true; then
    if ! test "$rc" = 1 || ! grep -F 'outside rust=true field=plain end=release offers=[]' "$log" || ! grep -F 'start rust=true field=plain end=release hosted=true typist=true pressed=true' "$log"; then failed=1;fi
  elif test "$mode-$rust" = interim-true; then
    printf 'Before synchronising between change and release, exit %s\n' "$rc"
    if test "$rc" -gt 1 || ! grep -Fq 'preframe=release' "$log"; then failed=1;fi
  elif ! test "$rc" = 0 || ! grep -F 'Executed 1 test, with 0 failures' "$log"; then
    failed=1
  fi
done
if test "$mode" = interim; then exit "$failed";fi
test -x "$bin/LoomDesktop"
for route in swift rust;do
  want=alpha
  if test "$mode-$route" = before-rust;then want=none;fi
  for event in "$want" escape;do
    export OUT_BASE="$logs/$mode-$route-$event"
    if ! timeout 90 bash "$GITHUB_WORKSPACE/checks/real.sh" "$bin/LoomDesktop" "$route" "$event" > "$OUT_BASE-xdnd.log" 2>&1;then failed=1;fi
    tail -26 "$OUT_BASE-xdnd.log"|cut -c1-204
  done
done
export TG_RUST_ONLY=0 TG_LOOM_SWIFT_OFF=0 TG_RUST_UI=0 TG_RUST_KEYS=0 TG_RUST_UI_PAGES=0
log="$logs/existing-$mode.log"
if ! timeout 90 xvfb-run -a dbus-run-session -- "$exe" LoomDesktopTests.TextDragTests > "$log" 2>&1;then failed=1;fi
grep -E 'error:|failed|Executed' "$log" |cut -c1-176|tail -11 || true
grep -Eq 'Executed [1-9][0-9]+ tests, with 0 failures' "$log" || failed=1
exit "$failed"
