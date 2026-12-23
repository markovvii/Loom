@testable import LoomDesktop
import LoomCompiler
import LoomCore
import XCTest

final class ImageSamplingTests: XCTestCase {
    private func shot(_ view: String) throws -> Data {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAIAAAABCAIAAAB7QOjdAAAAD0lEQVR4nGNgYGD4//8/AAYBAv4CsjmuAAAAAElFTkSuQmCC")).write(to: folder.appendingPathComponent("two.png"))
        try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAEAAAABACAIAAAAlC+aJAAAAfElEQVR4nO2PoQ0AMBCEfv+lr6o7QAIKCbftPkZHRDRgdkREA2ZHRDRgdkREA2ZHRDRgdkREA2ZHRDRgdkREA2ZHRDRgdkREA2ZHRDRgdkREA2ZHRDRgdkREA2ZHRDRgdkREA2ZHRDRgdkREA2ZHRDRgdkREA2ZHRDRg9gdj6/SmZrPn8AAAAABJRU5ErkJggg==")).write(to: folder.appendingPathComponent("stripes.png"))
        try Data(#"{"two": "two.png", "stripes": "stripes.png"}"#.utf8).write(to: folder.appendingPathComponent("media.json"))
        try Data("ZStack { \(view) }.fillWidth().fillHeight()".utf8).write(to: folder.appendingPathComponent("page.loom"))
        let picture = folder.appendingPathComponent("out.png")
        let options = try Options([folder.appendingPathComponent("page.loom").path, "--media", folder.appendingPathComponent("media.json").path,
                                   "--size", "64x32", "--scale", "1", "--wait", "0.1", "--shot", picture.path])
        XCTAssertTrue(try Desktop.run(Screen(options), options))
        return try Data(contentsOf: picture)
    }

    func testNearestKeepsTheEdgesOfAnEnlargedPicture() throws {
        for view in ["Image(\"two\")", "Media(\"two\")"] {
            let source = view + ".contentMode(\"stretch\").frame(width: 64, height: 32)"
            let nearest = try shot(source + ".sampling(\"nearest\")"), linear = try shot(source)
            XCTAssertNotEqual(nearest, linear)
            XCTAssertEqual(try shot(source + ".sampling(\"linear\")"), linear)
            XCTAssertEqual(try shot(source + ".sampling(\"trilinear\")"), linear)
            XCTAssertEqual(nearest, try shot("HStack(spacing: 0) { Rect().fill(\"#000000\").frame(width: 32, height: 32); Rect().fill(\"#ffffff\").frame(width: 32, height: 32) }"))
        }
    }

    func testTrilinearAveragesASmallPicture() throws {
        let source = "Image(\"stripes\").contentMode(\"stretch\").frame(width: 16, height: 16)"
        XCTAssertEqual(try shot(source + ".sampling(\"trilinear\")"), try shot("Rect().fill(\"#404040\").frame(width: 16, height: 16)"))
        XCTAssertNotEqual(try shot(source), try shot(source + ".sampling(\"trilinear\")"))
    }

    func testNearestAtNonPowerOfTwoAndShrunkSizesHasOnlySourceColors() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAIAAAABCAIAAAB7QOjdAAAAD0lEQVR4nGNgYGD4//8/AAYBAv4CsjmuAAAAAElFTkSuQmCC")).write(to: folder.appendingPathComponent("two.png"))
        try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAEAAAABACAIAAAAlC+aJAAAAfElEQVR4nO2PoQ0AMBCEfv+lr6o7QAIKCbftPkZHRDRgdkREA2ZHRDRgdkREA2ZHRDRgdkREA2ZHRDRgdkREA2ZHRDRgdkREA2ZHRDRgdkREA2ZHRDRgdkREA2ZHRDRgdkREA2ZHRDRgdkREA2ZHRDRgdkREA2ZHRDRg9gdj6/SmZrPn8AAAAABJRU5ErkJggg==")).write(to: folder.appendingPathComponent("stripes.png"))
        try Data(#"{"two": "two.png", "stripes": "stripes.png"}"#.utf8).write(to: folder.appendingPathComponent("media.json"))
        let cases: [(String, Int, Int, Set<UInt32>)] = [
            ("Image(\"two\").contentMode(\"stretch\").frame(width: 90, height: 30).sampling(\"nearest\")", 90, 30, [0x000000ff, 0xffffffff]),
            ("Media(\"two\").contentMode(\"stretch\").frame(width: 90, height: 30).sampling(\"nearest\")", 90, 30, [0x000000ff, 0xffffffff]),
            ("Image(\"stripes\").contentMode(\"stretch\").frame(width: 30, height: 30).sampling(\"nearest\")", 30, 30, [0x000000ff, 0xffffffff]),
        ]
        for (index, item) in cases.enumerated() {
            let page = folder.appendingPathComponent("case\(index).loom")
            let picture = folder.appendingPathComponent("case\(index).png")
            try Data("ZStack { \(item.0) }.fillWidth().fillHeight()".utf8).write(to: page)
            let options = try Options([page.path, "--media", folder.appendingPathComponent("media.json").path,
                                       "--size", "\(item.1)x\(item.2)", "--scale", "1", "--wait", "0", "--shot", picture.path])
            XCTAssertTrue(try Desktop.run(Screen(options), options))
            let decoded = try XCTUnwrap(TestPNG.decode(try Data(contentsOf: picture)))
            var found: Set<UInt32> = []
            for i in stride(from: 0, to: decoded.rgba.count, by: 4) {
                let rgba = UInt32(decoded.rgba[i]) << 24 | UInt32(decoded.rgba[i + 1]) << 16 | UInt32(decoded.rgba[i + 2]) << 8 | UInt32(decoded.rgba[i + 3])
                found.insert(rgba)
            }
            XCTAssertEqual(found, item.3)
        }
    }
}

@testable import CLoomHost

final class SampledImagesCacheTests: XCTestCase {
    private func picture(_ width: Int, _ height: Int) -> UInt32 {
        let pixels = [UInt8](repeating: 255, count: width * height * 4)
        return loom_image_made(pixels, pixels.count, UInt32(width))
    }

