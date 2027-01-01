set -euo pipefail
test "$SUITE" = desktop
source=Devkit/desktop/fixtures/keyframes.mask-rect.loom
test "$(git hash-object "$source")" = 2abaa82e068c652b50ccfd4371196c8d762c868f
test "$(git rev-parse "HEAD:$source")" = "$(git hash-object "$source")"
if [[ ! -d ../case/Loom ]]; then
   mkdir -p ../case/Loom
   git checkout-index --all --prefix=../case/Loom/
fi
d=../case/Loom/Devkit/desktop
target=LoomShapeSmoke
manifest="$d/Package.swift"
test -f "$manifest"
line=$(grep '^package.targets.append(.executableTarget(name: "HostedEditorInput"' "$manifest")
test -n "$line"
mkdir "$d/Tests/shape-smoke"
cp ../checks/Witness.swift "$d/Tests/shape-smoke/main.swift"
echo >> "$manifest"
echo "$line" | sed -e 's/HostedEditorInput/LoomShapeSmoke/' -e 's|Tests/ime/hosted|Tests/shape-smoke|' >> "$manifest"
grep -F 'executableTarget(name: "LoomShapeSmoke"' "$manifest"
diff -u Devkit/desktop/Package.swift "$manifest" > ../logs/witness-manifest.patch || test $? = 1
if [[ ${MENU_FIX:-0} == 1 ]]; then
    bash ../checks/menu.sh
else
    git -c core.fileMode=false --work-tree="$(cd ../case/Loom && pwd)" diff --exit-code -- . ':(exclude)Devkit/desktop/Package.swift'
fi
sha256sum ../checks/Witness.swift "$source" | tee ../logs/witness.sha
shape=$(grep 'mask.path = LoomShapePath(data:' ../checks/Witness.swift|cut -d'"' -f2)
test -n "$shape"
grep -F "$shape" Devkit/desktop/Tests/LoomDesktopTests/LayerStageTests.swift | head -1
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
code=0
(cd "$d" && swift build --product "$target" "${opts[@]}") > ../logs/witness-build.log 2>&1 || code=$?
if [[ "$code" != 0 ]]; then
    grep -m12 -E 'Assertion failed|Instruction does not|Broken module found|error: |fatal error|undefined reference|unresolved external|LNK[0-9]{4}|cannot find' ../logs/witness-build.log | cut -c1-430 || true
    tail -10 ../logs/witness-build.log | cut -c1-300
    exit "$code"
fi
tail -6 ../logs/witness-build.log | cut -c1-180
if [[ $RUNNER_OS == Windows ]]; then
    python -c "from PIL import Image,ImageGrab" || python -m pip install --only-binary=:all: Pillow
    python -Bu ../checks/window.py
else
    xvfb-run -a -s '-screen 0 1280x1024x24' dbus-run-session -- /usr/bin/python3 -Bu ../checks/window.py
fi
