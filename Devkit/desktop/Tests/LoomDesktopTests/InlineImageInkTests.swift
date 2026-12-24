@testable import LoomDesktop
import CLoomHost
import LoomCompiler
import LoomCore
import XCTest

final class InlineImageInkTests: XCTestCase {
    private let size = CGSize(width: 300, height: 100)

    func testRepeatedPictureFollowsItsRunAcrossColourAndThemeChanges() throws {
        prepareDesktopText()
        let source = """
        state swap = false
        VStack {
            Text(spans: [
                ["text": "#", "image": "badge", "color": swap ? "accent" : "text"],
                ["text": "#", "image": "badge", "color": swap ? "text" : "accent"],
                ["text": "#", "emoji": "badge", "link": "open"],
                ["text": "#", "image": "badge"],
                ["text": "#", "image": "badge", "color": "#00000000"]
            ]).color(.red)
            Image("badge").frame(width: 16, height: 16)
        }
        """
        let screen = try Screen(document: LoomCompiler.compile(source), title: "", size: size, state: [:])
        var inks = [Ink?]()
        screen.draw { name, canvas, _ in
            XCTAssertEqual(name, "badge")
            inks.append(canvas.inlineInk)
            return true
        }
        func frame(_ time: Double) -> [Ink?] {
            inks.removeAll()
            screen.frame(size, scale: 1, time: time)
            return inks
        }
        let day = screen.type.palette
        XCTAssertEqual(frame(0), ["text", "accent", "link", "red"].map { day.colors[$0] } + [.some(.clear), nil])
        screen.runtime.set("swap", .bool(true))
        XCTAssertEqual(frame(1), ["accent", "text", "link", "red"].map { day.colors[$0] } + [.some(.clear), nil])
        screen.repaint(dark: true)
        let night = screen.type.palette
        XCTAssertEqual(frame(2), ["accent", "text", "link", "red"].map { night.colors[$0] } + [.some(.clear), nil])
    }

    func testSpoilerRevealFadesTheImageOnceAndKeepsItsTextSelectable() throws {
        prepareDesktopText()
        let source = """
        Text { Span("⭐").image("badge").color("#0088ff80").spoiler() }
            .selectable().frame(width: 300, height: 100).textAlign(.center)
        """
        let screen = try Screen(document: LoomCompiler.compile(source), title: "", size: size, state: [:])
        var opacity = [Double]()
        screen.draw { _, canvas, _ in
            XCTAssertEqual(canvas.inlineInk, Ink(rgba: 0x0088ff80))
            opacity.append(canvas.alpha)
            return true
        }
        screen.frame(size, scale: 1, time: 0)
        XCTAssertTrue(opacity.isEmpty)
        screen.type.spoilers.reveal(screen.runtime.root)
        screen.frame(size, scale: 1, time: Spoilers.duration / 2)
        screen.frame(size, scale: 1, time: Spoilers.duration)
        XCTAssertEqual(opacity, [0.5, 1])
        let middle = CGPoint(x: size.width / 2, y: size.height / 2)
        screen.down(middle, button: 0, clicks: 2, modifiers: 0)
        screen.up(middle, button: 0, clicks: 2, modifiers: 0)
        XCTAssertEqual(screen.selectedText, "⭐")
    }

    func testHostCanTintOneUseOfAPictureAndDeclineTheOther() throws {
        let source = """
        Text { Span("#").image("template").color("#33cc4480"); Span("#").image("photo").color(.blue) }
        """
        func shot(useFallback: Bool = false, _ tint: @escaping (Canvas) -> Ink?) throws -> Data {
            let stage = try PaintStage(source)
            let id = loom_image_create()
            defer { loom_image_close(id) }
            XCTAssertTrue(loom_image_show(id, 1, 1, [255, 0, 0, 128], 4))
            var usedFallback = false
            stage.painter.images.host = { name, _ in
                usedFallback = true
                XCTAssertEqual(name, "photo")
                return HostPicture(id: id)
            }
            stage.painter.art = { name, canvas, rect in
                if name == "photo", useFallback { return false }
                return canvas.image(id, rect, picture: rect, Radii(), time: 0, tint: name == "template" ? tint(canvas) : nil)
            }
            let image = try stage.shot()
            XCTAssertEqual(usedFallback, useFallback)
            return image
        }
        let painted = try shot(useFallback: true) { $0.inlineInk }
        XCTAssertEqual(painted, try shot { _ in Ink(rgba: 0x33cc4480) })
        XCTAssertNotEqual(painted, try shot { _ in nil })
    }
}
