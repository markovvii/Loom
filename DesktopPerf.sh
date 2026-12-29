#!/usr/bin/env bash
set -euo pipefail
mode=$1
test -n "$RUNNER_TEMP"
export LOOM_PORTABLE=1 LOOM_HOST_CAPTURE=1 LOOM_NO_SWIFT_ENGINE=0 LOOM_BENCH=1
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
args=(-c release --build-system native --disable-sandbox -j 4 -Xswiftc -gnone -Xswiftc -use-ld=lld -Xlinker -z -Xlinker nostart-stop-gc -Xlinker -rpath -Xlinker "$LOOM_HOST_LIBRARY")
bin=$(swift build "${args[@]}" --show-bin-path)
if test -x "$bin/LoomDesktop";then mv "$bin/LoomDesktop" "$RUNNER_TEMP/existing-$mode";fi
if ! swift build --product LoomDesktop "${args[@]}" > "$logs/build-$mode.log" 2>&1; then
  grep -aiE '(:[0-9]+:[0-9]+: error:|^error:|failed to|undefined (symbol|reference)|cannot find )' "$logs/build-$mode.log" |cut -c1-240 |head -24 || true
  tail -18 "$logs/build-$mode.log" |cut -c1-210
  exit 1
fi
to="$RUNNER_TEMP/desktop-$mode"
mkdir -p "$to"
cp -L "$bin/LoomDesktop" "$LOOM_HOST_LIBRARY/libloom_gpui.so" "$to/"
for res in "$bin/"*.resources "$bin/"*.bundle; do
  if test -d "$res"; then cp -RL "$res" "$to/"; fi
done
export LD_LIBRARY_PATH="$to:$LD_LIBRARY_PATH"
ldd "$to/LoomDesktop" | tee "$logs/linked-$mode.log"
grep -Fq "libloom_gpui.so => $to/libloom_gpui.so" "$logs/linked-$mode.log"
if grep -q 'not found' "$logs/linked-$mode.log"; then exit 1;fi
sha256sum "$LOOM_RUST_LIBRARY/libloom_bridge.a" "$to/"{LoomDesktop,libloom_gpui.so} |tee "$logs/$mode.sha256"
df -h .
