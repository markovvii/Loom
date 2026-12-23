@testable import LoomDesktop
import CLoomHost
import LoomCompiler
import XCTest

final class CornerTests: XCTestCase {
    private func shot(_ body: String) throws -> Data {
        let screen = try Screen(document: LoomCompiler.compile("ZStack { \(body) }.fillWidth().fillHeight().background(\"#ffffff\")"), title: "", size: CGSize(width: 120, height: 80), state: [:])
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        defer { try? FileManager.default.removeItem(at: file) }
        XCTAssertTrue(try Desktop.run(screen, Options(["corner.loom", "--shot", file.path])))
        return try Data(contentsOf: file)
    }

    private func clipped(_ content: String, _ radius: Int) -> String {
        "ZStack { ZStack { \(content) }.frame(width: 80, height: 40).cornerRadius(\(radius)).clip() }"
    }

    func testARoundedClipCutsEveryKindOfContent() throws {
        try XCTSkipUnless(loom_glass_supported())
        let contents = [
            "Path(\"M0 0 L80 0 L80 40 L0 40 Z\").fill(\"#2060c0\").frame(width: 80, height: 40)",
            "Rect().gradient(type: \"radial\", colors: [\"#ffff00\", \"#c03020\"]).frame(width: 80, height: 40)",
            "Rect().frame(width: 80, height: 40).border(\"#2060c0\", 6, dash: [500, 1])",
            "Text(\"🙂\").font(50).offset(x: -24)", "Text(\"M\").font(40).weight(.bold).offset(x: -28)",
            "Circle().fill(\"#2060c0\").frame(width: 20, height: 20).shadow(color: \"#000000\", radius: 14, x: 30, y: 10, opacity: 1)",
        ]
        for content in contents {
            XCTAssertNotEqual(try shot(clipped(content, 20)), try shot(clipped(content, 0)), content)
        }
    }

    func testContentAwayFromTheCornersIsDrawnAsBefore() throws {
        let inside = "Text(\"abc\").font(12)"
        XCTAssertEqual(try shot(clipped(inside, 6)), try shot(clipped(inside, 0)))
    }

    func testFillAndCenterImagesRoundCornersWithoutExplicitClip() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let sample = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../media/fixtures/sample.jpg").standardizedFileURL
        try FileManager.default.copyItem(at: sample, to: folder.appendingPathComponent("sample.jpg"))
        try Data(#"{"photo": "sample.jpg"}"#.utf8).write(to: folder.appendingPathComponent("media.json"))
        let svgIcon = ##"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 120 120"><rect x="0" y="0" width="120" height="120" fill="#2060c0"/></svg>"##
        try Data(svgIcon.utf8).write(to: folder.appendingPathComponent("tile.svg"))

        func render(_ name: String, mode: String, radius: Int, clip: Bool) throws -> Data {
            let page = folder.appendingPathComponent("page.loom")
            let clipMod = clip ? ".clip()" : ""
            let source = "ZStack { Image(\"\(name)\").contentMode(\"\(mode)\").frame(width: 80, height: 80).cornerRadius(\(radius))\(clipMod) }.fillWidth().fillHeight().background(\"#ffffff\")"
            try Data(source.utf8).write(to: page)
            let out = folder.appendingPathComponent(UUID().uuidString + ".png")
            let options = try Options([page.path, "--media", folder.appendingPathComponent("media.json").path, "--icons", folder.path, "--size", "120x120", "--scale", "1", "--shot", out.path])
            XCTAssertTrue(try Desktop.run(Screen(options), options))
            return try Data(contentsOf: out)
        }

        for mode in ["fill", "center"] {
            let rounded = try render("photo", mode: mode, radius: 40, clip: false)
            let clipped = try render("photo", mode: mode, radius: 40, clip: true)
            let square = try render("photo", mode: mode, radius: 0, clip: false)
            XCTAssertEqual(rounded, clipped, mode)
            XCTAssertNotEqual(rounded, square, mode)

            let svgRounded = try render("tile", mode: mode, radius: 40, clip: false)
            let svgClipped = try render("tile", mode: mode, radius: 40, clip: true)
            let svgSquare = try render("tile", mode: mode, radius: 0, clip: false)
            XCTAssertEqual(svgRounded, svgClipped, "svg " + mode)
            XCTAssertNotEqual(svgRounded, svgSquare, "svg " + mode)
        }

        for mode in ["fit", "stretch"] {
            let unclipped = try render("photo", mode: mode, radius: 40, clip: false)
            let square = try render("photo", mode: mode, radius: 0, clip: false)
            XCTAssertEqual(unclipped, square, mode)
        }
    }
}
