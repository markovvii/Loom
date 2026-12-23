#if os(Linux) || os(Windows)
import CLoomHost
import Foundation
@testable import HostInput
import PlatformServices
import XCTest

final class CameraFramesTests: XCTestCase {
    func testNativeSamplesPreservePlanarPixelsAndOrientation() throws {
        let info = LoomCameraFrame(width: 4, height: 2, rotation: 270, bt601: true, full: true, time: 10)
        #if os(Windows)
        let pixels: [UInt8] = [1, 2, 3, 4, 5, 6, 7, 8, 9, 11, 10, 12]
        #else
        let pixels = Array(UInt8(1)...12)
        #endif
        let frame = try XCTUnwrap(CameraFrames.unpack(info) { count in
            XCTAssertEqual(count, pixels.count)
            return pixels
        })
        XCTAssertEqual(frame.planes, Array(UInt8(1)...12))
        XCTAssertEqual(frame.look, PlatformVideoFrame.Look(matrix: .bt601, isFullRange: true, turn: .threeQuarters))
        XCTAssertNil(CameraFrames.unpack(info) { _ in nil })
        XCTAssertNil(CameraFrames.unpack(info) { _ in Array(pixels.dropLast()) })
        XCTAssertNil(CameraFrames.unpack(info) { _ in pixels + [13] })
    }

    func testCameraErrorsRetainTheirCause() {
        let causes: [(UInt32, PlatformCameraFailure)] = [(1, .permissionDenied), (2, .deviceRemoved), (3, .unavailable)]
        for (code, expected) in causes {
            let result = expectation(description: "failure")
            let stream = CameraFrames.start(sample: { _, _ in XCTFail() }, failed: { reason in
                XCTAssertEqual(reason, expected)
                result.fulfill()
            }, run: { _ in code })
            wait(for: [result], timeout: 5)
            stream.cancel()
        }
    }

    func testInvalidMetadataEndsTheStreamOnceBeforeReadingPixels() {
        for info in [
            LoomCameraFrame(width: 0, height: 480, rotation: 0, bt601: false, full: false, time: 1),
            LoomCameraFrame(width: 640, height: .max, rotation: 0, bt601: false, full: false, time: 1),
            LoomCameraFrame(width: 640, height: 480, rotation: 45, bt601: false, full: false, time: 1),
            LoomCameraFrame(width: 640, height: 480, rotation: 0, bt601: false, full: false, time: -1)
        ] {
            let finished = expectation(description: "closed")
            let failure = expectation(description: "one error")
            failure.assertForOverFulfill = true
            let stream = CameraFrames.start(sample: { _, _ in XCTFail("bad frame") }, failed: {
                XCTAssertEqual($0, .unavailable)
                failure.fulfill()
            }) { id in
                XCTAssertTrue(CameraFrames.active(id))
                CameraFrames.deliver(id, info)
                XCTAssertFalse(CameraFrames.active(id))
                CameraFrames.deliver(id, info)
                finished.fulfill()
                return 2
            }
            wait(for: [finished, failure], timeout: 5)
            stream.cancel()
        }
    }

    func testQueuedStartAndLateFailureCannotReachAReplacement() throws {
        var pending: UInt32?
        let previous = CameraFrames.observe(sample: { _, _ in XCTFail() }, failed: { _ in XCTFail() }) { pending = $0 }
        let oldID = try XCTUnwrap(pending)
        previous.cancel()
        XCTAssertFalse(CameraFrames.active(oldID))

        let next = CameraFrames.observe(sample: { _, _ in XCTFail() }, failed: { _ in XCTFail() }) { pending = $0 }
        let currentID = try XCTUnwrap(pending)
        XCTAssertNotEqual(currentID, oldID)
        CameraFrames.finish(oldID, 2)
        CameraFrames.deliver(oldID, LoomCameraFrame())
        XCTAssertTrue(CameraFrames.active(currentID))
        next.cancel()
        CameraFrames.finish(currentID, 1)
        XCTAssertFalse(CameraFrames.active(currentID))
    }

    func testStoppingWhileTheReaderWaitsDiscardsItsLastFrameAndExitStatus() {
        let resume = DispatchSemaphore(value: 0)
        let started = expectation(description: "reader")
        let finished = expectation(description: "cancelled")
        let stream = CameraFrames.start(sample: { _, _ in XCTFail("stale frame") }, failed: { _ in XCTFail("stale failure") }) { id in
            XCTAssertTrue(CameraFrames.active(id))
            started.fulfill()
            XCTAssertEqual(resume.wait(timeout: .now() + 5), .success)
            XCTAssertFalse(CameraFrames.active(id))
            CameraFrames.deliver(id, LoomCameraFrame())
            finished.fulfill()
            return 1
        }
        wait(for: [started], timeout: 5)
        stream.cancel()
        resume.signal()
        wait(for: [finished], timeout: 5)
    }
}
#endif
