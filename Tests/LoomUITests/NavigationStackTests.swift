import AppKit
import XCTest
import LoomNavigation
@testable import LoomUI

final class NavigationStackTests: XCTestCase {
    private final class Screen {}

    func testRemovingScreensAboveAMatchDisplaysTheMatch() {
        let navigation = LoomNavigationHost(LoomScreenHost(), nil)
        navigation.loadViewIfNeeded(NSRect(x: 0, y: 0, width: 800, height: 600))
        let chat = LoomScreenHost(), info = LoomScreenHost()
        for screen in [chat, info] {
            screen.readyOnce()
            navigation.push(screen, false)
        }
        XCTAssertTrue(navigation.controller === info)
        navigation.removeUntil { $0 === chat }
        XCTAssertEqual(navigation.stack.count, 2)
        XCTAssertTrue(navigation.controller === chat)
    }

    func testAPushThatAnotherOneReplacedIsNotShownWhenItsScreenGetsReady() {
        let navigation = LoomNavigationHost(LoomScreenHost(), nil)
        navigation.loadViewIfNeeded(NSRect(x: 0, y: 0, width: 800, height: 600))
        let chat = LoomScreenHost(), info = LoomScreenHost()
        info.readyOnce()
        _ = LoomController.waitUntilReady(chat) { navigation.push(info, false) }
        navigation.push(chat, false)
        chat.readyOnce()
        XCTAssertTrue(navigation.controller === info)
        XCTAssertEqual(navigation.stack.count, 2)
    }

    func testReplacementAndPopNeverDuplicateTheRoot() {
        let root = Screen(), chat = Screen(), settings = Screen(), child = Screen()
        let nav = LoomNavigationController(root: root)
        nav.push(chat)
        nav.push(settings)
        nav.push(child)
        nav.push(settings)
        XCTAssertTrue(nav.previous === child)
        XCTAssertEqual(nav.screens.count, 4)
        XCTAssertTrue(nav.pop() === settings)
        XCTAssertTrue(nav.replace(with: chat, above: root).first === child)
        nav.setRoot(settings)
        XCTAssertTrue(nav.previous === settings)
        XCTAssertTrue(nav.popToRoot().first === chat)
        XCTAssertNil(nav.pop())
        XCTAssertTrue(nav.screens.first === settings)
    }
}
