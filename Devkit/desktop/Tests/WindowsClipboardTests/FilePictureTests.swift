#if os(Windows) && LOOM_PLATFORM_SERVICES
import Foundation
import PlatformServices
import PlatformWindows
import XCTest
@testable import WindowsClipboard

final class FilePictureTests: XCTestCase {
    private var folder = FileManager.default.temporaryDirectory
    private lazy var workspace = WindowsPlatform(FakeOwner()).workspace

    override func setUpWithError() throws {
        folder.appendPathComponent("loom-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: folder)
    }

    private func picture() throws -> URL {
        let devkit = (0..<4).reduce(URL(fileURLWithPath: #filePath)) { path, _ in path.deletingLastPathComponent() }
        let file = folder.appendingPathComponent("Отчёт #1.png")
        try FileManager.default.copyItem(at: devkit.appendingPathComponent("media/fixtures/sample.png"), to: file)
        return file
    }

    private func thumbnail(_ file: URL, _ side: CGFloat, scale: CGFloat) -> PlatformImage? {
        var answers: [PlatformImage?] = []
        let answered = expectation(description: file.lastPathComponent)
        workspace.thumbnail(for: file, size: CGSize(width: side, height: side), scale: scale) {
            XCTAssertTrue(Thread.isMainThread)
            answers.append($0)
            answered.fulfill()
        }
        wait(for: [answered], timeout: 15)
        return answers.first ?? nil
    }

    func testAThumbnailShowsThePicture() throws {
        let file = try picture()
        for (side, scale, width, size) in [(16, 2, 32, 16), (64, 1, 64, 64), (300, 1.5, 64, 64)] as [(CGFloat, CGFloat, Int, CGFloat)] {
            let image = try XCTUnwrap(thumbnail(file, side, scale: scale))
            XCTAssertEqual([image.width, image.height], [width, width * 3 / 4])
            XCTAssertLessThanOrEqual(image.size.width, size)
            let pixel = try XCTUnwrap(image.pixels?.premultipliedRGBA.prefix(4))
            for (channel, expected) in zip(pixel, [126, 64, 32, 127]) { XCTAssertEqual(Int(channel), expected, accuracy: 2) }
        }
    }

    func testFilesWithoutAPictureHaveNoThumbnail() throws {
        let text = folder.appendingPathComponent("текст.txt")
        try Data("text".utf8).write(to: text)
        for file in [text, folder, folder.appendingPathComponent("missing.png")] { XCTAssertNil(thumbnail(file, 64, scale: 1)) }
    }

    func testACancelledThumbnailIsNotAnswered() throws {
        let shell = CancellingShell()
        workspace = WindowsWorkspace(shell: HostShell(), base: workspace, thumbnails: WindowsFileThumbnails(shell: shell), deliver: WindowsPlatform.onMain)
        XCTAssertNotNil(thumbnail(try picture(), 64, scale: 1))
        XCTAssertGreaterThan(shell.cancelled, 0)
        XCTAssertEqual(shell.answered, 0)
    }

    func testIconsAreSharpAtEverySize() throws {
        let text = folder.appendingPathComponent("текст.txt")
        try Data("text".utf8).write(to: text)
        for edge in [16, 32, 48, 256] {
            let size = CGSize(width: edge, height: edge)
            for icon in [workspace.iconImage(forFile: text.path, pixelSize: size), workspace.iconImage(forFile: folder.path, pixelSize: size),
                         workspace.iconImage(forFileExtension: "txt", pixelSize: size), workspace.iconImage(forFileExtension: "loomunknown", pixelSize: size)] {
                let icon = try XCTUnwrap(icon)
                XCTAssertEqual([icon.width, icon.height], [edge, edge])
                XCTAssertTrue(edge < 256 || isSharp(icon))
            }
        }
        XCTAssertNil(workspace.iconImage(forFile: folder.path + "/missing.txt", pixelSize: CGSize(width: 32, height: 32)))
        XCTAssertNil(workspace.iconImage(forFile: #"\\localhost\C$\Windows\win.ini"#, pixelSize: CGSize(width: 32, height: 32)))
    }

    private func isSharp(_ image: PlatformImage) -> Bool {
        let bytes = [UInt8](image.pixels?.premultipliedRGBA ?? Data())
        let pixel = { (x: Int, y: Int) in bytes[(y * image.width + x) * 4..<(y * image.width + x) * 4 + 4] }
        return (0..<image.height).contains { y in (0..<image.width).contains { x in pixel(x, y) != pixel(x & ~7, y & ~7) } }
    }
}

private final class CancellingShell: WindowsThumbnailShell {
    private let host = HostFileThumbnails()
    private(set) var cancelled = 0, answered = 0

    func fileState(at path: String) -> WindowsFileState? { host.fileState(at: path) }

    func thumbnail(_ request: WindowsThumbnailRequest, reply: @escaping (PlatformImage?) -> Void) -> PlatformObservation {
        host.thumbnail(request) { [self] _ in answered += 1 }.cancel()
        cancelled += 1
        return host.thumbnail(request, reply: reply)
    }
}
#endif
