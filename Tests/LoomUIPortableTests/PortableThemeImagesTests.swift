import LoomCompiler
import LoomCore
@testable import LoomUI
import XCTest

final class PortableThemeImagesTests: XCTestCase {
    func testConstantImageNamesAreUniqueInDocumentOrder() throws {
        let document = try LoomCompiler.compile("""
        state icon = "dynamic"
        VStack {
            Image("second")
            Image(icon)
            Image("first")
            Image("second")
        }
        """)
        XCTAssertEqual(LoomThemeImages.names(in: document), ["second", "first"])
    }

    func testAPictureDrawnForALookupIsNotDrawnAgainAfterTheNextPrefetch() {
        let claimed = DispatchSemaphore(value: 0), resume = DispatchSemaphore(value: 0)
        var calls: [String] = []
        let images = LoomThemeImages { name in
            calls.append(name)
            return nil
        }
        images.onClaim = {
            claimed.signal()
            _ = resume.wait(timeout: .now() + 5)
        }
        images.prefetch(["first"])
        XCTAssertEqual(claimed.wait(timeout: .now() + 5), .success)
        XCTAssertNil(images.image("first"))
        images.prefetch(["second"])
        resume.signal()
        XCTAssertEqual(claimed.wait(timeout: .now() + 5), .success)
        resume.signal()
        XCTAssertNil(images.image("second"))
        XCTAssertEqual(calls, ["first", "second"])
        XCTAssertEqual(images.landedCount, 1)
    }

    #if !canImport(CoreGraphics)
    func testPrefetchReusesPortablePixelsAndCachesAMissingImage() throws {
        let pixel = try XCTUnwrap(LoomPixelImage(width: 1, height: 1, bytesPerRow: 4, pixels: [1, 2, 3, 128]))
        var calls: [String: Int] = [:]
        let images = LoomThemeImages { name in
            calls[name, default: 0] += 1
            return name == "icon" ? pixel : nil
        }
        images.prefetch(["icon", "missing", "icon"])
        for _ in 0..<2 {
            XCTAssertTrue(images.image("icon") === pixel)
            XCTAssertNil(images.image("missing"))
        }
        XCTAssertEqual(calls, ["icon": 1, "missing": 1])
    }
    #endif
}
