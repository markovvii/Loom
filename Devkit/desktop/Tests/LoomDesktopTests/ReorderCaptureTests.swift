#if LOOM_CAPTURE
@testable import LoomDesktop
import CLoomHost
import LoomCompiler
import LoomCore
import XCTest

final class ReorderCaptureTests: XCTestCase {
    private enum Action: CaseIterable {
        case move, edge, escape, drop, unchangedDrop

        var rows: [Int] {
            switch self {
            case .move, .edge, .escape: return (1..<100).filter { $0 != 21 }
            case .drop: return Array(1..<100) + [0]
            case .unchangedDrop: return Array(0...20) + [22, 23, 21] + Array(24..<100)
            }
        }

        var offset: CGFloat { self == .unchangedDrop ? 800 : 760 }

        var visible: [String] {
            switch self {
            case .move, .edge, .escape: return ["20", "22", "23", "24", "25"]
            case .drop: return ["20", "21", "22", "23", "24"]
            case .unchangedDrop: return ["20", "22", "23", "21", "24"]
            }
        }
    }

    private static let size = CGSize(width: 200, height: 240)
    private static let source = #"""
    state rows = range(100)
    VStack(spacing: 0) {
        ScrollView {
            List(spacing: 0) {
                for row in rows key row {
                    ZStack(alignment: .leading) {
                        Rect().fill(.card).frame(width: 200, height: 40)
                        Rect().fill(.accent).frame(width: 24 + (row % 7) * 20, height: 40)
                    }.id("\(row)")
                }.onMove { emit("move", from, to) }
            }
        }.frame(width: 200, height: 200)
        Spacer()
    }
    """#

    private static var draw: (Double) -> Void = { _ in }
    private static var step: (UInt32) -> Bool = { _ in false }
    private static var beforeMouse: (UInt32, UInt32) -> Void = { _, _ in }
    private static var afterMouse: (UInt32) -> Void = { _ in }
    private static var beforeKey: () -> Void = {}

    func testQueuedReorderUsesTheCurrentListInDayAndNight() throws {
        let document = try LoomCompiler.compile(Self.source)
        var day: [Data] = []
        var night: [Data] = []
        for dark in [false, true] {
            for action in Action.allCases {
                let picture = try capture(document, dark: dark, action: action)
                let expected = try capture(document, dark: dark, action: action, reference: true)
                XCTAssertEqual(picture, expected, "\(dark ? "Night" : "Day") \(action)")
                if dark { night.append(picture) } else { day.append(picture) }
            }
        }
        for (light, dark) in zip(day, night) { XCTAssertNotEqual(light, dark) }
    }

    private func capture(_ document: Document, dark: Bool, action: Action, reference: Bool = false) throws -> Data {
        let rows = reference ? action.rows : Array(0..<100)
        let screen = try Screen(document: document, title: "", size: Self.size, state: ["rows": .list(rows.map { .int($0) })])
        screen.repaint(dark: dark)
        screen.clock.uptime = { 0 }
        let previous = Desktop.screen
        Desktop.screen = screen
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        defer {
            Desktop.screen = previous
            Self.draw = { _ in }
            Self.step = { _ in false }
            Self.beforeMouse = { _, _ in }
            Self.afterMouse = { _ in }
            Self.beforeKey = {}
            try? FileManager.default.removeItem(at: file)
        }
        var time = 0.0
        var events: [[String]] = []
        var updates = 0
        var observed: Reorder?
        screen.emitted = { name, args in
            events.append([name] + args.map(\.text))
            return true
        }
        func updateRows() {
            updates += 1
            screen.change(0) { $0.set("rows", .list(action.rows.map { .int($0) })) }
            XCTAssertTrue(screen.runtime.hasPendingChanges)
        }

        Self.draw = { scale in screen.frame(Self.size, scale: scale, time: time) }
        Self.step = { index in
            switch index {
            case 0:
                screen.scroll(CGPoint(x: 100, y: 100), dx: 0, dy: -Double(reference ? action.offset : 800), precise: true)
            case 1 where !reference:
                time = 1
                loom_host_send_mouse(1, 100, 60, false, 1)
                loom_host_send_mouse(3, 100, 150, false, 1)
            case 2 where !reference:
                observed = screen.reorder
                XCTAssertEqual(observed?.drag.hole, 23)
                XCTAssertNotNil(observed?.loop.displayOrder)
                Self.beforeMouse = { kind, button in
                    if action == .move || action == .edge, kind == 0, button == 1 { updateRows() }
                }
                Self.beforeKey = {
                    if action == .escape { updateRows() }
                }
                Self.afterMouse = { kind in
                    if action == .drop, kind == 2 {
                        XCTAssertTrue(screen.reorder?.drag.isLanding == true)
                        updateRows()
                        time = 2
                    }
                }
                if action == .move { loom_host_send_mouse(3, 100, 175, false, 1) }
                if action == .edge { loom_host_send_mouse(3, 100, 239, false, 1) }
                if action == .escape { XCTAssertTrue(loom_host_send_key(HostKeystroke.name("escape"), false)) }
                loom_host_send_mouse(2, 100, 150, false, 1)
            case 3:
                time = 4
            default:
                if index < 3 { return true }
                XCTAssertNil(screen.reorder)
                if !reference, action != .unchangedDrop { XCTAssertNil(observed?.loop.displayOrder) }
                let scroll = screen.hit(CGPoint(x: 100, y: 20)) { $0.kind == .scroll }?.element
                XCTAssertEqual(scroll?.scrollOffset.y, action.offset)
                let visible = [20, 60, 100, 140, 180].map { y in
                    screen.hit(CGPoint(x: 100, y: y)) { !$0.style.id.isEmpty }?.element.style.id ?? "-"
                }
                XCTAssertEqual(visible, action.visible)
                XCTAssertEqual(updates, reference || action == .unchangedDrop ? 0 : 1)
                XCTAssertEqual(events, !reference && action == .unchangedDrop ? [["move", "21", "23"]] : [])
                loom_host_cut(0, 0, 170, 200)
                return false
            }
            return true
        }
        XCTAssertTrue(loom_host_capture(file.path, 200, 240, 1,
                                       { _, _, scale, _ in ReorderCaptureTests.draw(Double(scale)) },
                                       { kind, x, y, button, clicks, modifiers in
            ReorderCaptureTests.beforeMouse(kind, button)
            mouse(kind, x, y, button, clicks, modifiers)
            ReorderCaptureTests.afterMouse(kind)
        }, { _, _, _, _, _ in }, { kind, code, modifiers in
            ReorderCaptureTests.beforeKey()
            key(kind, code, modifiers)
        }, { ReorderCaptureTests.step($0) }))
        return try Data(contentsOf: file)
    }
}
#endif
