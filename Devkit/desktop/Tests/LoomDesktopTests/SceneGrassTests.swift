#if os(Linux) || os(Windows)
@testable import LoomDesktop
import LoomCompiler
import LoomCore
import XCTest

final class SceneGrassTests: XCTestCase {
    func testGlyphGrassDrawsAroundAHoleAndOnlyRunsWhileSwaying() throws {
        prepareDesktopText()
        let source = """
        state holes = [[0, 0, 3.5]]
        state breeze = 0
        state stopped = false
        Scene3D(camera: .perspective(fov: 40, position: [0, 6, 9], target: [0, 0, 0]), background: "#000000", shadows: false, paused: stopped) {
            Light(.ambient, intensity: 0.6)
            Light(.directional, intensity: 0.8, direction: [-0.3, -1, -0.4])
            GlyphGrass(area: [14, 14], density: 30, colors: ["#30ff60"], height: 0.5, patches: 0, sway: breeze, holes: holes)
        }.frame(width: 240, height: 180)
        """
        let size = CGSize(width: 240, height: 180)
        let screen = try Screen(document: LoomCompiler.compile(source), title: "", size: size, state: [:])
        screen.frame(size, scale: 2, time: 0)
        let scenes = try XCTUnwrap(screen.scenes)
        func green(at y: Int, radius: Int) throws -> Int {
            let frame = try XCTUnwrap(scenes.picture(0))
            guard frame.width == 480, frame.height == 360, frame.pixels.count == 480 * 360 * 4 else {
                XCTFail("Expected a 480 × 360 RGBA frame")
                return 0
            }
            var count = 0
            for row in (y - radius)..<(y + radius) {
                for x in (240 - radius)..<(240 + radius) {
                    let i = (row * frame.width + x) * 4
                    let green = Int(frame.pixels[i + 1])
                    if green > 60 && green > Int(frame.pixels[i]) + 40 { count += 1 }
                }
            }
            return count
        }
        XCTAssertGreaterThan(try green(at: 81, radius: 20), 120)
        XCTAssertLessThan(try green(at: 190, radius: 12), 10)
        XCTAssertFalse(scenes.isRunning)
        screen.runtime.set("holes", .list([]))
        screen.frame(size, scale: 2, time: 0.05)
        XCTAssertGreaterThan(try green(at: 190, radius: 12), 40)
        XCTAssertFalse(scenes.isRunning)
        screen.runtime.set("breeze", .int(1))
        screen.frame(size, scale: 2, time: 0.1)
        XCTAssertTrue(scenes.isRunning)
        screen.runtime.set("stopped", .bool(true))
        screen.frame(size, scale: 2, time: 0.15)
        XCTAssertFalse(scenes.isRunning)
    }
}
#endif