    func testNearestKeepsAtMostTwoSizesPerImageAcrossFrames() {
        let samples = SampledImages()
        let id = picture(8, 8)
        XCTAssertGreaterThan(id, 0)
        var handles: [UInt32] = []
        for side in 9...40 {
            samples.beginFrame()
            let handle = samples.picture(id, .nearest, shown: CGSize(width: side, height: side))
            XCTAssertNotEqual(handle, id)
            XCTAssertGreaterThan(loom_image_width(handle), 0)
            handles.append(handle)
            XCTAssertLessThanOrEqual(samples.keptNearestCount(of: id), 3)
            samples.beginFrame()
            XCTAssertLessThanOrEqual(samples.keptNearestCount(of: id), 2)
        }
        for handle in handles.dropLast(2) { XCTAssertEqual(loom_image_width(handle), 0) }
        for handle in handles.suffix(2) { XCTAssertGreaterThan(loom_image_width(handle), 0) }
        samples.beginFrame()
        let again = samples.picture(id, .nearest, shown: CGSize(width: 40, height: 40))
        XCTAssertEqual(again, handles.last)
    }

    func testNearestSizesShownInOneFrameStayOpenUntilTheNextFrame() {
        let samples = SampledImages()
        let id = picture(8, 8)
        samples.beginFrame()
        let first = samples.picture(id, .nearest, shown: CGSize(width: 40, height: 40))
        samples.beginFrame()
        var shown: [UInt32] = []
        for side in [10, 40, 20, 30, 40, 25] {
            shown.append(samples.picture(id, .nearest, shown: CGSize(width: side, height: side)))
        }
        XCTAssertEqual(shown[1], first)
        XCTAssertEqual(shown[4], first)
        for handle in shown { XCTAssertGreaterThan(loom_image_width(handle), 0) }
        XCTAssertEqual(samples.keptNearestCount(of: id), 5)
        samples.beginFrame()
        XCTAssertEqual(samples.keptNearestCount(of: id), 2)
        XCTAssertGreaterThan(loom_image_width(shown[5]), 0)
        XCTAssertGreaterThan(loom_image_width(shown[4]), 0)
        for handle in [shown[0], shown[2], shown[3]] { XCTAssertEqual(loom_image_width(handle), 0) }
    }

    func testNearestImagesAreBoundedSeparately() {
        let samples = SampledImages()
        let a = picture(8, 8), b = picture(6, 6)
        for side in 10...30 {
            samples.beginFrame()
            _ = samples.picture(a, .nearest, shown: CGSize(width: side, height: side))
            _ = samples.picture(b, .nearest, shown: CGSize(width: side, height: side + 1))
        }
        samples.beginFrame()
        XCTAssertLessThanOrEqual(samples.keptNearestCount(of: a), 2)
        XCTAssertLessThanOrEqual(samples.keptNearestCount(of: b), 2)
        XCTAssertEqual(samples.keptNearestCount, samples.keptNearestCount(of: a) + samples.keptNearestCount(of: b))
    }
}

final class SampledLottieCacheTests: XCTestCase {
    func testClosingALottieSampleReleasesItAndKeepsTheOtherSamplesAndTheLottie() {
        let json = [UInt8](#"""{"v":"5.7.4","fr":24,"ip":0,"op":1,"w":8,"h":8,"layers":[]}"""#.utf8)
        let lottie = loom_image_load_lottie(json, json.count)
        XCTAssertNotEqual(lottie.id, 0)
        let pixels = [UInt8](repeating: 255, count: 4 * 4 * 4)
        let samples = (0..<3).map { _ in loom_image_lottie_sample_made(lottie, pixels, pixels.count, 4) }
        XCTAssertFalse(samples.contains(0))
        XCTAssertEqual(Set(samples).count, 3)
        for sample in samples { XCTAssertEqual(loom_image_width(sample), 4) }
        loom_image_close(lottie.id)
        XCTAssertTrue(loom_image_lottie_exists(lottie))
        loom_image_close(samples[0])
        XCTAssertEqual(loom_image_width(samples[0]), 0)
        loom_image_close(samples[0])
        XCTAssertEqual(loom_image_width(samples[1]), 4)
        XCTAssertEqual(loom_image_width(samples[2]), 4)
        XCTAssertTrue(loom_image_lottie_exists(lottie))
        let reused = loom_image_lottie_sample_made(lottie, pixels, pixels.count, 4)
        XCTAssertEqual(reused, samples[0])
        loom_image_close_lottie(lottie)
        XCTAssertFalse(loom_image_lottie_exists(lottie))
        for sample in [samples[1], samples[2], reused] { XCTAssertEqual(loom_image_width(sample), 0) }
    }

    func testClosingAPictureMadeFromPixelsReleasesItOnce() {
        let pixels = [UInt8](repeating: 255, count: 4 * 4 * 4)
        let made = loom_image_made(pixels, pixels.count, 4)
        XCTAssertEqual(loom_image_width(made), 4)
        loom_image_close(made)
        XCTAssertEqual(loom_image_width(made), 0)
        loom_image_close(made)
        XCTAssertEqual(loom_image_width(made), 0)
    }
}
