#if LOOM_PLATFORM_SERVICES
import Foundation
import PlatformServices
import PlatformWindows
import XCTest
@testable import WindowsClipboard

final class TaskbarTests: XCTestCase {
    private final class Shell {
        var shown: [WindowsTaskbarOverlay?] = []
        var flashes: [WindowsTaskbarFlash] = []
        var accepts = true

        func taskbar() -> Taskbar {
            let badge = WindowsTaskbarBadge(describeUnread: { "\($0) unread" }) { overlay, completion in
                self.shown.append(overlay)
                completion(self.accepts)
            }
            return Taskbar(badge: badge) { self.flashes.append($0) }
        }
    }

    func testTheLabelBecomesAnOverlayWithADescription() {
        let base = Platform.current.application, shell = Shell()
        let application = WindowsPlatform(FakeOwner(), taskbar: shell.taskbar()).application
        defer { base.dockBadgeLabel = nil }
        for label in ["3", "250", "new", nil] { application.dockBadgeLabel = label }
        XCTAssertEqual(shell.shown.map { $0?.text }, [nil, "3", "99+", nil])
        XCTAssertEqual(shell.shown.map { $0?.accessibilityDescription }, [nil, "3 unread", "250 unread", nil])
    }

    func testARefusedOverlayIsSentAgain() {
        let shell = Shell(), badge = shell.taskbar().badge
        shell.accepts = false
        badge.update("3")
        shell.accepts = true
        badge.update("3")
        XCTAssertEqual(shell.shown.map { $0?.text }, ["3", "3"])
    }

    func testAttentionFlashesTheButton() {
        let shell = Shell()
        let application = WindowsPlatform(FakeOwner(), taskbar: shell.taskbar()).application
        _ = application.requestUserAttention(.informational)
        _ = application.requestUserAttention(.critical)
        XCTAssertEqual(shell.flashes, [.times(3), .untilForeground])
    }

    #if os(Windows)
    func testWithoutAWindowThereIsNoButtonToMark() {
        let taskbar = Taskbar.host(describeUnread: { "\($0) unread" })
        taskbar.badge.update("3")
        XCTAssertEqual(taskbar.badge.label, "3")
        taskbar.flash(.times(1))
        taskbar.badge.update(nil)
    }
    #endif
}
#endif
