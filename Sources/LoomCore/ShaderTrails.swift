import Foundation

struct LoomShaderTrail {
    static let maxCopies = 18
    static let falloff = 0.55
    static let cutoff = 0.008

    var moveX = 0.0
    var moveY = 0.0
    var grow = 0.0
    var spread = 0.0
    var spreadChange = 0.0
    var soft = 0.0
    var limit = Double.infinity
    var frame = 1.0 / 120
    var width = 1.0

    init?(_ value: Value) {
        guard case let .record(r) = value else { return nil }
        func number(_ field: Value?) -> Double?? {
            guard let field, field != .null else { return .some(nil) }
            guard let d = field.asDouble, d.isFinite else { return nil }
            return .some(max(-Double(LoomShaderInstanceSpec.limit), min(Double(LoomShaderInstanceSpec.limit), d)))
        }
        func pair(_ field: Value?) -> (Double?, Double?)? {
            guard let field, field != .null else { return (nil, nil) }
            guard let list = field.asList, list.count <= 2 else { return nil }
            guard let first = number(list.first), let second = number(list.count > 1 ? list[1] : nil) else { return nil }
            return (first, second)
        }
        guard let move = pair(r["move"]), let spreads = pair(r["spread"]),
              let grow = number(r["grow"]), let soft = number(r["soft"]), let limit = number(r["limit"]),
              let frame = number(r["frame"]), let width = number(r["width"]) else { return nil }
        moveX = move.0 ?? 0
        moveY = move.1 ?? 0
        spread = spreads.0 ?? 0
        spreadChange = spreads.1 ?? 0
        self.grow = grow ?? 0
        self.soft = soft ?? 0
        self.limit = limit.map { max(0, $0) } ?? .infinity
        self.frame = frame.map { max(0, $0) } ?? 1.0 / 120
        self.width = width ?? 1
    }

    func forEachCopy(x: Double, y: Double, scale: Double, opacity: Double, _ body: (Double, Double, Double, Double) -> Void) {
        let vertical = min(abs(moveY), limit)
        let travel = max(vertical, abs(moveX))
        let haze = max(spread, spread - spreadChange)
        let moving = travel > 0.01
        let span = max(travel, haze, moving ? soft : 0)
        let density = min(1, (1.0 / 90) / max(frame, 1.0 / 120))
        let count = span > 1 ? max(3, Int((Double(min(2 + Int(span.rounded(.down)), LoomShaderTrail.maxCopies)) * density).rounded(.down))) : 1
        var weights = [Double](repeating: 0, count: count)
        var total = 0.0
        for i in 0..<count {
            let k = count > 1 ? Double(i) / Double(count - 1) * 2 - 1 : 0
            weights[i] = 1 - LoomShaderTrail.falloff * k * k
            total += weights[i]
        }
        let stretch = moving ? max(min(span, limit) / travel, 1) : 1
        let zoom = moving ? 0 : span / max(width, 1)
        for i in 0..<count {
            let alpha = opacity * weights[i] / total
            guard alpha > LoomShaderTrail.cutoff else { continue }
            let f = count > 1 ? Double(i) / Double(count - 1) : 1
            body(x + moveX * (f - 1) * stretch + (f - 0.5) * (spread + (f - 1) * spreadChange),
                 y + moveY * (f - 1) * stretch,
                 scale + (f - 1) * grow + (f - 0.5) * zoom,
                 alpha)
        }
    }

    static func append(_ record: LoomRecord, trail value: Value, to out: inout [LoomShaderInstanceSpec]) -> Bool {
        guard let trail = LoomShaderTrail(value), let base = LoomShaderInstanceSpec(.record(record)),
              let args = record["args"]?.asList, args.count >= 3,
              let x = args[0].asDouble, let y = args[1].asDouble, let scale = args[2].asDouble else { return false }
        let centreX = record["x"]?.asDouble ?? 0
        let centreY = record["y"]?.asDouble ?? 0
        let opacity = max(0, min(1, record["opacity"]?.asDouble ?? 1))
        let bound = Double(LoomShaderInstanceSpec.limit)
        let argumentBound = Double(LoomShaderInstanceSpec.argumentLimit)
        trail.forEachCopy(x: x, y: y, scale: scale, opacity: opacity) { copyX, copyY, copyScale, alpha in
            var values = base.values
            values[0] = Float(max(-bound, min(bound, centreX + (copyX - x))))
            values[1] = Float(max(-bound, min(bound, centreY + (copyY - y))))
            values[6] = Float(alpha)
            values[7] = Float(max(-argumentBound, min(argumentBound, copyX)))
            values[8] = Float(max(-argumentBound, min(argumentBound, copyY)))
            values[9] = Float(max(-argumentBound, min(argumentBound, copyScale)))
            out.append(LoomShaderInstanceSpec(values: values, cell: base.cell, glyph: base.glyph))
        }
        return true
    }
}
