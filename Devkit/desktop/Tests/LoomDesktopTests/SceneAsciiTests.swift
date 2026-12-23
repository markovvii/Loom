#if os(Linux) || os(Windows)
@testable import LoomDesktop
import LoomCompiler
import LoomCore
import XCTest

final class SceneAsciiTests: XCTestCase {
    func testStillSceneDrawsRepeatedGlyphsWithRealFontCoverageAndCanSwitchBack() throws {
        prepareDesktopText()
        let source = """
        state effect = true
        Scene3D(camera: .ortho(size: 4, position: [0, 0, 10], target: [0, 0, 0]), paused: true) {
            Mesh(.box).size([12, 12, 1]).material(.unlit("#ff0000"))
        }.ascii(effect, cell: [12, 16], ramp: "#", edges: false, crisp: true).frame(width: 117, height: 79)
        """
        let size = CGSize(width: 117, height: 79)
        let screen = try Screen(document: LoomCompiler.compile(source), title: "", size: size, state: [:])
        screen.frame(size, scale: 1, time: 0)
        let scenes = try XCTUnwrap(screen.scenes)
        let result = try XCTUnwrap(scenes.picture(0))
        XCTAssertEqual(result.width, 117)
        XCTAssertEqual(result.height, 79)
        XCTAssertFalse(scenes.isRunning)
        let image = result.pixels
        guard image.count == 117 * 79 * 4 else { return XCTFail("Unexpected frame size") }
        var values = Set<UInt8>()
        for y in 0..<16 {
            for x in 0..<12 {
                let i = (y * 117 + x) * 4
                values.insert(image[i])
                XCTAssertEqual(image[i], image[i + 12 * 4])
                XCTAssertEqual(image[i + 3], 255)
            }
        }
        XCTAssertGreaterThan(values.count, 2)
        screen.runtime.set("effect", .bool(false))
        screen.frame(size, scale: 1, time: 0.05)
        let plain = try XCTUnwrap(scenes.picture(0))
        XCTAssertNotEqual(plain.pixels, image)
        XCTAssertEqual(Array(plain.pixels.prefix(4)), [255, 0, 0, 255])
        XCTAssertFalse(scenes.isRunning)
    }
}
#endif
