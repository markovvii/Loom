#if os(Linux) || os(Windows)
@testable import LoomDesktop
import LoomCompiler
import LoomCore
import XCTest

final class SceneTests: XCTestCase {
    private let size = CGSize(width: 200, height: 200)
    private var events: [String] = []

    private func open(_ source: String) throws -> Screen {
        let screen = try Screen(document: LoomCompiler.compile(source), title: "", size: size, state: [:])
        screen.emitted = { name, args in
            self.events.append(([name] + args.map(\.text)).joined(separator: " "))
            return true
        }
        screen.clock.uptime = { 0 }
        return screen
    }

    private func scene(_ nodes: String, _ arguments: String = "") -> String {
        "Scene3D(camera: .ortho(size: 4, position: [0, 0, 10], target: [0, 0, 0])\(arguments)) { \(nodes) }"
    }

    private func shot(_ body: String, _ steps: [String] = []) throws -> Data {
        let screen = try open("ZStack { \(body) }.frame(width: 200, height: 200)")
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        defer { try? FileManager.default.removeItem(at: file) }
        XCTAssertTrue(try Desktop.run(screen, Options(["scene.loom", "--scale", "1"] + steps + ["--shot", file.path])))
        return try Data(contentsOf: file)
    }

    private func rect(_ color: String, _ side: Int) -> String { "Rect().fill(\"\(color)\").frame(width: \(side), height: \(side))" }

    private let whole = ".frame(width: 200, height: 200)"

    func testTheExampleShowsALitRedBoxInTheMiddle() throws {
        let screen = try open("""
        Scene3D(camera: .perspective(position: [0, 2, 5]), background: "#a8dcff") {
            Light(.ambient, intensity: 0.5)
            Light(.directional, direction: [-0.4, -1, -0.5])
            Mesh(.box).color("#e5484d")
        }.frame(width: 200, height: 200)
        """)
        screen.frame(size, scale: 1, time: 0)
        let picture = try XCTUnwrap(screen.scenes?.picture(0))
        XCTAssertEqual([picture.width, picture.height], [200, 200])
        func pixel(_ x: Int, _ y: Int) -> [Int] { (0..<4).map { Int(picture.pixels[(y * 200 + x) * 4 + $0]) } }
        let front = pixel(100, 110), top = pixel(100, 80)
        XCTAssertEqual(front[3], 255)
        XCTAssertGreaterThan(front[0], 60)
        XCTAssertGreaterThan(front[0], front[1] * 2)
        XCTAssertGreaterThan(front[0], front[2] * 2)
        XCTAssertGreaterThan(top[0], front[0])
        for (x, y) in [(20, 20), (180, 20), (20, 180), (180, 180)] { XCTAssertEqual(pixel(x, y), [168, 220, 255, 255]) }
    }

    func testALitBoxIsInTheShotAtItsPlaceAndInItsColor() throws {
        let box = "Light(.ambient, intensity: 0.5); Light(.directional, intensity: 0.5, direction: [0, 0, -1]); Mesh(.box).size(2).color(\"#e5484d\")"
        XCTAssertEqual(try shot(scene(box, ", background: \"#a8dcff\"") + whole), try shot(rect("#a8dcff", 200) + "; " + rect("#ce4145", 100)))
    }

    func testTheSceneKeepsToItsClipAndOpacity() throws {
        let red = scene("Mesh(.box).size([20, 20, 1]).material(.unlit(\"#ff0000\"))") + ".frame(width: 100, height: 100)"
        for look in ["", ".cornerRadius(50).clip()", ".opacity(0.5)"] {
            XCTAssertEqual(try shot(rect("#ffffff", 200) + "; " + red + look), try shot(rect("#ffffff", 200) + "; " + rect("#ff0000", 100) + look), look)
        }
    }

    func testAViewBehindShowsThroughAClearBackground() throws {
        let red = scene("Mesh(.box).size(2).material(.unlit(\"#ff0000\"))") + whole
        XCTAssertEqual(try shot(rect("#00ff00", 200) + "; " + red), try shot(rect("#00ff00", 200) + "; " + rect("#ff0000", 100)))
    }

    func testAMovingNodeIsDrawnAtItsPlaceAfterAWait() throws {
        let still = scene("Mesh(.box).material(.unlit(\"#ff0000\"))") + whole, moving = scene("Mesh(.box).move([1, 0, 0]).material(.unlit(\"#ff0000\"))") + whole
        XCTAssertEqual(try shot(still, ["--wait", "0.05"]), try shot(still))
        XCTAssertNotEqual(try shot(moving, ["--wait", "0.05"]), try shot(moving))
    }

