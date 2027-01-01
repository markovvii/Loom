#if LOOM_PORTABLE
import Foundation
import Dispatch
import XCTest

// Invoke the repository methods unchanged, in an active XCTest.
// Each call gets fresh state. Initialization and cleanup are outside the timed interval.
final class ShapeHotPathTests: XCTestCase {
    private func sample<T: XCTestCase>(_ label: String, _ make: () -> T, _ check: (T) throws -> Void) throws {
        var times: [UInt64] = []
        for iteration in 0 ..< 72 {
            let item = make()
            item.setUp()
            defer { item.tearDown() }
            let start = DispatchTime.now().uptimeNanoseconds
            try check(item)
            let duration = DispatchTime.now().uptimeNanoseconds - start
            if iteration >= 8 { times.append(duration) }
        }
        print("SHAPE_NS \(label) \(times.map { String($0) }.joined(separator: ","))")
    }

    func testMeasureMasks() throws {
        try sample("maskBorder", { PortableHostedLayerTests(name: "mask", testClosure: { _ in }) }) {
            try $0.testAMaskAndABorderShapeALayer()
        }
        try sample("trimPath", { PortableHostedLayerTests(name: "path", testClosure: { _ in }) }) {
            try $0.testShapesFillByTheirRuleAndStrokeTheirTrimmedPath()
        }
        try sample("animatedStroke", { PortableLayerAnimationsTests(name: "stroke", testClosure: { _ in }) }) {
            try $0.testAPlayedStrokeIsNotCutUnderAMask()
        }
        try sample("movingMask", { PortableKeyframeMaskTests(name: "moving", testClosure: { _ in }) }) {
            try $0.testALayerIsDrawnThroughTheMovingMask()
        }
    }
}
#endif
