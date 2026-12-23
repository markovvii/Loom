#if os(Linux) || os(Windows)
import Loom3D
import LoomCore
@testable import LoomDesktop
import LoomUI
import XCTest

final class SceneModelTests: XCTestCase {
    private final class Models: LoomModelAssetSource {
        let modelAssetScope = UUID().uuidString
        let payload = DemoCharacter3D.payload().encoded()

        func modelPayloadData(named name: String) -> Data? {
            name == "hero.glb" ? payload : nil
        }
    }

    private let size = CGSize(width: 96, height: 96)

    private func scene(_ model: String, handlers: String = "") throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("scene.loom")
        try """
        \(handlers)
        Scene3D(camera: .ortho(size: 4, position: [0, 1.5, 10], target: [0, 1.5, 0]), background: "#00000000", shadows: false) {
            Light(.ambient, intensity: 1)
            \(model)
        }.frame(width: 96, height: 96)
        """.write(to: file, atomically: true, encoding: .utf8)
        return file
    }

    func testModelsManifestResolvesBesideTheManifestAndDrawsWithoutAClock() throws {
        let file = try scene(#"Model("hero.glb")"#)
        let assets = file.deletingLastPathComponent().appendingPathComponent("assets")
        try FileManager.default.createDirectory(at: assets, withIntermediateDirectories: false)
        let manifest = assets.appendingPathComponent("models.json")
        try #"{"hero.glb":"./hero.tgm3"}"#.write(to: manifest, atomically: true, encoding: .utf8)
        try DemoCharacter3D.payload().encoded().write(to: assets.appendingPathComponent("hero.tgm3"))
        let screen = try Screen(Options([file.path, "--models", manifest.path]))
        screen.clock.uptime = { 0 }
        screen.frame(size, scale: 1, time: 0)
        let scenes = try XCTUnwrap(screen.scenes)
        let picture = try XCTUnwrap(scenes.picture(0))
        XCTAssertEqual([picture.width, picture.height], [96, 96])
        XCTAssertEqual(picture.pixels[(54 * picture.width + 48) * 4 + 3], 255)
        XCTAssertEqual(picture.pixels[3], 0)
        XCTAssertFalse(scenes.isRunning)
        XCTAssertNil(screen.clock.next)
    }

    func testManifestRejectsRawModelFilesAndTooManyEntries() throws {
        let file = try scene(#"Model("hero.glb")"#)
        let folder = file.deletingLastPathComponent()
        let manifest = folder.appendingPathComponent("models.json")
        try Data("glTF".utf8).write(to: folder.appendingPathComponent("hero.glb"))
        let options = [file.path, "--models", manifest.path]
        try #"{"hero.glb":"hero.glb"}"#.write(to: manifest, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try Options(options)) { XCTAssertTrue(String(describing: $0).contains("LoomModelPayload")) }
        let entries = Dictionary(uniqueKeysWithValues: (1...65).map { ("asset\($0)", "hero.glb") })
        try JSONEncoder().encode(entries).write(to: manifest)
        XCTAssertThrowsError(try Options(options)) { XCTAssertTrue(String(describing: $0).contains("64")) }
    }

    func testHostModelJumpsReportsBothEventsAndComesToRest() throws {
        let file = try scene(#"Model("hero.glb").play("jump", loop: false).id("player")"#,
                             handlers: #"on animationEvent(name, id) { emit("motion", name, id) }"#)
        var options = try Options([file.path])
        options.models = Models()
        let screen = try Screen(options)
        screen.clock.uptime = { 0 }
        var events: [String] = []
        screen.emitted = { name, args in
            events.append(([name] + args.map(\.text)).joined(separator: " "))
            return true
        }
        screen.frame(size, scale: 1, time: 0)
        let scenes = try XCTUnwrap(screen.scenes)
        func top() throws -> Int {
            let picture = try XCTUnwrap(scenes.picture(0))
            let first = try XCTUnwrap(stride(from: 3, to: picture.pixels.count, by: 4).first { picture.pixels[$0] > 0 })
            return first / (4 * picture.width)
        }
        let standing = try top()
        XCTAssertTrue(scenes.isRunning)
        for step in 1...60 {
            screen.clock.advance(to: Double(step) / 60)
            if step == 24 {
                screen.frame(size, scale: 1, time: screen.clock.advanced)
                XCTAssertEqual(events, ["motion takeoff player"])
                XCTAssertLessThan(try top(), standing - 10)
            }
        }
        screen.frame(size, scale: 1, time: screen.clock.advanced)
        XCTAssertEqual(events, ["motion takeoff player", "motion land player"])
        XCTAssertEqual(try top(), standing)
        XCTAssertFalse(scenes.isRunning)
        XCTAssertNil(screen.clock.next)
    }
}
#endif