    func testAMovingNodeMovesInTheWindow() throws {
        let source = scene("Mesh(.box).move([1, 0, 0]).material(.unlit(\"#ff0000\"))", ", background: \"#000000\"") + ".frame(width: 200, height: 200)"
        let screen = try open(source)
        for time in [0, 0.05, 0.1, 0.15] { screen.frame(size, scale: 1, time: time) }
        let scenes = try XCTUnwrap(screen.scenes)
        XCTAssertTrue(scenes.isRunning)
        XCTAssertNotNil(screen.clock.next)
    }

    func testASceneAtRestAsksForNoFrame() throws {
        let screen = try open("state x = 0.0\n" + scene("Mesh(.box).position([x, 0, 0]).animation(0.2)") + ".frame(width: 200, height: 200)")
        screen.frame(size, scale: 1, time: 0)
        let scenes = try XCTUnwrap(screen.scenes)
        XCTAssertFalse(scenes.isRunning)
        XCTAssertNil(screen.clock.next)
        XCTAssertEqual(scenes.images, 1)
        screen.runtime.set("x", .double(1))
        screen.frame(size, scale: 1, time: 1)
        screen.frame(size, scale: 1, time: 1.02)
        XCTAssertTrue(scenes.isRunning)
        for _ in 0..<30 {
            guard let next = screen.clock.next else { break }
            screen.frame(size, scale: 1, time: next.nextUp)
        }
        XCTAssertFalse(scenes.isRunning)
        XCTAssertNil(screen.clock.next)
    }

    func testARemovedOrHiddenSceneReleasesItsBuffers() throws {
        let running = scene("Mesh(.box).spin([0, 90, 0])") + ".frame(width: 200, height: 200)"
        for source in ["if shown { \(running) }", running + ".hidden(!shown)"] {
            let screen = try open("state shown = true\nVStack { \(source) }")
            screen.frame(size, scale: 1, time: 0)
            let scenes = try XCTUnwrap(screen.scenes)
            XCTAssertGreaterThan(scenes.bufferBytes, 200 * 200 * 4)
            XCTAssertEqual(scenes.images, 1)
            XCTAssertTrue(scenes.isRunning)
            screen.runtime.set("shown", .bool(false))
            screen.frame(size, scale: 1, time: 0.1)
            XCTAssertLessThan(scenes.bufferBytes, 1000)
            XCTAssertEqual(scenes.images, 0)
            XCTAssertFalse(scenes.isRunning)
            screen.runtime.set("shown", .bool(true))
            screen.frame(size, scale: 1, time: 0.2)
            XCTAssertEqual(scenes.images, 1)
        }
    }

    func testAtMostFourScenesAreDrawn() throws {
        let small = scene("Mesh(.box)") + ".frame(width: 30, height: 30)"
        let screen = try open("VStack { \(Array(repeating: small, count: 6).joined(separator: "\n")) }")
        screen.frame(size, scale: 1, time: 0)
        XCTAssertEqual(screen.scenes?.images, 4)
    }

    func testADocumentWithoutASceneKeepsNoScenes() throws {
        let screen = try open("Text(\"a\")")
        screen.frame(size, scale: 1, time: 0)
        XCTAssertNil(screen.scenes)
    }

    func testTicksRunBeforeTheFrameIsLaidOut() throws {
        let screen = try open("""
        state total = 0.0
        on tick(dt) { total += dt }
        \(scene("Mesh(.box)")).frame(width: 200, height: 200)
        """)
        for time in [0, 0.05, 0.1] { screen.frame(size, scale: 1, time: time) }
        XCTAssertEqual(try XCTUnwrap(screen.runtime.value(of: "total")?.asDouble), 0.1, accuracy: 0.001)
    }

    private func click(_ screen: Screen, _ from: CGPoint, to: CGPoint? = nil) {
        screen.down(from, button: 0, clicks: 1, modifiers: 0)
        if let to { screen.move(to, held: true) }
        screen.up(to ?? from, button: 0, clicks: 1, modifiers: 0)
    }

