#if os(Linux)
import Foundation
@testable import LoomDesktop
@testable import LoomRenderer
import LoomCompiler
import LoomCore
import XCTest

final class ReaderTiming: DesktopTextTestCase {
    override var size: CGSize { CGSize(width: 300, height: 360) }
    override var holdsClock: Bool { true }
    func testScrollDescription() throws {
        for rows in [2, 20, 200] {
            let line = rows == 2 ? 200 : 36
            let body = (0..<rows).map { #"Text("Row \#($0)").frame(width: 240, height: \#(line))"# }.joined(separator: "; ")
            let source = "ScrollView { VStack(spacing: 0) { \(body) } }.frame(width: 300, height: 360)"
            let screen = try open(source)
            XCTAssertTrue(screen.drawsRustPage)
            let owned = ProcessInfo.processInfo.environment["HOSTED"] == "1"
            let first = screen.accessNodes(readsSensitive: true)
            XCTAssertEqual(first.first?.role, .scrollBar)
            XCTAssertEqual(first.first?.owner is RustHostedPage, owned)
            let n = 400
            var times = [Int](), check = 0
            for batch in 0...13 {
                let start = DispatchTime.now().uptimeNanoseconds
                for _ in 0..<n {
                    let result = screen.accessNodes(readsSensitive: true)
                    check += result.count
                    if result.first?.role != .scrollBar { return XCTFail("No scroll bar") }
                }
                let end = DispatchTime.now().uptimeNanoseconds
                if batch != 0 { times.append(Int(end - start) / n) }
            }
            XCTAssertEqual(check, first.count * n * 14)
            XCTAssertEqual(screen.accessNodes(readsSensitive: true).first?.owner is RustHostedPage, owned)
            print("BAR-COST rows=\(rows) nodes=\(first.count) rust=\(owned) calls=\(n) median=\(times.sorted()[6]) ns=\(times)")
        }
    }
}
#endif
