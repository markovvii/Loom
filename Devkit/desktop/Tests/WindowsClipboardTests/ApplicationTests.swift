#if LOOM_PLATFORM_SERVICES
import Foundation
import PlatformServices
@testable import PlatformWindows
import XCTest
@testable import WindowsClipboard
#if os(Windows)
import WinSDK
#endif

final class ApplicationTests: XCTestCase {
    private var report: (UInt64) -> Void = { _ in }
    private var end: () -> Void = {}
    private var refresh: () -> Void = {}
    private var isAllowed = true
    private var requests: [String] = []
    private var flashes: [WindowsTaskbarFlash] = []
    private var events: [PlatformApplicationEvent] = []

    private func run(watching watch: WindowsWindowWatch? = nil, _ body: @escaping (WindowsHostApplication, WindowsApplication) throws -> Void) {
        var control = HostWindowControl(observe: { (self.report, self.end) = ($0, $1) }, activate: { self.requests.append("activate \($0)"); return self.isAllowed },
                                        hide: { self.requests.append("hide") }, quit: { self.requests.append("quit") })
        if let watch { (control.watch, control.refresh) = ({ _ in watch }, { _ in self.refresh() }) }
        let taskbar = Taskbar(badge: WindowsTaskbarBadge { $1(true) }) { self.flashes.append($0) }
        let host = WindowsHostApplication(base: Platform.current.application, makeStatusItem: nil, appearance: nil, taskbar: taskbar, control: control)
        let center = NotificationCenter(), application = WindowsApplication(host: host, center: center)
        let tokens = PlatformApplicationEvent.allCases.map { event in center.observe([application.notification(event)]) { self.events.append(event) } }
        defer { tokens.forEach { $0.cancel() } }
        XCTAssertTrue(host.run(application) {
            XCTAssertTrue(application.isRunning && host.windows.isEmpty)
            do { try body(host, application) } catch { XCTFail("\(error)") }
            return true
        })
        XCTAssertFalse(application.isRunning || application.isActive || application.isVisible)
        XCTAssertTrue(host.windows.isEmpty)
    }

    private func take() -> [PlatformApplicationEvent] {
        defer { events = [] }
        return events
    }

    func testTheApplicationFollowsItsWindow() {
        let watch = WindowsWindowWatch(.init(foreground: true, shown: true))
        run(watching: watch) { [self] host, application in
            XCTAssertFalse(application.isActive || application.isVisible)
            report(7)
            let window = try XCTUnwrap(host.windows.first)
            XCTAssertTrue(application.isActive && application.isVisible)
            watch.update(.init(foreground: false, shown: true))
            XCTAssertTrue(!application.isActive && application.isVisible)
            XCTAssertEqual(take(), [.didFinishLaunching, .didBecomeActive, .didChangeOcclusionState, .willResignActive, .didResignActive])
            refresh = { watch.update(.init(foreground: false, shown: true, occluded: true)) }
            report(7)
            XCTAssertTrue(host.windows.count == 1 && host.windows.first === window)
            XCTAssertFalse(application.isVisible || application.isHidden)
            XCTAssertEqual(take(), [.didChangeOcclusionState])
        }
        XCTAssertEqual(take(), [.willTerminate])
        watch.update(.init(foreground: true, shown: true))
        XCTAssertTrue(events.isEmpty)
    }

    func testTheEndOfTheSessionIsReportedOnce() {
        run { [self] _, _ in
            end()
            XCTAssertEqual(take(), [.didFinishLaunching, .willTerminate])
            end()
        }
        XCTAssertTrue(events.isEmpty)
        XCTAssertEqual(requests, ["quit"])
    }

    func testOnlyAWindowThatTheAppMinimizedIsHidden() {
        let watch = WindowsWindowWatch(.init(foreground: true, shown: true))
        run(watching: watch) { [self] _, application in
            let shown = WindowsWindowWatch.Snapshot(foreground: true, shown: true)
            let minimized = WindowsWindowWatch.Snapshot(foreground: false, shown: true, minimized: true)
            report(7)
            watch.update(minimized)
            XCTAssertFalse(application.isHidden || application.isVisible)
            watch.update(shown)
            _ = take()

            application.hide()
            watch.update(.init(foreground: false, shown: true))
            XCTAssertFalse(application.isHidden)
            watch.update(minimized)
            XCTAssertTrue(application.isHidden)
            application.activate(ignoringOtherApps: true)
            XCTAssertTrue(application.isHidden)
            watch.update(shown)
            XCTAssertTrue(application.isActive && !application.isHidden)
            XCTAssertEqual(take(), [.willResignActive, .didResignActive, .didHide, .didChangeOcclusionState, .didUnhide, .didBecomeActive, .didChangeOcclusionState])
            watch.update(minimized)
            XCTAssertFalse(application.isHidden)
            watch.update(shown)

            application.hide()
            application.activate(ignoringOtherApps: false)
            watch.update(minimized)
            XCTAssertFalse(application.isHidden)
            application.hide()
            XCTAssertTrue(application.isHidden)
            XCTAssertEqual(requests, ["hide", "activate 7", "hide", "activate 7", "hide"])
        }
    }

