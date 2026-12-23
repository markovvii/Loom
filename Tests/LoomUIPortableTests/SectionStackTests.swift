import XCTest
import LoomUI

final class SectionStackTests: XCTestCase {
    private final class Screen {}

    func testSectionsKeepSelectionByIdentity() {
        let pages = [Screen(), Screen(), Screen()]
        var stack = LoomSectionStack<Screen>()
        stack.insert(pages[0], at: 0)
        stack.insert(pages[1], at: 1)
        stack.select(1)
        stack.insert(pages[2], at: 0)
        XCTAssertEqual(stack.selectedIndex, 2)
        stack.move(from: 2, to: 1)
        XCTAssertTrue(stack.items[stack.selectedIndex] === pages[1])
        XCTAssertTrue(stack.remove(at: 1) === pages[1])
        XCTAssertTrue(stack.items[stack.selectedIndex] === pages[0])
        _ = stack.remove(at: 1)
        XCTAssertEqual(stack.selectedIndex, 0)
    }

    func testSelectionFollowsAReplacementUntilTheStackIsEmptied() {
        let replacement = Screen()
        var stack = LoomSectionStack<Screen>()
        for index in 0..<3 { stack.insert(Screen(), at: index) }
        stack.select(1)
        stack.replace(at: 1, with: replacement)
        stack.select(-1)
        stack.select(stack.items.count)
        XCTAssertTrue(stack.items[stack.selectedIndex] === replacement)
        _ = stack.remove(at: 0)
        XCTAssertEqual(stack.selectedIndex, 0)
        XCTAssertTrue(stack.items[stack.selectedIndex] === replacement)
        _ = stack.remove(at: 1)
        _ = stack.remove(at: 0)
        XCTAssertEqual(stack.selectedIndex, 0)
        let first = Screen()
        stack.insert(first, at: 0)
        XCTAssertTrue(stack.items[stack.selectedIndex] === first)
    }
}
