#if LOOM_PLATFORM_SERVICES
import Foundation
import PlatformServices
import XCTest
@testable import WindowsClipboard

final class PlatformTests: XCTestCase {
    #if os(Windows)
    func testCameraSessionsWaitForStartBeforeRequestingAccess() throws {
        let platform = WindowsPlatform(FakeOwner())
        XCTAssertTrue(platform.captureDevices === platform.captureDevices)
        let first = try XCTUnwrap(platform.makeCameraSession(uniqueID: "missing"))
        let second = try XCTUnwrap(platform.makeCameraSession(uniqueID: "missing"))
        XCTAssertFalse(first === second)
        first.stop()
        second.stop()
    }
    #endif

    func testRegistryAndNamedBoards() {
        let saved = Platform.current
        defer { Platform.install(saved) }
        let owner = FakeOwner()
        Platform.install(WindowsPlatform(owner))
        let host = Platform.current
        let general = host.pasteboard
        let helper = IsolatedHelper(name: "helper", operations: [.echo])
        XCTAssertTrue(host.isolatedService(helper) === host.isolatedService(helper))
        XCTAssertTrue(general.copy("system 👋"))
        XCTAssertFalse(WindowsPlatform.copy("bad\0value"))
        XCTAssertEqual(general.string(forType: .string), "system 👋")
        XCTAssertTrue(WindowsPlatform.copy("system 👋"))
        let count = general.changeCount
        let drag = host.pasteboard(named: "drag")
        XCTAssertTrue(drag.copy("local"))
        XCTAssertTrue(host.pasteboard(named: "drag") === drag)
        XCTAssertEqual(host.pasteboard(named: "drag").string(forType: .string), "local")
        XCTAssertNil(host.pasteboard(named: "other").string(forType: .string))
        XCTAssertEqual(general.changeCount, count)
        XCTAssertEqual(general.string(forType: .string), "system 👋")
        XCTAssertEqual(Clipboard(owner).text, "system 👋")
    }

    func testServicesWithoutAWindowsVersionComeFromTheInstalledPlatform() {
        let base = Platform.current
        let platform = WindowsPlatform(FakeOwner())
        XCTAssertTrue(platform.userVerification === base.userVerification)
        XCTAssertTrue(platform.mapSnapshots === base.mapSnapshots)
        XCTAssertTrue(platform.formulaFonts === base.formulaFonts)
        XCTAssertEqual(platform.biometricsAvailable, base.biometricsAvailable)
        XCTAssertEqual(platform.distanceString(meters: 1_500), base.distanceString(meters: 1_500))
    }

    func testIdleTimeComesFromTheReadings() {
        let input = WindowsPlatform(FakeOwner(), idle: { 90 }).input
        XCTAssertEqual(input.idleTime, 90)
        XCTAssertEqual(input.interactionIdleTime, 90)
    }

    func testDrivePathDoesNotAdvertiseURL() {
        let owner = FakeOwner()
        let board = WindowsPlatform(owner).pasteboard
        let path = #"C:\Users\A\report.txt"#
        XCTAssertTrue(Clipboard(owner).copy(path))
        XCTAssertEqual(board.types, [.string])
        XCTAssertEqual(board.availableType(from: [.url, .string]), .string)
        XCTAssertNil(board.string(forType: .url))
        XCTAssertEqual(board.string(forType: .string), path)
    }

    func testFormatPriorityAndOwnershipChange() throws {
        let owner = FakeOwner()
        let board = WindowsPlatform(owner).pasteboard
        board.declareTypes([.url, .string])
        board.addTypes([.png, .png])
        XCTAssertEqual(board.types, [.url, .string, .png])
        XCTAssertNil(board.availableType(from: [.url, .string, .png]))
        XCTAssertTrue(board.setString("https://example.org/", forType: .url))
        XCTAssertEqual(board.string(forType: .string), "https://example.org/")
        XCTAssertTrue(board.setString("website", forType: .string))
        XCTAssertTrue(board.setData(Data([1, 2, 3]), forType: .png))
        XCTAssertFalse(board.canReadImage)
        XCTAssertEqual(board.availableType(from: [.html, .png, .string]), .png)
        XCTAssertEqual(board.availableType(from: [.string, .url]), .string)
        XCTAssertEqual(board.string(forType: .string), "website")
        XCTAssertEqual(board.string(forType: .url), "https://example.org/")
        XCTAssertEqual(board.data(forType: .png), Data([1, 2, 3]))
        XCTAssertFalse(board.setData(Data([0xff]), forType: .string))
        XCTAssertTrue(Clipboard(owner).copy("another app"))
        XCTAssertFalse(board.setData(Data([4]), forType: .png))
        XCTAssertEqual(board.types, [.string])
        XCTAssertEqual(board.string(forType: .string), "another app")
        XCTAssertTrue(board.copy("replacement"))
        XCTAssertNil(board.data(forType: .png))
    }

    func testFileItemsAndMixedPayload() throws {
        let board = WindowsPlatform(FakeOwner()).pasteboard
        let paths = [#"C:\folder\a #1"#, #"D:\東京\b"#, #"C:\folder\a #1"#]
        let urls = try paths.map { try XCTUnwrap(WindowsFormat.fileURL($0)) }
        XCTAssertTrue(board.writeFileURLs(urls))
        XCTAssertTrue(board.setString("caption", forType: .string))
        XCTAssertEqual(board.filePaths, paths)
        XCTAssertEqual(board.pasteboardItems.compactMap(\.fileURL), urls)
        XCTAssertEqual(board.string(forType: .fileURL), urls.first?.absoluteString)
        XCTAssertEqual(board.availableType(from: [.png, .fileNames, .string]), .fileNames)
        XCTAssertEqual(board.availableType(from: [.string, .fileURL]), .string)
        XCTAssertFalse(board.writeFileURLs([try XCTUnwrap(URL(string: "https://example.org"))]))
        XCTAssertEqual(board.filePaths, paths)
        XCTAssertTrue(board.copy("clear"))
        XCTAssertNil(board.filePaths)
    }
}
#endif
