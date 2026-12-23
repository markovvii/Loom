#if os(Windows) && LOOM_PLATFORM_SERVICES
import Foundation
import PlatformServices
import PlatformWindows
import XCTest
@testable import WindowsClipboard

final class ResourceTests: XCTestCase {
    func testThePlatformReportsTheBattery() throws {
        let status = try XCTUnwrap(HostPower().currentPowerStatus())
        try XCTSkipIf(status.batteryFlag == WindowsPowerStatus.unknown, "Windows doesn't know the battery")
        let hasBattery = status.batteryFlag & WindowsPowerStatus.noSystemBattery == 0
        let reported = expectation(description: "battery")
        let observation = WindowsPlatform(FakeOwner()).power.observeBattery(on: .main) {
            XCTAssertTrue(Thread.isMainThread)
            XCTAssertEqual($0.percent, hasBattery ? Int(status.batteryLifePercent) : nil)
            reported.fulfill()
        }
        wait(for: [reported], timeout: 10)
        observation.cancel()
    }

    func testPowerChangesReachAnObserverAgainAfterTheLastOneLeft() {
        for name in ["first", "again"] {
            let changed = expectation(description: name)
            changed.assertForOverFulfill = false
            let observation = HostPower().observePowerChanges { changed.fulfill() }
            wait(for: [changed], timeout: 10)
            observation.cancel()
        }
    }

    func testAWatchStartsWithTheFirstObserverAndStopsWithTheLast() {
        var steps: [String] = []
        let observers = HostObservers(start: { steps.append("start") }, stop: { steps.append("stop") })
        let first = observers.add { steps.append("first") }
        let second = observers.add { steps.append("second") }
        first.cancel()
        first.cancel()
        observers.notify()
        second.cancel()
        observers.notify()
        observers.add {}.cancel()
        XCTAssertEqual(steps, ["start", "second", "stop", "start", "stop"])
    }

    func testThePlatformReadsTheMemoryOfWindows() throws {
        XCTAssertTrue(WindowsPlatform(FakeOwner()).memoryPressure is WindowsMemoryPressure)
        let source = HostMemory()
        let status = try XCTUnwrap(source.currentMemoryStatus())
        XCTAssertGreaterThan(status.commitLimit, 1 << 30)
        XCTAssertTrue((1 << 20..<status.commitLimit).contains(status.availableCommit))
        let read = expectation(description: "read")
        let readings = HostMemory.repeating { read.fulfill() }
        let notifications = source.observeLowMemory {}
        wait(for: [read], timeout: 5)
        notifications.cancel()
        readings.cancel()
    }

    func testWindowsListsTheProgramWhileItKeepsTheDisplayOn() throws {
        let application = WindowsApplication(host: WindowsHostApplication(base: Platform.current.application, makeStatusItem: nil, appearance: nil, taskbar: nil))
        let name = ProcessInfo.processInfo.processName
        XCTAssertFalse(try powerRequests().contains(name))
        let requests = try ["video", "call"].map { try XCTUnwrap(application.keepDisplayAwake(reason: $0)) }
        requests[0].cancel()
        let listed = try powerRequests()
        XCTAssertTrue(listed.contains(name), listed)
        requests[1].cancel()
        let left = try powerRequests()
        XCTAssertFalse(left.contains(name), left)
    }

    private func powerRequests() throws -> String {
        let process = Process(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: #"C:\Windows\System32\powercfg.exe"#)
        process.arguments = ["/requests"]
        process.standardOutput = output
        try process.run()
        let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        try XCTSkipUnless(process.terminationStatus == 0, "powercfg lists requests only for an administrator")
        return text
    }
}
#endif
