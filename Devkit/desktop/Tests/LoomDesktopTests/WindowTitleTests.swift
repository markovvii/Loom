import LoomCompiler
import LoomCore
import XCTest
@testable import LoomDesktop

final class WindowTitleTests: XCTestCase {
    func testTheWindowTakesTheTitleOfTheScreenThatIsShown() throws {
        let retitle = Desktop.retitle
        defer { (Desktop.screen, Desktop.retitle) = (nil, retitle) }
        Desktop.screen = nil
        var titles: [String] = []
        Desktop.retitle = { titles.append($0) }
        func screen(_ title: String) throws -> Screen {
            try Screen(document: LoomCompiler.compile("Text(\"\")"), title: title, size: CGSize(width: 100, height: 100), state: [:])
        }
        let list = try screen("List"), page = try screen("Page")
        Desktop.screen = list
        XCTAssertEqual(titles, [])
        Desktop.screen = page
        Desktop.screen = page
        Desktop.screen = list
        XCTAssertEqual(titles, ["Page", "List"])
    }

    func testThePlatformRunsTheWindow() throws {
        let running = Desktop.running
        defer { (Desktop.screen, Desktop.running) = (nil, running) }
        var runs = 0
        Desktop.running = { _ in
            runs += 1
            return true
        }
        let screen = try Screen(document: LoomCompiler.compile("Text(\"\")"), title: "List", size: CGSize(width: 100, height: 100), state: [:])
        XCTAssertTrue(try Desktop.run(screen, Options(["list.loom"])))
        XCTAssertEqual(runs, 1)
    }
}
