import Foundation
import LoomCore
import XCTest

final class SpanPinTests: XCTestCase {
    private struct Generator: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return state ^ (state >> 29)
        }
    }

    private struct Header {
        let top: CGFloat
        let height: CGFloat
    }

    private struct Placed {
        let start: CGFloat
        var end: CGFloat
        let height: CGFloat
        var y: CGFloat
    }

    private func pins(_ headers: [Header], bottom: CGFloat, line: CGFloat) -> [LoomSpanPin] {
        headers.indices.map { index in
            LoomSpanPin(start: headers[index].top, end: index + 1 < headers.count ? headers[index + 1].top : bottom, height: headers[index].height, line: line)
        }
    }

    private func placed(_ headers: [Header], bottom: CGFloat, offset: CGFloat, viewport: CGFloat, line: CGFloat) -> [Placed?] {
        headers.indices.map { index in
            let start = headers[index].top - offset
            let end = (index + 1 < headers.count ? headers[index + 1].top : bottom) - offset
            guard start < viewport, end > 0 else { return nil }
            return Placed(start: start, end: end, height: headers[index].height, y: min(max(line, start), end - headers[index].height))
        }
    }

    private func stacked(_ header: Placed, below leading: [Placed]) -> CGFloat {
        var header = header
        if let next = leading.first(where: { $0.start > header.start && $0.start < header.end && abs($0.start + $0.height - header.end) < 1 }) {
            header.end = next.start
            header.y = min(header.y, header.end - header.height)
        }
        for _ in 0 ..< 2 {
            let covering = leading.filter { $0.y < header.y + header.height && $0.y + $0.height > header.y }
            guard let bottom = covering.map({ $0.y + $0.height }).max() else { break }
            header.y = min(header.end - header.height, max(header.y, bottom))
        }
        return header.y
    }

    private func headers(_ count: Int, height: CGFloat, using random: inout Generator) -> [Header] {
        var top: CGFloat = CGFloat.random(in: 0 ... 80, using: &random)
        return (0 ..< count).map { _ in
            defer { top += height + CGFloat.random(in: 0 ... 600, using: &random) }
            return Header(top: top, height: height)
        }
    }

    func testOneHeaderMatchesTheChatHeaderRule() {
        var random = Generator(state: 7)
        for _ in 0 ..< 400 {
            let rows = headers(6, height: 30, using: &random)
            let bottom = rows[5].top + CGFloat.random(in: 30 ... 900, using: &random)
            let offset = CGFloat.random(in: -200 ... bottom, using: &random)
            let line = CGFloat.random(in: 0 ... 90, using: &random)
            for (pin, old) in zip(pins(rows, bottom: bottom, line: line), placed(rows, bottom: bottom, offset: offset, viewport: 600, line: line)) {
                guard let old else { continue }
                XCTAssertEqual(pin.top(at: offset) - offset, old.y, accuracy: 0.0001)
            }
        }
    }

    func testStackedHeadersMatchTheChatHeaderRule() {
        var random = Generator(state: 21)
        for _ in 0 ..< 600 {
            let dates = headers(5, height: 30, using: &random)
            let topics = headers(7, height: 24, using: &random)
            let bottom = max(dates[4].top, topics[6].top) + CGFloat.random(in: 30 ... 500, using: &random)
            let offset = CGFloat.random(in: -100 ... bottom, using: &random)
            let line = CGFloat.random(in: 0 ... 60, using: &random)
            let leading = pins(dates, bottom: bottom, line: line)
            let oldLeading = placed(dates, bottom: bottom, offset: offset, viewport: 600, line: line).compactMap { $0 }
            for (pin, old) in zip(pins(topics, bottom: bottom, line: line), placed(topics, bottom: bottom, offset: offset, viewport: 600, line: line)) {
                guard let old else { continue }
                XCTAssertEqual(pin.top(at: offset, below: leading, viewport: 600) - offset, stacked(old, below: oldLeading), accuracy: 0.0001)
            }
        }
    }

    func testAPhotoMatchesTheChatPhotoRule() {
        var random = Generator(state: 99)
        for _ in 0 ..< 1000 {
            let size: CGFloat = 36
            let top = CGFloat.random(in: 0 ... 2000, using: &random)
            let bottom = top + size + CGFloat.random(in: 0 ... 900, using: &random)
            let offset = CGFloat.random(in: -100 ... 3000, using: &random)
            let line = CGFloat.random(in: 200 ... 700, using: &random)
            let pin = LoomSpanPin(start: top, end: bottom, height: size, line: line - size)
            XCTAssertEqual(pin.top(at: offset), min(bottom, max(top + size, offset + line)) - size, accuracy: 0.0001)
        }
    }

    func testStackedPositionIsStraightBetweenItsKinks() {
        var random = Generator(state: 61)
        for _ in 0 ..< 200 {
            let leading = pins(headers(4, height: 30, using: &random), bottom: 2600, line: 20)
            let pin = pins(headers(4, height: 24, using: &random), bottom: 2600, line: 20)[1]
            let kinks = pin.kinks(below: leading).sorted()
            for (a, b) in zip(kinks, kinks.dropFirst()) where b - a > 1 {
                let inside = [0.25, 0.5, 0.75].map { a + (b - a) * $0 }
                let y = inside.map { pin.top(at: $0, below: leading, viewport: 100_000) }
                XCTAssertEqual(y[1], (y[0] + y[2]) / 2, accuracy: 0.001)
            }
        }
    }
}
