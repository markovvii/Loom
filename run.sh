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
if ! compile > "$logs/bridge-$mode.log" 2>&1; then
  tail -32 "$logs/bridge-$mode.log"; exit 1
fi
tail -6 "$logs/bridge-$mode.log"
df -h .
cd Devkit/desktop
args=(--build-system native --disable-sandbox -j 4 -Xswiftc -gnone -Xswiftc -use-ld=lld -Xlinker -z -Xlinker nostart-stop-gc -Xlinker -rpath -Xlinker "$LOOM_HOST_LIBRARY")
if test "$mode" = after; then
  touch Tests/LoomDesktopTests/FieldTraversalTests.swift
fi
if ! swift build --build-tests "${args[@]}" > "$logs/build-$mode.log" 2>&1; then
  grep -aiE '(^error|error:|failed to|undefined (symbol|reference)|not found|cannot find)' "$logs/build-$mode.log" |cut -c1-240 |head -24 || true
  tail -18 "$logs/build-$mode.log" |cut -c1-210
  exit 1
fi
bin=$(swift build "${args[@]}" --show-bin-path)
exe=$(find "$bin" -maxdepth 1 -type f -name '*.xctest' |head -1)
test -x "$exe"
sha256sum "$exe"
ldd "$exe" |grep -E 'swiftCore|loom|not found' || true
function replay_traversal() {
 local name=$1
 export TG_RUST_KEYS=$2 TG_RUST_UI_PAGES=$2
 local log="$logs/$name.log"
 local status=0
 xvfb-run -a dbus-run-session -- "$exe" LoomDesktopTests.FieldTraversalTests/testReplaceBothFields > "$log" 2>&1 || status=$?
 tail -30 "$log" |cut -c1-300
 grep -q 'traverse step=6' "$log" || exit 1
 if test "$name" = before; then
   test "$status" -ne 0
   grep -F 'traverse step=6 rust=true values=["AdaEl", "LovelaceBy"]' "$log"
 else
   test "$status" = 0
   grep -F 'values=["El", "By"]' "$log"
 fi
}
if test "$mode" = before; then replay_traversal swift 0; fi
replay_traversal "$mode" 1
df -h .
