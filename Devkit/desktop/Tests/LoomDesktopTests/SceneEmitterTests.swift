#if os(Linux) || os(Windows)
import CLoomHost
@testable import LoomDesktop
import LoomCompiler
import XCTest

final class SceneEmitterTests: XCTestCase {
    private let source = """
    Scene3D(camera: .ortho(size: 4, position: [0, 0, 10]), paused: true) {
        Emitter3D(image: "resource:particles.png", frames: [2, 1], rate: 2, life: 3, velocity: 0, size: 0.5, warmUp: 0.6)
    }.frame(width: 96, height: 96)
    """

    private func centre(_ screen: Screen) throws -> SIMD4<UInt8> {
        let frame = try XCTUnwrap(screen.scenes?.picture(0))
        let i = (frame.height / 2 * frame.width + frame.width / 2) * 4
        let pixels = frame.pixels
        guard pixels.indices.contains(i + 3) else { XCTFail("No scene picture"); return .zero }
        return SIMD4(pixels[i], pixels[i + 1], pixels[i + 2], pixels[i + 3])
    }

    func testAPausedEmitterTracksTheFirstCellWhenTheHostReplacesItsPixels() throws {
        let size = CGSize(width: 96, height: 96)
        let screen = try Screen(document: LoomCompiler.compile(source), title: "", size: size, state: [:])
        let id = loom_image_create()
        defer { loom_image_close(id) }
        screen.images.host = { name, _ in
            guard name == "resource:particles.png" else { return nil }
            return HostPicture(id: id, next: loom_image_width(id) == 0 ? 0.1 : nil)
        }
        screen.frame(size, scale: 1, time: 0)
        XCTAssertEqual(screen.painter.wake, 0.1)
        XCTAssertEqual(try centre(screen), .zero)
        let red: [UInt8] = [255, 0, 0, 255], blue: [UInt8] = [0, 0, 255, 255]
        for (first, last) in [(red, blue), (blue, red)] {
            let rgba = first + first + last + last
            XCTAssertTrue(loom_image_show(id, 4, 1, rgba, rgba.count))
            screen.frame(size, scale: 1, time: 0)
            XCTAssertNil(screen.painter.wake)
            XCTAssertEqual(try centre(screen), SIMD4<UInt8>(first))
        }
        screen.images.host = nil
        screen.frame(size, scale: 1, time: 0)
        XCTAssertEqual(try centre(screen), .zero)
        XCTAssertNil(screen.clock.next)
    }

    func testASheetFromTheMediaManifestKeepsItsPremultipliedColour() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let devkit = (0..<4).reduce(URL(fileURLWithPath: #filePath)) { path, _ in path.deletingLastPathComponent() }
        try FileManager.default.copyItem(at: devkit.appendingPathComponent("media/fixtures/sample.png"), to: folder.appendingPathComponent("sheet.png"))
        let page = folder.appendingPathComponent("scene.loom"), media = folder.appendingPathComponent("media.json")
        try Data(source.utf8).write(to: page)
        try Data(#"{"resource:particles.png":"sheet.png"}"#.utf8).write(to: media)
        let options = try Options([page.path, "--media", media.path, "--size", "96x96", "--scale", "1", "--shot", folder.appendingPathComponent("scene.png").path])
        let screen = try Screen(options)
        XCTAssertTrue(try Desktop.run(screen, options))
        XCTAssertEqual(try centre(screen), SIMD4(126, 64, 32, 127))
    }
}
#endif
