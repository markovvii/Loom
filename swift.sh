set -euo pipefail
export LANG=C.UTF-8
case "$SUITE" in
  desktop) sub="/Devkit/desktop"; target=LoomDesktopTests;;
  portable) sub=""; target=LoomUIPortableTests;;
  *) exit 2;;
esac
mkdir -p ../target/release
native=$(cd ../target && pwd)
root=$(cd .. && pwd)
export PATH="$native/release:$PATH"
linker=()
if [[ $RUNNER_OS == Windows ]]; then
    export CARGO_TARGET_DIR="$(cygpath -m "$native")"
    export LOOM_RUST_LIBRARY="$CARGO_TARGET_DIR/release" LOOM_HOST_LIBRARY="$CARGO_TARGET_DIR/release"
    export MSYS2_ARG_CONV_EXCL="/STACK:;/MANIFEST:;/MANIFESTINPUT:"
    linker=(-Xlinker /STACK:8388608)
    if [[ $SUITE == desktop ]]; then
        linker+=(-Xlinker /MANIFEST:EMBED -Xlinker "/MANIFESTINPUT:$(cygpath -m "$root/case/Loom/Devkit/desktop/windows/Tests.manifest")")
    fi
else
    export CARGO_TARGET_DIR="$native"
    export LOOM_RUST_LIBRARY="$native/release" LOOM_HOST_LIBRARY="$native/release"
    export LD_LIBRARY_PATH="$native/release${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
fi
package="$root/case/Loom$sub"
if [[ $1 == host ]]; then
    swift --version | tee -a ../logs/toolchain
    if [[ $SUITE == portable ]]; then
        cargo build --release --locked --manifest-path rust/Cargo.toml -p loom-bridge --features language-server 2>&1 | tee ../logs/cargo.log | tail -22
        if [[ $RUNNER_OS == Linux ]]; then
            bash Scripts/build-rust.sh --check
            sha256sum "$native/release/libloom_bridge.a" | tee ../logs/native.sha
        else
            sha256sum "$native/release/loom_bridge.lib" | tee ../logs/native.sha
        fi
    else
        (cd Devkit/gpui && cargo rustc --release --locked --lib --crate-type cdylib --features capture,loom-bridge/language-server) 2>&1 | tee ../logs/cargo.log | tail -22
        if [[ $RUNNER_OS == Windows ]]; then
            cp "$native/release/loom_gpui.dll.lib" "$native/release/loom_gpui.lib"
            cmp "$native/release/loom_gpui.dll.lib" "$native/release/loom_gpui.lib"
            sha256sum "$native/release/"loom_gpui.{dll,dll.lib,lib} | tee ../logs/native.sha
        else
            sha256sum "$native/release/libloom_gpui.so" | tee ../logs/native.sha
        fi
    fi
    exit 0
fi
sha256sum -c ../logs/native.sha
# Swift 6.2.3's LLVM verifier rejects an SLP pair in stock LoomUI on Linux.
# Keep Release, its assertions and Swift optimizations. Change only that LLVM pass.
opts=(-c release -Xswiftc -enable-testing -j 2)
if [[ ${SWIFT_VANILLA:-0} == 1 ]]; then
    swift --version | tee -a ../logs/toolchain | grep -F '6.4.4'
else
    opts+=(-Xswiftc -Xllvm -Xswiftc -vectorize-slp=false)
    if [[ $RUNNER_OS == Windows ]]; then
        # 6.2.3+Asserts aborts in IRGenDebugInfo.cpp:3642 for HostedPaintOrder.restacked.
        opts+=(-Xswiftc -gnone)
    fi
