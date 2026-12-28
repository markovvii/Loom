set -eu -o pipefail
out="$RUNNER_TEMP/recorders"
logs="$RUNNER_TEMP/chartlogs"
mkdir -p "$out" "$logs"
export CARGO_BUILD_JOBS=4
export CARGO_TARGET_DIR="$RUNNER_TEMP/cargo"
export LOOM_RUST_LIBRARY="$PWD/rust/target/release"
export LOOM_PHYSICS_LIBRARY="$LOOM_RUST_LIBRARY"
export LOOM_HOST_LIBRARY="$CARGO_TARGET_DIR/release"
export LOOM_PORTABLE=1 LOOM_RUNTIME_PROOF=1 LOOM_PIXEL_PROOF=1 LOOM_HOST_CAPTURE=1
export CLANG_MODULE_CACHE_PATH="$RUNNER_TEMP/clang"
mkdir -p "$CLANG_MODULE_CACHE_PATH"
case "$(uname -s)" in
  Darwin)
    lib=libloom_gpui.dylib
    link=(-C "link-arg=-Wl,-install_name,@rpath/$lib")
    swift_flags=(-Xswiftc -target -Xswiftc "$(uname -m)-apple-macosx14.0" -Xlinker -rpath -Xlinker @executable_path)
    ;;
  Linux)
    lib=libloom_gpui.so
    link=(-C "link-arg=-Wl,-soname,$lib")
    swift_flags=(-Xswiftc -use-ld=lld -Xlinker -z -Xlinker nostart-stop-gc -Xlinker -rpath -Xlinker '$ORIGIN')
    ;;
  *) exit 2 ;;
esac
export LD_LIBRARY_PATH="$LOOM_HOST_LIBRARY:${LD_LIBRARY_PATH:-}"
export DYLD_LIBRARY_PATH="$LOOM_HOST_LIBRARY:${DYLD_LIBRARY_PATH:-}"
case "$1" in
  bridge)
    test "$(git rev-parse HEAD)" = "$BASE"
    git apply ../checks/enable.patch
    git apply ../checks/grid.patch
    git apply --check ../checks/bars.patch
    git status --short
    (unset CARGO_TARGET_DIR; bash Scripts/build-rust.sh)
    bash Scripts/build-rust.sh --check
    ;;
  window)
    cd Devkit/gpui
    cargo rustc --release --locked --lib --crate-type cdylib --features capture,runtime-render --message-format=json-render-diagnostics -- "${link[@]}" | python3 -B ../desktop/package-library.py "$lib" > "$logs/host-library.txt"
    host=$(cat "$logs/host-library.txt")
    echo "Capture library $host"
    test -s "$host/$lib"
    cp "$host/$lib" "$out/"
    ;;
  recorder)
    test -s "$LOOM_HOST_LIBRARY/$lib"
    swift build --build-system native -j 4 -c release --disable-sandbox --scratch-path "$RUNNER_TEMP/swift" -Xswiftc -num-threads -Xswiftc 1 -Xlinker -L"$LOOM_HOST_LIBRARY" -Xlinker -lloom_gpui -Xlinker -rpath -Xlinker "$LOOM_HOST_LIBRARY" -Xlinker -rpath -Xlinker "$LOOM_RUST_LIBRARY" "${swift_flags[@]}" --product loom-runtime-record
    product=$(swift build --build-system native -c release --disable-sandbox --scratch-path "$RUNNER_TEMP/swift" --show-bin-path)
    cp "$product/loom-runtime-record" "$out/"
    for bundle in "$product"/*.resources "$product"/*.bundle; do
      if [ -d "$bundle" ]; then cp -R "$bundle" "$out/"; fi
    done
    if [ "$(uname -s)" = Darwin ]; then otool -L "$out/loom-runtime-record"; else ldd "$out/loom-runtime-record"; fi
    ;;
  before|mapped|after)
    if [ "$1" = mapped ]; then
      git apply --include=rust/runtime/src/display/chart/step.rs ../checks/bars.patch
    fi
    if [ "$1" = after ]; then
      git apply --exclude=rust/runtime/src/display/chart/step.rs ../checks/bars.patch
      git diff --stat
      git diff --check
    fi
    python3 -B rust/runtime-proof/native/build.py "$RUNNER_TEMP/native"
    cp "$CARGO_TARGET_DIR/release/loom-proof-pixels" "$out/$1"
    shasum -a 256 "$out/$1"
    ;;
  pack)
    cp ../checks/{enable,grid,bars}.patch "$out/"
    echo "$BASE" > "$out/base"
    du -sh "$out"
    tar -czf "$RUNNER_TEMP/chart-tools.tar.gz" -C "$out" .
    ;;
  probe)
    export LOOM_PROOF_LOCALE_HOST="$out/loom-runtime-record"
    python3 -B rust/runtime-proof/check_pixel_clock.py "$out/loom-runtime-record"
    python3 -B rust/runtime-proof/check_pixel_chart.py "$out/loom-runtime-record" "$out/after"
    ;;
esac
df -h .
