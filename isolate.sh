#!/bin/bash
# Run in an unpacked git archive on the runner. Leave the upstream checkout intact.
set -euo pipefail
checks="$(cd "$(dirname "$0")" && pwd)"
test ! -e .git
test ! -e OpacityTests
git apply --no-index --whitespace=error --check "$checks/probe-current.patch" "$checks/own.patch"

# The macOS dependencies of LoomUI, LoomCompiler and the two build plugins at f590d6754.
# Keep their original source paths, resources, flags, plugins and linker settings.
cat >> Package.swift <<'SWIFT'

let opacityModules: Set<String> = [
    "LoomCore", "LoomCompiler", "LoomUI", "LoomCoreAnimationCA",
    "CLoomBridge", "LoomBridge", "LoomRustLibrary", "CLoomMacDisplay",
    "LoomCoreAnimation", "LoomAtomic", "LoomGlassHosting", "LoomGeometry",
    "LoomNavigation", "LoomLayoutPlans", "LoomPlans", "loom-plans",
    "LoomGame", "LoomTiledImport", "LoomAsepriteImport", "LoomWireBytes",
    "LoomSIMD", "LoomPortableSIMD"
]
package.products = package.products.filter { opacityModules.contains($0.name) }
package.targets = package.targets.filter { opacityModules.contains($0.name) }
precondition(Set(package.targets.map { $0.name }) == opacityModules)
package.targets.append(.testTarget(name: "LoomUITests", dependencies: [
    "LoomCompiler", "LoomCore", "LoomUI", "LoomCoreAnimationCA"
], path: "OpacityTests"))
SWIFT

# Copy the stock helpers and two complete neighbouring controls verbatim. Source
# ranges refer to the unpatched revision. Apply the probe only to a staging copy.
mkdir OpacityTests
stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
tests=Tests/LoomUITests
pages="$tests/RustPageChangeTests.swift"
mkdir -p "$stage/$tests"
cp "$pages" "$stage/$pages"
(cd "$stage" && git apply --no-index --whitespace=error "$checks/probe-current.patch")
{
    sed -n '1,7p' "$pages"
    sed -n '3p;47,57p;153,160p;451,465p' "$tests/TestSupport.swift"
    sed -n '20,23p;34,38p;41p;43p;45p;47,54p;569,592p;799,812p;3172,3179p' "$pages"
    sed -n '/^    func testQAListOpacityOwn(/,/^    func testAViewOfTheAppTakesItsOwnOpacityOnceAsInSwift(/{
        /^    func testAViewOfTheAppTakesItsOwnOpacityOnceAsInSwift(/!p
    }' "$stage/$pages"
    printf '}\n#endif\n'
} > OpacityTests/RustPageChangeTests.swift
test "$(grep -c '^    func test' OpacityTests/RustPageChangeTests.swift)" = 6
