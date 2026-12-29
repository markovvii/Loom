#!/bin/bash
set -euo pipefail
proof="$(cd "$(dirname "$0")" && pwd)"
repo="$(cd "$1" && pwd)"
mkdir "$2"
export RUNNER_TEMP="$(cd "$2" && pwd)"
base=c35ce04bf6decce13baa973e2ea4f60672c65508
mkdir "$RUNNER_TEMP/tree" "$RUNNER_TEMP/libraries"
cd "$RUNNER_TEMP/tree"
git -C "$repo" archive "$base" -- Package.swift Sources Plugins Scripts rust Tests/LoomUITests | tar -xf -
cp Package.swift "$RUNNER_TEMP/Package.swift"
cp -R "$proof/OpacityTests" "$proof/QABench" .
export CARGO_INCREMENTAL=0 CARGO_BUILD_JOBS=3
swiftflags=(--build-system native -j 4 -Xswiftc -gnone -Xswiftc -target -Xswiftc arm64-apple-macosx14.0)
for label in before after; do
    if [ "$label" = after ]; then git apply --no-index --whitespace=error "$proof/list.patch"; fi
    export LOOM_RUST_LIBRARY="$RUNNER_TEMP/libraries/$label" LOOM_PHYSICS_LIBRARY="$RUNNER_TEMP/libraries/$label"
    export QA_PIXEL_DIR="$RUNNER_TEMP/$label/images" QA_OVERLAP_DIR="$RUNNER_TEMP/$label/overlap"
    mkdir -p "$LOOM_RUST_LIBRARY" "$QA_PIXEL_DIR" "$QA_OVERLAP_DIR"
    bash Scripts/build-rust.sh
    cp rust/target/release/libloom_bridge.a "$LOOM_RUST_LIBRARY"
    bash Scripts/build-rust.sh --check
    cat "$RUNNER_TEMP/Package.swift" "$proof/DebugTargets.swift" > Package.swift
    rc=0
    swift test "${swiftflags[@]}" --scratch-path "$RUNNER_TEMP/debug" --filter RustPageChangeTests > "$RUNNER_TEMP/$label/log" || rc=$?
    test "$(grep -c '^QA-29-FADE ' "$RUNNER_TEMP/$label/log")" = 56
    grep 'Executed 17 tests' "$RUNNER_TEMP/$label/log" | tail -1
    grep '^QA-' "$RUNNER_TEMP/$label/log" > "$RUNNER_TEMP/$label/pixels.txt"
    if [ "$label" = after ]; then
        test "$rc" = 0
        test "$(grep -c '^QA-RGBA .* different=0$' "$RUNNER_TEMP/$label/pixels.txt")" = 100
        test "$(grep -c '^QA-OVERLAP .* different=0$' "$RUNNER_TEMP/$label/pixels.txt")" = 24
    else
        test "$rc" != 0
    fi
done
git apply --no-index --reverse "$proof/list.patch"
cat "$RUNNER_TEMP/Package.swift" "$proof/ReleaseTargets.swift" > Package.swift
for label in before after; do
    if [ "$label" = after ]; then git apply --no-index --whitespace=error "$proof/list.patch"; fi
    export LOOM_RUST_LIBRARY="$RUNNER_TEMP/libraries/$label" LOOM_PHYSICS_LIBRARY="$RUNNER_TEMP/libraries/$label"
    bash Scripts/build-rust.sh --check
    swift build -c release --product OpacityRelease "${swiftflags[@]}" --scratch-path "$RUNNER_TEMP/opt"
    cp "$RUNNER_TEMP/opt/release/OpacityRelease" "$RUNNER_TEMP/release-$label"
    printf '%s\n' "$RUNNER_TEMP/release-$label" > "$RUNNER_TEMP/$label.path"
done
for label in before after; do "$RUNNER_TEMP/release-$label" "$label" 0 > "$RUNNER_TEMP/$label-warmup.log"; done
bash "$proof/run-bench.sh"
