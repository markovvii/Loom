@testable import LoomDesktop
import LoomCompiler
import LoomCore
import XCTest

final class MediaClockTests: XCTestCase {
    private let size = CGSize(width: 320, height: 160)
    private var uptime = 5000.0

    private func open(_ body: String, _ state: String = "") throws -> Screen {
        let screen = try Screen(document: LoomCompiler.compile("""
        import time
        state startedAt = 0.0
        \(state)
        ZStack(alignment: .topLeading) { \(body) }.fillWidth().fillHeight()
        on play() { startedAt = time.media() }
        """), title: "", size: size, state: [:])
        screen.clock.uptime = { [unowned self] in uptime }
        return screen
    }

    private func box(_ modifiers: String) -> String {
        "Rect().fill(\"#ff0000\").frame(width: 20, height: 20).keyframes(x: [0, 200], duration: 1, curve: \"linear\"\(modifiers)).id(\"box\")"
    }

    private func x(_ screen: Screen, at time: Double) throws -> Double {
        uptime = 5000 + time
        screen.frame(size, scale: 1, time: time)
        var found: Element?
        screen.runtime.root.forEachDescendant { if $0.style.id == "box" { found = $0 } }
        return screen.painter.shown(try XCTUnwrap(found)).look.turn.x
    }

    func testKeyframesPlayFromTheCallAfterAnIdlePeriod() throws {
        for (delay, shift) in [("", 0.0), (", delay: 0.5", 0.5)] {
            let screen = try open(box(", since: startedAt" + delay))
            _ = try x(screen, at: 0)
            XCTAssertEqual(try x(screen, at: 2), 0, accuracy: 0.01)
            uptime = 5007
            XCTAssertTrue(screen.runtime.handle("play", []))
            XCTAssertEqual(screen.runtime.value(of: "startedAt")?.asDouble ?? 0, 5007, accuracy: 1e-6)
            XCTAssertEqual(try x(screen, at: 7.25 + shift), 50, accuracy: 0.01)
            XCTAssertEqual(try x(screen, at: 7.75 + shift), 150, accuracy: 0.01)
            XCTAssertEqual(try x(screen, at: 9), 0, accuracy: 0.01)
        }
    }

    func testAViewThatAppearsLaterJoinsTheTimeline() throws {
        let screen = try open("if shows { \(box(", since: startedAt")) } else { \(box("")) }", "state shows = false")
        _ = try x(screen, at: 1)
        XCTAssertTrue(screen.runtime.handle("play", []))
        screen.change(0) { $0.set("shows", .bool(true)) }
        XCTAssertEqual(try x(screen, at: 1.5), 100, accuracy: 0.01)
        screen.change(0) { $0.set("shows", .bool(false)) }
        _ = try x(screen, at: 1.6)
        screen.change(0) { $0.set("shows", .bool(true)) }
        XCTAssertEqual(try x(screen, at: 3), 0, accuracy: 0.01)
    }

    func testKeyframesWithoutSinceStartWhenTheyAppear() throws {
        let screen = try open(box(""))
        XCTAssertEqual(try x(screen, at: 3), 0, accuracy: 0.01)
        XCTAssertEqual(try x(screen, at: 3.25), 50, accuracy: 0.01)
    }

    func testTheClockIsNeverZero() throws {
        for start in [0.0, 5000] {
            let screen = try open("Text(\"\").onAppear { startedAt = time.media() }")
            screen.clock.uptime = { start }
            screen.frame(size, scale: 1, time: 0)
            XCTAssertGreaterThan(screen.runtime.value(of: "startedAt")?.asDouble ?? 0, 0)
        }
    }

    func testAScriptedMockKeepsItsValue() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("clock.loom"), mock = folder.appendingPathComponent("clock.mock.json")
        try Data("import time\nstate at = 0.0\nText(\"\\(at)\").onAppear { at = time.media() }".utf8).write(to: file)
        for (script, expected) in [("{\"libraries\": {\"time.media\": 42}}", 42.0), ("{}", nil)] as [(String, Double?)] {
            try Data(script.utf8).write(to: mock)
            let screen = try Screen(Options([file.path, "--mock", mock.path]))
            screen.clock.uptime = { 5000 }
            screen.frame(size, scale: 1, time: 3)
            XCTAssertEqual(screen.runtime.value(of: "at")?.asDouble ?? 0, expected ?? 5000, accuracy: 1e-6)
        }
    }

    func testTheClockFollowsFramesThatRunAhead() throws {
        let screen = try open("Text(\"\")")
        for time in [0.0, 3] { screen.frame(size, scale: 1, time: time) }
        XCTAssertTrue(screen.runtime.handle("play", []))
        XCTAssertEqual(screen.runtime.value(of: "startedAt")?.asDouble ?? 0, 5003, accuracy: 1e-6)
    }

    func testAScreenInsideAnotherSharesItsClock() throws {
        let window = try open("Media(\"screen:child\").frame(width: 100, height: 80)"), child = try open(box(", since: startedAt"))
        window.embedded = { _ in child }
        child.clock.uptime = { [unowned self] in uptime }
        window.frame(size, scale: 1, time: 0)
        uptime = 5000.5
        for time in [10, 11] as [Double] { window.frame(size, scale: 1, time: time) }
        XCTAssertEqual(child.clock.media, window.clock.media)
        let late = try open("Text(\"\")")
        window.embedded = { _ in late }
        window.frame(size, scale: 1, time: 12)
        XCTAssertEqual(late.clock.media, window.clock.media)
        XCTAssertEqual(late.clock.media, 5012)
    }
}