    func testTheKeyWindowIsWatchedUntilItCloses() {
        let watch = WindowsWindowWatch(.init(foreground: true, shown: true))
        run(watching: watch) { [self] host, application in
            report(7)
            let key = try XCTUnwrap(application.keyWindow)
            var seen: [PlatformWindowEvent] = [], closed = 0
            let tokens = [application.observeWindow(key, PlatformWindowEvent.allCases) { seen.append($0) },
                          try XCTUnwrap(key as? WindowsParentWindow).observeClose { closed += 1 }]
            defer { tokens.forEach { $0.cancel() } }
            XCTAssertEqual((key as? WindowsParentWindow)?.windowHandle, 7)
            watch.update(.init(foreground: true, shown: true, dpi: 144))
            watch.update(.init(foreground: false, shown: true, dpi: 144))
            XCTAssertNil(application.keyWindow)
            XCTAssertEqual(application.windowState(key), PlatformWindowState(isVisible: true, isOrderedIn: true))
            watch.update(.init(foreground: false, shown: true, minimized: true, dpi: 144))
            XCTAssertTrue(application.windowState(key).isMinimized)
            watch.close()
            XCTAssertEqual(seen, [.scale, .focus, .minimization, .occlusion, .close])
            XCTAssertEqual(closed, 1)
            XCTAssertTrue(host.windows.isEmpty)
            XCTAssertEqual(application.windowState(key), PlatformWindowState())
        }
    }

    func testAnObservationCancelledOnAnotherThreadEndsOnTheMainThread() {
        let watch = WindowsWindowWatch(.init(foreground: true, shown: true))
        run(watching: watch) { [self] host, _ in
            report(7)
            let window = try XCTUnwrap(host.windows.first as? WindowsParentWindow)
            var closed = 0
            func cancelElsewhere() {
                let token = window.observeClose { closed += 1 }, cancelled = DispatchSemaphore(value: 0)
                DispatchQueue.global().async {
                    token.cancel()
                    cancelled.signal()
                }
                cancelled.wait()
            }
            cancelElsewhere()
            let drained = expectation(description: "main")
            DispatchQueue.main.async { drained.fulfill() }
            wait(for: [drained], timeout: 5)
            cancelElsewhere()
            watch.close()
            XCTAssertEqual(closed, 1)
        }
    }

    func testRequestsReachTheWindow() {
        let watch = WindowsWindowWatch(.init(foreground: false, shown: true))
        var enabled: [Bool] = []
        watch.controls = (setEnabled: { enabled.append($0); return true }, focus: { XCTFail("The host brings the window to the front") })
        run(watching: watch) { [self] host, application in
            application.activateCooperatively()
            XCTAssertEqual(flashes, [.times(3)])
            report(7)
            application.activateCooperatively()
            XCTAssertEqual(application.requestUserAttention(.critical), 1)
            XCTAssertEqual(flashes, [.times(3), .untilForeground])
            let window = try XCTUnwrap(host.windows.first)
            host.focus(window)
            host.focus(self)
            XCTAssertTrue(host.setEnabled(false, for: window))
            XCTAssertFalse(host.setEnabled(false, for: self))
            XCTAssertEqual(enabled, [false])
            isAllowed = false
            application.activate(ignoringOtherApps: true)
            XCTAssertEqual(flashes, [.times(3), .untilForeground, .times(3)])
            application.terminate()
            application.terminate()
            XCTAssertEqual(requests, ["activate 0", "activate 7", "activate 7", "activate 7", "quit"])
        }
    }

    func testThePlatformRunsTheLoopInItsApplication() {
        let saved = Platform.current
        defer { Platform.install(saved) }
        XCTAssertTrue(WindowsPlatform.run { !Platform.current.application.isRunning })
        Platform.install(WindowsPlatform(FakeOwner(), taskbar: Taskbar(badge: WindowsTaskbarBadge { $1(true) }) { _ in }))
        XCTAssertTrue(WindowsPlatform.run { Platform.current.application.isRunning })
        XCTAssertFalse(Platform.current.application.isRunning)
    }

    #if os(Windows)
    func testANativeWindowIsWatchedUntilItIsDestroyed() throws {
        let window = try XCTUnwrap(CreateWindowExW(DWORD(WS_EX_NOACTIVATE), Array("STATIC".utf16) + [0], nil, DWORD(WS_OVERLAPPEDWINDOW), 0, 0, 80, 80, nil, nil, nil, nil))
        run { [self] host, application in
            report(UInt64(UInt(bitPattern: GetDesktopWindow())))
            report(0)
            XCTAssertTrue(host.windows.isEmpty)
            report(UInt64(UInt(bitPattern: window)))
            let opened = try XCTUnwrap(host.windows.first)
            XCTAssertEqual(application.windowState(opened), PlatformWindowState())
            XCTAssertTrue(host.setEnabled(false, for: opened))
            XCTAssertFalse(IsWindowEnabled(window))
            SetWindowLongW(window, GWL_STYLE, GetWindowLongW(window, GWL_STYLE) | WS_MINIMIZE)
            XCTAssertFalse(application.windowState(opened).isMinimized)
            report(UInt64(UInt(bitPattern: window)))
            XCTAssertTrue(application.windowState(opened).isMinimized)
            XCTAssertTrue(host.windows.count == 1 && host.windows.first === opened)
            var closed = 0
            let token = application.observeWindow(opened, [.close]) { _ in closed += 1 }
            defer { token.cancel() }
            XCTAssertTrue(DestroyWindow(window))
            XCTAssertEqual(closed, 1)
            XCTAssertTrue(host.windows.isEmpty)
        }
    }
    #endif
}
#endif
