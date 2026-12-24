import Foundation
import LoomGeometry

public enum LoomSelectionShapeModel {
    public enum Segment: Equatable {
        case move(CGPoint)
        case line(CGPoint)
        case arc(corner: CGPoint, next: CGPoint, radius: CGFloat)
        case close
    }

    public static func radius(lineHeight: CGFloat) -> CGFloat {
        guard lineHeight.isFinite, lineHeight > 0 else { return 0 }
        return min(lineHeight * 0.25, lineHeight / 2)
    }

    public static func band(baseline: CGFloat, lineHeight: CGFloat, metrics: LoomLineMetrics) -> (y: CGFloat, height: CGFloat) {
        (baseline - lineHeight + lineHeight * 0.12, lineHeight + ceil(metrics.descent - metrics.leading))
    }

    public static func groups(_ rects: [CGRect], minWidth: CGFloat = 2) -> [[CGRect]] {
        let sorted = rects.compactMap { r -> CGRect? in
            var s = r.standardized
            guard !s.isNull, s.minX.isFinite, s.minY.isFinite, s.maxX.isFinite, s.maxY.isFinite, s.height > 0 else { return nil }
            if s.width < minWidth { s.size.width = minWidth }
            return s
        }.sorted { $0.midY < $1.midY }
        var groups: [[CGRect]] = []
        for r in sorted {
            var r = r
            if var a = groups.last?.last, r.minY - a.maxY <= min(a.height, r.height) * 0.5,
               r.minX < a.maxX, r.maxX > a.minX, r.midY > a.midY {
                let m = min(max((a.maxY + r.minY) / 2, a.midY), r.midY)
                a.size.height = m - a.minY
                r.size.height = r.maxY - m
                r.origin.y = m
                let index = groups.count - 1
                let line = groups[index].count - 1
                groups[index][line] = a
                groups[index].append(r)
            } else {
                groups.append([r])
            }
        }
        return groups
    }

    public static func outline(_ group: [CGRect]) -> [CGPoint] {
        var raw: [CGPoint] = []
        raw.reserveCapacity(group.count * 4)
        for r in group {
            raw.append(CGPoint(x: r.maxX, y: r.minY))
            raw.append(CGPoint(x: r.maxX, y: r.maxY))
        }
        for r in group.reversed() {
            raw.append(CGPoint(x: r.minX, y: r.maxY))
            raw.append(CGPoint(x: r.minX, y: r.minY))
        }
        var points: [CGPoint] = []
        for p in raw where points.last.map({ abs($0.x - p.x) > 0.001 || abs($0.y - p.y) > 0.001 }) ?? true {
            points.append(p)
        }
        if points.count > 1, let f = points.first, let l = points.last, abs(f.x - l.x) <= 0.001, abs(f.y - l.y) <= 0.001 {
            points.removeLast()
        }
        var changed = true
        while changed, points.count > 3 {
            changed = false
            var i = 0
            while i < points.count, points.count > 3 {
                let a = points[(i + points.count - 1) % points.count], b = points[i], c = points[(i + 1) % points.count]
                let cross = (b.x - a.x) * (c.y - b.y) - (b.y - a.y) * (c.x - b.x)
                if abs(cross) <= 0.0001 {
                    points.remove(at: i)
                    changed = true
                } else {
                    i += 1
                }
            }
        }
        return points
    }

    public static func segments(_ points: [CGPoint], outerRadius: CGFloat, innerRadius: CGFloat) -> [Segment] {
        let n = points.count
        guard n >= 3 else { return [] }
        func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat { hypot(b.x - a.x, b.y - a.y) }
        var out: [Segment] = []
        out.reserveCapacity(n + 2)
        let last = points[n - 1], first = points[0]
        out.append(.move(CGPoint(x: (last.x + first.x) / 2, y: (last.y + first.y) / 2)))
        for i in 0..<n {
            let prev = points[(i + n - 1) % n], p = points[i], next = points[(i + 1) % n]
            let turn = (p.x - prev.x) * (next.y - p.y) - (p.y - prev.y) * (next.x - p.x)
            let radius = turn > 0 ? outerRadius : innerRadius
            let r = min(radius, distance(prev, p) / 2, distance(p, next) / 2)
            if r > 0.01 {
                out.append(.arc(corner: p, next: next, radius: r))
            } else {
                out.append(.line(p))
            }
        }
        out.append(.close)
        return out
    }

    public static func segments(_ rects: [CGRect], radius: CGFloat) -> [Segment] {
        groups(rects).flatMap { segments(outline($0), outerRadius: radius, innerRadius: radius) }
    }

    public static func lineRects(_ lines: [(frame: CGRect, flush: CGFloat)], width: CGFloat, join: CGFloat,
                                 padding: (side: CGFloat, top: CGFloat, bottom: CGFloat) = (0, 0, 0)) -> [CGRect] {
        var spans = lines.map { $0.frame.width }
        for index in lines.indices.sorted(by: { spans[$0] > spans[$1] }) {
            let span = spans[index]
            for other in [index - 1, index + 1] where spans.indices.contains(other) && span > spans[other] && span - spans[other] < join {
                spans[other] = span
            }
        }
        return zip(lines, spans).map { line, span in
            let centered = line.flush == 0.5
            let x = centered ? floor((width - span) / 2) : (line.flush == 1 ? width - span : line.frame.minX) - padding.side
            return CGRect(x: x, y: line.frame.minY - padding.top, width: span + padding.side * (centered ? 4 : 2),
                          height: line.frame.height + padding.top + padding.bottom)
        }
    }
}