    func testATapNamesTheNodeUnderThePointer() throws {
        let nodes = "Mesh(.box).id(\"left\").position([-1, 0, 0]); Mesh(.box).id(\"right\").position([1, 0, 0])"
        let screen = try open("""
        on tap3d(id, x, y, z) { emit("tap", id, z) }
        ZStack {
            \(scene(nodes)).frame(width: 200, height: 200)
            Rect().fill("#ffffff").frame(width: 200, height: 20).onTap { emit("cover") }
        }.frame(width: 200, height: 200)
        """)
        screen.frame(size, scale: 1, time: 0)
        click(screen, CGPoint(x: 50, y: 80))
        click(screen, CGPoint(x: 150, y: 80))
        click(screen, CGPoint(x: 150, y: 80), to: CGPoint(x: 153, y: 80))
        click(screen, CGPoint(x: 150, y: 80), to: CGPoint(x: 160, y: 80))
        click(screen, CGPoint(x: 150, y: 100))
        XCTAssertEqual(events, ["tap left 0.5", "tap right 0.5", "tap right 0.5", "cover"])
    }

    func testHoverRunsOnlyWhenTheNodeChanges() throws {
        let screen = try open("on hover3d(id, x, y, z) { emit(\"hover\", id) }\n" + scene("Mesh(.box).id(\"box\")") + ".frame(width: 200, height: 200)")
        screen.frame(size, scale: 1, time: 0)
        for x in [20, 100, 105, 30, 100] { screen.move(CGPoint(x: x, y: 100), held: false) }
        screen.exit()
        XCTAssertEqual(events, ["hover box", "hover ", "hover box", "hover "])
        events = []
        screen.down(CGPoint(x: 100, y: 100), button: 0, clicks: 1, modifiers: 0)
        screen.move(CGPoint(x: 20, y: 100), held: true)
        XCTAssertEqual(events, ["hover box"])
        screen.up(CGPoint(x: 20, y: 100), button: 0, clicks: 1, modifiers: 0)
        screen.frame(size, scale: 1, time: 0.1)
        XCTAssertEqual(events, ["hover box", "hover "])
    }

    func testKeysReachTheHandlerWithTheNamesOfLoomUI() throws {
        let screen = try open("on key(code, down) { emit(\"key\", code, down) }\n" + scene("Mesh(.box)") + ".frame(width: 200, height: 200)")
        screen.frame(size, scale: 1, time: 0)
        XCTAssertTrue(screen.takes("left", modifiers: 0))
        XCTAssertTrue(screen.takes("left", modifiers: 32))
        XCTAssertTrue(screen.takes("enter", modifiers: 0))
        screen.edit(0, session: 0, range: nil, text: "W", selected: nil)
        XCTAssertEqual(events, ["key left true", "key return true", "key w true"])
    }

    func testKeysStayWithTheDocumentWhenNoSceneIsShown() throws {
        let box = scene("Mesh(.box)") + ".frame(width: 100, height: 100)"
        for source in ["if shown { \(box) }", box + ".hidden(!shown)"] {
            events = []
            let screen = try open("state shown = false\non key(code, modifiers, repeated) { emit(\"got\", code, repeated) }\nVStack { \(source) }")
            screen.frame(size, scale: 1, time: 0)
            XCTAssertTrue(screen.takes("left", modifiers: 32))
            screen.edit(0, session: 0, range: nil, text: "w", selected: nil)
            XCTAssertEqual(events, ["got left true"])
        }
    }

    func testALetterStaysOutOfTheSceneWhileAMenuIsOpen() throws {
        prepareDesktopText()
        let screen = try open("on key(code, down) { emit(\"key\", code) }\nVStack { " + scene("Mesh(.box)")
            + ".frame(width: 200, height: 100); Text(\"Hello\").size(40).selectable().frame(width: 200, height: 100) }")
        screen.frame(size, scale: 1, time: 0)
        let word = CGPoint(x: 40, y: 150)
        screen.down(word, button: 0, clicks: 2, modifiers: 0)
        screen.up(word, button: 0, clicks: 2, modifiers: 0)
        screen.down(word, button: 1, clicks: 1, modifiers: 0)
        screen.up(word, button: 1, clicks: 1, modifiers: 0)
        XCTAssertNotNil(screen.openMenu)
        screen.edit(0, session: 0, range: nil, text: "w", selected: nil)
        XCTAssertEqual(events, [])
        XCTAssertTrue(screen.takes("escape", modifiers: 0))
        XCTAssertNil(screen.openMenu)
        screen.edit(0, session: 0, range: nil, text: "w", selected: nil)
        XCTAssertEqual(events, ["key w"])
    }

