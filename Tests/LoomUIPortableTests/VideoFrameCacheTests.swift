@testable import LoomUI
import XCTest

final class VideoFrameCacheTests: XCTestCase {
    private final class Token {}

    func testAnUnchangedBufferNeedsOnlyOneConversion() throws {
        var cache = LoomVideoFrameCache<Token>()
        let owner = Token(), buffer = Token(), first = Token()
        cache.beginFrame()
        let frame = try XCTUnwrap(cache.frame(for: owner, buffer: buffer) { first })
        XCTAssertTrue(frame.image === first)
        XCTAssertNil(frame.drawn)
        cache.drew(first, for: owner)
        for _ in 0..<120 {
            cache.beginFrame()
            let reused = cache.frame(for: owner, buffer: buffer) {
                XCTFail("Repeated conversion")
                return nil
            }
            XCTAssertTrue(reused?.image === first)
            XCTAssertTrue(reused?.drawn === first)
        }
    }

    func testRepeatedRequestsInOnePassKeepTheLatestImageAndLastDrawnImage() {
        var cache = LoomVideoFrameCache<Int>()
        let owner = Token(), first = Token(), second = Token()
        cache.beginFrame()
        _ = cache.frame(for: owner, buffer: first) { 1 }
        cache.drew(1, for: owner)
        let reused = cache.frame(for: owner, buffer: first) {
            XCTFail("Repeated conversion")
            return nil
        }
        XCTAssertEqual(reused?.image, 1)
        XCTAssertEqual(cache.frame(for: owner, buffer: second) { 2 }?.image, 2)
        let pending = cache.frame(for: owner, buffer: Token()) { nil }
        XCTAssertEqual(pending?.image, 2)
        XCTAssertEqual(pending?.drawn, 1)
    }

    func testFailureKeepsTheLastFrameAndRetriesTheNewBuffer() {
        var cache = LoomVideoFrameCache<Int>()
        let owner = Token(), first = Token(), second = Token(), third = Token()
        cache.beginFrame()
        XCTAssertNil(cache.frame(for: owner, buffer: first) { nil })
        XCTAssertEqual(cache.frame(for: owner, buffer: first) { 1 }?.image, 1)
        cache.drew(1, for: owner)
        cache.beginFrame()
        XCTAssertEqual(cache.frame(for: owner, buffer: second) { 2 }?.drawn, 1)
        cache.beginFrame()
        let pending = cache.frame(for: owner, buffer: third) { nil }
        XCTAssertEqual(pending?.image, 2)
        XCTAssertEqual(pending?.drawn, 1)
        cache.beginFrame()
        let ready = cache.frame(for: owner, buffer: third) { 3 }
        XCTAssertEqual(ready?.image, 3)
        XCTAssertEqual(ready?.drawn, 1)
        cache.drew(3, for: owner)
        cache.beginFrame()
        XCTAssertEqual(cache.frame(for: owner, buffer: third) { nil }?.drawn, 3)
    }

    func testOnlyLayersPresentInThePreviousFrameCanSupplyAFallback() {
        var cache = LoomVideoFrameCache<Int>()
        let first = Token(), second = Token(), buffer = Token()
        cache.beginFrame()
        _ = cache.frame(for: first, buffer: buffer) { 1 }
        _ = cache.frame(for: second, buffer: buffer) { 2 }
        cache.drew(1, for: first)
        cache.drew(2, for: second)
        cache.beginFrame()
        XCTAssertEqual(cache.frame(for: first, buffer: buffer) { nil }?.drawn, 1)
        cache.beginFrame()
        XCTAssertNil(cache.frame(for: second, buffer: buffer) { nil })
        XCTAssertEqual(cache.frame(for: first, buffer: buffer) { nil }?.image, 1)
    }

    func testAnAbsentLayerReleasesItsBufferAndImagesWithoutRetainingTheLayer() {
        var cache = LoomVideoFrameCache<Token>()
        weak var owner: Token?
        weak var buffer: Token?
        weak var image: Token?
        weak var drawn: Token?
        do {
            let layer = Token(), pixels = Token(), picture = Token(), fallback = Token()
            owner = layer
            buffer = pixels
            image = picture
            drawn = fallback
            _ = cache.frame(for: layer, buffer: pixels) { picture }
            cache.drew(fallback, for: layer)
        }
        XCTAssertNil(owner)
        cache.beginFrame()
        XCTAssertNotNil(buffer)
        cache.beginFrame()
        XCTAssertNil(buffer)
        XCTAssertNil(image)
        XCTAssertNil(drawn)
    }
}
