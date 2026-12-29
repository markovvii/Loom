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
args=(-c release --build-system native --disable-sandbox -j 4 -Xswiftc -gnone -Xswiftc -use-ld=lld -Xlinker -z -Xlinker nostart-stop-gc -Xlinker -rpath -Xlinker "$LOOM_HOST_LIBRARY")
swift --version
if ! swift build "${args[@]}" --product LoomDesktop > "$logs/desktop-$mode.log" 2>&1; then
    tail -45 "$logs/desktop-$mode.log";exit 1
fi
tail -6 "$logs/desktop-$mode.log"
out=$(swift build "${args[@]}" --show-bin-path)
bundle="$RUNNER_TEMP/$mode"
mkdir -p "$bundle"
cp "$LOOM_HOST_LIBRARY/libloom_gpui.so" "$bundle/"
cp -a "$out/"*.resources "$bundle/"
mv "$out/LoomDesktop" "$bundle/"
(cd "$bundle" && sha256sum libloom_gpui.so LoomDesktop) > "$logs/$mode.sha256"
cat "$logs/$mode.sha256"
LD_LIBRARY_PATH="$bundle" ldd "$bundle/LoomDesktop" > "$logs/$mode.ldd"
grep -F "$bundle/libloom_gpui.so" "$logs/$mode.ldd"
df -h .