    func testALetterReachesTheSceneOfAModal() throws {
        defer { (Desktop.layers, Desktop.screen, Desktop.back) = ([], nil, nil) }
        let page = try open("Rect()")
        let modal = try open("meta presentation = \"modal\"\nstate pressed = \"\"\non key(code, down) { pressed = code }\n" + scene("Mesh(.box)") + ".frame(width: 200, height: 200)")
        Desktop.screen = try Desktop.start(with: page)
        try Desktop.show(modal, from: page)
        frame(480, 640, 1, 0)
        Desktop.screen?.edit(0, session: 0, range: nil, text: "w", selected: nil)
        XCTAssertEqual(modal.runtime.value(of: "pressed"), .string("w"))
    }

    func testAPassedKeyIsNotHeld() throws {
        let screen = try open("on key(code, down) { emit(\"key\", code) }\n" + scene("Mesh(.box)") + ".frame(width: 200, height: 200)")
        let record = screen.emitted
        screen.emitted = { [unowned screen] name, args in
            screen.passEvent()
            return record?(name, args) ?? false
        }
        screen.frame(size, scale: 1, time: 0)
        XCTAssertFalse(screen.takes("down", modifiers: 0))
        XCTAssertFalse(screen.takes("down", modifiers: 32))
        XCTAssertEqual(events, ["key down"])
    }

    func testAHeldLetterRunsTheHandlerOnce() throws {
        let screen = try open("on key(code, down) { emit(\"key\", code) }\n" + scene("Mesh(.box)") + ".frame(width: 200, height: 200)")
        screen.frame(size, scale: 1, time: 0)
        screen.edit(0, session: 0, range: nil, text: "w", selected: nil)
        for _ in 0..<3 { screen.edit(Screen.repeatedText, session: 0, range: nil, text: "w", selected: nil) }
        screen.edit(Screen.repeatedText, session: 0, range: nil, text: "a", selected: nil)
        XCTAssertEqual(events, ["key w"])
    }

    func testASceneThatTakesThePressKeepsTapsFromItselfAndAbove() throws {
        let screen = try open("""
        on tap3d(id, x, y, z) { emit("tap3d") }
        ZStack {
            \(scene("Mesh(.box)")).frame(width: 200, height: 200).onTap { emit("scene") }.onDoubleTap { emit("twice") }
        }.frame(width: 200, height: 200).onTap { emit("above") }
        """)
        screen.frame(size, scale: 1, time: 0)
        click(screen, CGPoint(x: 100, y: 100))
        screen.down(CGPoint(x: 100, y: 100), button: 0, clicks: 2, modifiers: 0)
        screen.up(CGPoint(x: 100, y: 100), button: 0, clicks: 2, modifiers: 0)
        XCTAssertEqual(events, ["tap3d", "tap3d"])
    }

    func testADragStillRunsOnASceneThatTakesThePress() throws {
        let screen = try open("""
        state dragged = false
        on tap3d(id, x, y, z) { emit("tap3d") }
        \(scene("Mesh(.box)")).frame(width: 200, height: 200).onDrag { dragged = true }.onTap { emit("scene") }
        """)
        screen.frame(size, scale: 1, time: 0)
        click(screen, CGPoint(x: 50, y: 100), to: CGPoint(x: 150, y: 100))
        XCTAssertEqual(screen.runtime.value(of: "dragged"), .bool(true))
        XCTAssertEqual(events, [])
    }

    func testASlowSceneSpendsAtMostHalfOfTheTimeDrawing() {
        XCTAssertEqual(Scenes.frameRate(drawMs: 1), 60)
        XCTAssertEqual(Scenes.frameRate(drawMs: 20), 20)
        for drawMs in [60.0, 300, 700, 2500] {
            let rate = Scenes.frameRate(drawMs: drawMs)
            XCTAssertGreaterThan(rate, 0)
            XCTAssertLessThanOrEqual(rate * drawMs, 500.000001, "\(drawMs)")
        }
    }

    func testATapOnTheSceneItselfStillRuns() throws {
        let screen = try open(scene("Mesh(.box)") + ".frame(width: 200, height: 200).onTap { emit(\"tapped\") }")
        screen.frame(size, scale: 1, time: 0)
        click(screen, CGPoint(x: 100, y: 100))
        XCTAssertEqual(events, ["tapped"])
    }
}
#endif
