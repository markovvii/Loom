set -euo pipefail
mode=$1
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
if [[ "$mode" = current ]]; then
if ! compile > "$logs/bridge-$mode.log" 2>&1; then
  tail -32 "$logs/bridge-$mode.log"; exit 1
fi
tail -6 "$logs/bridge-$mode.log"
fi
df -h .
export LOOM_SCROLL_FIXTURES="$PWD/rust/runtime/tests/fixtures"
export LOOM_SCROLL_OUT="$logs/$mode"
mkdir -p "$LOOM_SCROLL_OUT"
cd Devkit/desktop
args=(--build-system native --disable-sandbox -j 4 -Xswiftc -gnone -Xswiftc -use-ld=lld -Xlinker -z -Xlinker nostart-stop-gc -Xlinker -rpath -Xlinker "$LOOM_HOST_LIBRARY")
export TG_RUST_UI=0 TG_RUST_ONLY=0 TG_RUST_UI_PAGES=0 TG_RUST_KEYS=0 TG_RUST_WHEEL=0 TG_LOOM_SWIFT_OFF=0 LOOM_NO_SWIFT_ENGINE=0
testlog="$logs/swift-$mode.log"
if ! xvfb-run -a dbus-run-session -- swift test "${args[@]}" --filter 'Scroll(EdgeAndBar|Command)RecordTests' > "$testlog" 2>&1; then
  grep -aiE '(^error|error:|failed to|undefined (symbol|reference)|not found|cannot find)' "$testlog" |cut -c1-240 |head -24 || true
  tail -19 "$testlog" |cut -c1-210
  exit 1
fi
tail -22 "$testlog"
for f in scroll-edge scroll-bar scroll-commands; do
  test -s "$LOOM_SCROLL_OUT/$f.txt"
  wc -l "$LOOM_SCROLL_OUT/$f.txt"
  diff -U0 "$LOOM_SCROLL_FIXTURES/$f.txt" "$LOOM_SCROLL_OUT/$f.txt" | grep '^@@' | head -15 || true
done
