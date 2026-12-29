
let opacityModules: Set<String> = [
    "LoomBenchSupport",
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

package.targets.append(.executableTarget(name: "OpacityRelease", dependencies: ["LoomUI", "LoomCore", "LoomCompiler", "LoomBenchSupport"], path: "QABench"))
package.products.append(.executable(name: "OpacityRelease", targets: ["OpacityRelease"]))
