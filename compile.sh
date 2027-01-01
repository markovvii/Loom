set -eu -o pipefail
mkdir -p logs runner
test "$(git -C loom rev-parse HEAD)" = "$BASE"
test "$(git -C app rev-parse HEAD)" = "$CLIENT"
source=loom/Devkit/desktop
suite=loom/Devkit/qa-portal
cp -a --reflink=auto "$source" "$suite"
cat >> "$suite/Package.swift" <<'SWIFT'

package.targets.removeAll { !["HostInput", "LinuxPortal", "LinuxPortalTests"].contains($0.name) }
package.products.removeAll { $0.name != "LinuxPortal" }
SWIFT
cp check/LinuxBoardMeasurements.swift "$suite/Tests/LinuxPortalTests/"
cmp "$source/Tests/LinuxPortalTests/ClipboardTests.swift" "$suite/Tests/LinuxPortalTests/ClipboardTests.swift"
diff -qr "$source/Sources" "$suite/Sources"
export LOOM_PLATFORM_SERVICES="$PWD/app/packages/PlatformServices"
export LOOM_RUST_LIBRARY="$PWD/bridge" LOOM_HOST_LIBRARY="$PWD/libs/before"
export LD_LIBRARY_PATH="$LOOM_HOST_LIBRARY"
sha256sum "$suite/Tests/LinuxPortalTests/ClipboardTests.swift" "$suite/Tests/LinuxPortalTests/LinuxBoardMeasurements.swift" "$LOOM_RUST_LIBRARY/libloom_bridge.a" |tee logs/swift-inputs.txt
swift build --package-path "$suite" --build-tests -c release -Xswiftc -enable-testing -j 4 >logs/compile.txt 2>&1 || {
  grep -m15 -a -A4 'error:' logs/compile.txt |cut -c1-320 || true
  tail -18 logs/compile.txt |cut -c1-380
  exit 1
}
tail -4 logs/compile.txt
out="$(swift build -c release --show-bin-path --package-path "$suite")"
ls -lh "$out" > logs/products.txt
grep -E 'LinuxPortalTests|[.]so|test-runner' logs/products.txt
cp "$out"/LinuxPortalTests-test-runner "$out"/LinuxPortalTests.so runner/
tar -czf suite.tgz runner
git -C loom diff --exit-code
