import Foundation

public struct LoomSpanPin: Equatable {
    public var start: CGFloat
    public var end: CGFloat
    public var height: CGFloat
    public var line: CGFloat

    public init(start: CGFloat, end: CGFloat, height: CGFloat, line: CGFloat) {
        self.start = start
        self.end = end
        self.height = height
        self.line = line
    }

    public var kinks: [CGFloat] { [start - line, end - height - line] }

    public func top(at offset: CGFloat) -> CGFloat {
        min(end - height, max(start, offset + line))
    }

    public func top(at offset: CGFloat, below leading: [LoomSpanPin], viewport: CGFloat) -> CGFloat {
        stacked(at: offset, below: leading, viewport: viewport).top
    }

    public func stacked(at offset: CGFloat, below leading: [LoomSpanPin], viewport: CGFloat) -> (top: CGFloat, leader: Int?) {
        let shown = leading.indices.filter { leading[$0].start < offset + viewport && leading[$0].end > offset }
        var limit = end
        if let next = shown.first(where: { leading[$0].start > start && leading[$0].start < limit && abs(leading[$0].start + leading[$0].height - limit) < 1 }) {
            limit = leading[next].start
        }
        var y = min(max(start, offset + line), end - height, limit - height)
        var leader: Int?
        for _ in 0 ..< 2 {
            var lowest: (index: Int, bottom: CGFloat)?
            for index in shown {
                let top = leading[index].top(at: offset), bottom = top + leading[index].height
                if top < y + height, bottom > y, lowest.map({ bottom > $0.bottom }) ?? true { lowest = (index, bottom) }
            }
            guard let lowest else { break }
            y = min(limit - height, max(y, lowest.bottom))
            leader = lowest.index
        }
        return (y, leader)
    }

    public func kinks(below leading: [LoomSpanPin]) -> [CGFloat] {
        let above: Set<CGFloat> = Set(leading.map(\.height)).union([0])
        var result = kinks
        for other in leading {
            let covered: CGFloat = other.line + other.height
            result += other.kinks
            result.append(start - covered)
            result.append(end - height - covered)
            for space in above { result.append(other.start - line - height - space) }
        }
        return result
    }

    static let tolerance: CGFloat = 0.5
}