fi
printf 'Swift options %s\n' "${opts[*]}" | tee -a ../logs/toolchain
if [[ $1 == window ]]; then exec bash ../checks/window.sh; fi
if [[ $1 == build ]]; then
    # Export an isolated test copy. The staged tree and all Swift source files stay intact.
    test ! -e ../case
    mkdir -p ../case/Loom
    git checkout-index --all --prefix=../case/Loom/
    test -s "$package/Package.swift"
    echo "package.targets.removeAll { \$0.type == .test && \$0.name != \"$target\" }" >> "$package/Package.swift"
    if [[ $SUITE == desktop ]]; then
        # The unrelated text morph suite accesses LoomAccessibilityRole.crossing under DEBUG only.
        grep -F 'LoomAccessibilityRole.crossing' "$package/Tests/$target/HostedTextMorphTests.swift"
        if [[ ${MENU_FIX:-0} == 1 ]]; then
            # Keep the five suites, their shared helpers, and the supplier of prepareDesktopText().
            cat >> "$package/Package.swift" <<'SWIFT'
let selectedSuites = ["LayerStageTests.swift", "SlotFadeStageTests.swift", "ImageMaskTests.swift", "RustHostedGradientSpaceTests.swift", "HostImageTests.swift", "TypesetterTests.swift"]
let desktopFiles = try FileManager.default.contentsOfDirectory(atPath: Context.packageDirectory + "/Tests/LoomDesktopTests")
package.targets.first { $0.name == "LoomDesktopTests" }!.exclude += desktopFiles.filter { $0.hasSuffix("Tests.swift") && !selectedSuites.contains($0) }.sorted()
SWIFT
        else
            echo 'package.targets.first { $0.name == "LoomDesktopTests" }!.exclude.append("HostedTextMorphTests.swift")' >> "$package/Package.swift"
        fi
    fi
    diff -u ".$sub/Package.swift" "$package/Package.swift" > ../logs/test-manifest.patch || test $? = 1
    cat ../logs/test-manifest.patch
    git -c core.fileMode=false --work-tree="$root/case/Loom" diff --exit-code -- . ':(exclude)Package.swift' ':(exclude)Devkit/desktop/Package.swift'
    if [[ $QA_PHASE != joint ]]; then
        check="$package/Tests/LoomUIPortableTests/ShapeHotPathTests.swift"
        test ! -e "$check"
        cp ../checks/HotPath.swift "$check"
        sha256sum "$check" | tee ../logs/hot-test.sha
    fi
    code=0
    (cd "$package" && swift build --build-tests "${opts[@]}" "${linker[@]}") > ../logs/build.log 2>&1 || code=$?
    if [[ "$code" != 0 ]]; then
        grep -m12 -E 'Assertion failed|Instruction does not|Broken module found|error: |fatal error|undefined reference|unresolved external|LNK[0-9]{4}|cannot find' ../logs/build.log | cut -c1-430 || true
        tail -10 ../logs/build.log | cut -c1-300
        exit "$code"
    fi
    tail -4 ../logs/build.log | cut -c1-300
    exit 0
fi
if [[ $1 == lifetime ]]; then
    test "$SUITE" = portable
    witness="$package/Tests/LoomUIPortableTests/ShapeLifetimeWitnessTests.swift"
    test ! -e "$witness"
    cp ../checks/Lifetime.swift "$witness"
    trap 'rm -f -- "$witness"' EXIT
    sha256sum ../checks/Lifetime.swift "$witness" | tee ../logs/lifetime.sha
    code=0
    (cd "$package" && swift test "${opts[@]}" "${linker[@]}" --filter ShapeLifetimeWitnessTests --disable-swift-testing) > ../logs/lifetime.log 2>&1 || code=$?
    grep -m18 -E 'error: |fatal error|^Test Case |^ARC |Executed [0-9]+ test' ../logs/lifetime.log | cut -c1-370 || true
    if [[ "$code" != 0 ]]; then tail -12 ../logs/lifetime.log | cut -c1-300; exit "$code"; fi
    test "$(grep -c '^ARC 64 cycles at' ../logs/lifetime.log)" = 8
    grep -E "Test Case '.*testReleasingAnActualShapeOrGradientMaskDropsItsRaster' passed" ../logs/lifetime.log
    exit 0
fi
test "$1" = test
if [[ $RUNNER_OS == Windows ]]; then
    export SHELL_BINARY="$(cygpath -m "$BASH")"
    python -Bu ../checks/swift.py
else
    xvfb-run -a -s '-screen 0 1600x1000x24' python3 -Bu ../checks/swift.py
fi
