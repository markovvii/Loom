import CLoomHost
import Foundation
import LoomCore

final class GlassWave {
    struct Arc {
        var start: CGPoint
        var out: CGPoint
        var into: CGPoint
        var end: CGPoint

        func mixed(_ o: Arc, _ t: CGFloat) -> Arc {
            func mix(_ a: CGPoint, _ b: CGPoint) -> CGPoint { CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t) }
            return Arc(start: mix(start, o.start), out: mix(out, o.out), into: mix(into, o.into), end: mix(end, o.end))
        }

        var boundsX: (min: CGFloat, max: CGFloat) {
            let p0 = Double(start.x), p1 = Double(out.x), p2 = Double(into.x), p3 = Double(end.x)
            var low = min(p0, p3), high = max(p0, p3)
            let a = 3 * (-p0 + 3 * p1 - 3 * p2 + p3), b = 6 * (p0 - 2 * p1 + p2), c = 3 * (p1 - p0)
            func sample(_ t: Double) {
                guard t > 0, t < 1 else { return }
                let u = 1 - t
                let x = u * u * u * p0 + 3 * u * u * t * p1 + 3 * u * t * t * p2 + t * t * t * p3
                low = min(low, x)
                high = max(high, x)
            }
            if abs(a) < 1e-12 {
                if abs(b) > 1e-12 { sample(-c / b) }
            } else {
                let d = b * b - 4 * a * c
                if d >= 0 {
                    let root = d.squareRoot()
                    sample((-b - root) / (2 * a))
                    sample((-b + root) / (2 * a))
                }
            }
            return (CGFloat(low), CGFloat(high))
        }
    }

    static let barAlphas = [0.35, 0.55, 1], discAlphas = [0.15, 0.3, 1]
    private static let recolor = 0.3
    private static let shade = 0.07
    private static let steps = [-1.593, -0.967, -0.589, -0.282, 0, 0.282, 0.589, 0.967, 1.593]

    private(set) var spec: LoomGlassWaveSpec
    private var model: LoomGlassWaveModel
    private var disc: LoomGlassDiscModel
    private var active = false
    private var still = false
    private var heard: Double?
    private var drawn: Double?
    private var inks: [Ink] = []
    private var fade: (from: [Ink], since: Double)?

    init(_ spec: LoomGlassWaveSpec) {
        self.spec = spec
        model = LoomGlassWaveModel(crests: spec.crests, seed: spec.seed)
        disc = LoomGlassDiscModel(seed: spec.seed)
    }

    static func of(_ e: Element) -> GlassWave {
        let spec = LoomGlassWaveSpec(e.style.glassWave)
        if let known = e.renderObject as? GlassWave, known.spec.seed == spec.seed, known.spec.crests == spec.crests, (known.spec.disc == nil) == (spec.disc == nil) {
            known.spec = spec
            return known
        }
        let made = GlassWave(spec)
        e.renderObject = made
        return made
    }

    private var flows: Bool { !spec.flat && !still && (spec.disc == nil ? spec.animated && active : !disc.settled) }
    var isMoving: Bool { flows || fade != nil }

    func update(_ level: Double, _ ends: [Ink], active: Bool, still: Bool, at time: Double) {
        self.active = active
        self.still = still
        if level != heard {
            heard = level
            model.setLevel(CGFloat(level) / spec.maxLevel)
            disc.setLevel(CGFloat(level) / spec.maxLevel)
        }
        disc.setActive(spec.animated)
        if ends != inks {
            fade = inks.isEmpty || still ? nil : (colors(at: time), time)
            inks = ends
        }
        if let since = fade?.since, time - since >= Self.recolor { fade = nil }
        let step = CGFloat(max(0, min(0.05, time - (drawn ?? time))))
        drawn = time
        guard flows, step > 0 else { return }
        if spec.disc == nil { model.advance(by: step) } else { disc.advance(by: step) }
    }

    func colors(at time: Double) -> [Ink] {
        guard let fade else { return inks }
        return zip(fade.from, inks).map { $0.mixed($1, min(1, (time - fade.since) / Self.recolor)) }
    }

    static func arcs(_ values: [Float], _ shape: Int, corners count: Int, handle: CGFloat, closed: Bool, place: (CGPoint) -> CGPoint) -> [Arc] {
        let base = shape * (count * 4 + 2)
        func toward(_ a: CGPoint, _ b: CGPoint, _ length: CGFloat) -> CGPoint {
            let k = length / max(hypot(b.x - a.x, b.y - a.y), .leastNormalMagnitude)
            return CGPoint(x: (b.x - a.x) * k, y: (b.y - a.y) * k)
        }
        func outline(_ offset: Int) -> [Arc] {
            let points = (0..<count).map { place(CGPoint(x: CGFloat(values[base + offset + $0 * 2]), y: CGFloat(values[base + offset + $0 * 2 + 1]))) }
            func point(_ i: Int) -> CGPoint { points[closed ? (i + count) % count : max(0, min(count - 1, i))] }
            return (0..<(closed ? count : count - 1)).map { i in
                let a = point(i), b = point(i + 1), reach = handle * hypot(b.x - a.x, b.y - a.y)
                let out = toward(point(i - 1), b, reach), into = toward(a, point(i + 2), reach)
                return Arc(start: a, out: CGPoint(x: a.x + out.x, y: a.y + out.y), into: CGPoint(x: b.x - into.x, y: b.y - into.y), end: b)
            }
        }
        return zip(outline(0), outline(count * 2)).map { $0.mixed($1, CGFloat(values[base + count * 4])) }
    }

    func paint(_ c: Canvas, _ bounds: CGRect, at time: Double) {
        if c.alpha < 1, c.faded({ self.paint($0, bounds, at: time); return true }) { return }
        let ends = colors(at: time)
        let angle = atan2(c.t.b, c.t.a) * 180 / .pi + 90
        func fill(_ from: CGFloat, _ to: CGFloat, _ alpha: Double) {
            let span = max(0.001, Double(to - from))
            loom_gradient(Float(angle))
            loom_gradient_stop(Float(-Double(from) / span), ends[0].opaque(alpha * c.alpha).packed)
            loom_gradient_stop(Float((Double(bounds.width) * 2 - Double(from)) / span), ends[1].opaque(alpha * c.alpha).packed)
            loom_path_fill(0, false)
        }
        if spec.disc == nil, spec.flat {
            let bar = CGRect(x: 0, y: 0, width: bounds.width, height: min(spec.rest, bounds.height))
            return c.fill(bar, Radii(Double(spec.rest) / 2).clamped(bar.size), nil, gradient: Gradient(stops: [(0, ends[0].opaque(1)), (1, ends[0].mixed(ends[1], 0.5).opaque(1))], angle: angle))
        }
        c.clipping(bounds, Radii()) { c in
            if let side = spec.disc { ring(c, bounds, side, fill) } else { bar(c, bounds, fill) }
        }
    }

    private func ring(_ c: Canvas, _ bounds: CGRect, _ side: CGFloat, _ fill: (CGFloat, CGFloat, Double) -> Void) {
        let values = disc.parameters(disc: side, flat: spec.flat), count = LoomGlassDiscModel.pointCount
        let size = CGFloat(values[values.count - 2]), handle = CGFloat(values[values.count - 1])
        let first = spec.flat ? 2 : 3 - spec.crests
        for shape in first..<3 {
            let scale = size * CGFloat(values[shape * (count * 4 + 2) + count * 4 + 1])
            let arcs = Self.arcs(values, shape, corners: count, handle: handle, closed: true) { CGPoint(x: bounds.midX + $0.x * scale, y: bounds.midY + $0.y * scale) }
            loom_path_begin()
            c.move(Double(arcs[0].start.x), Double(arcs[0].start.y))
            var low = CGFloat.infinity, high = -CGFloat.infinity
            for arc in arcs {
                c.cubic(Double(arc.out.x), Double(arc.out.y), Double(arc.into.x), Double(arc.into.y), Double(arc.end.x), Double(arc.end.y))
                let range = arc.boundsX
                low = min(low, range.min)
                high = max(high, range.max)
            }
            loom_path_close()
            fill(low.isFinite ? low : 0, high.isFinite ? high : bounds.width, Self.discAlphas[shape])
        }
    }

    private func bar(_ c: Canvas, _ bounds: CGRect, _ fill: (CGFloat, CGFloat, Double) -> Void) {
        let values = model.parameters(width: bounds.width, spec: spec), count = LoomGlassWaveModel.pointCount, first = 3 - spec.crests
        let edge = Double(spec.edgeInset(width: bounds.width) * bounds.width)
        for shape in first..<3 {
            let arcs = Self.arcs(values, shape, corners: count, handle: 0.5, closed: false) { CGPoint(x: $0.x * bounds.width, y: self.spec.rest + $0.y * self.spec.amplitude) }
            if shape == first { shadow(c, Double(bounds.width), edge, arcs) }
            outline(c, Double(bounds.width), edge, arcs)
            fill(0, bounds.width, Self.barAlphas[shape])
        }
    }

    private func edge(_ c: Canvas, _ arcs: [Arc], lowered dy: Double = 0) {
        for arc in arcs.reversed() {
            c.cubic(Double(arc.into.x), Double(arc.into.y) + dy, Double(arc.out.x), Double(arc.out.y) + dy, Double(arc.start.x), Double(arc.start.y) + dy)
        }
    }

    private func outline(_ c: Canvas, _ width: Double, _ x: Double, _ arcs: [Arc]) {
        let rest = Double(spec.rest), y = min(rest, width) / 2, k = 0.4477152501
        loom_path_begin()
        c.move(x, 0)
        c.line(width - x, 0)
        c.cubic(width - x * k, 0, width, y * k, width, y)
        c.line(width, rest - y)
        c.cubic(width, rest - y * k, width - x * k, rest, width - x, rest)
        edge(c, arcs)
        c.cubic(x * k, rest, 0, rest - y * k, 0, rest - y)
        c.line(0, y)
        c.cubic(0, y * k, x * k, 0, x, 0)
        loom_path_close()
    }

    private func shadow(_ c: Canvas, _ width: Double, _ x: Double, _ arcs: [Arc]) {
        let rest = Double(spec.rest)
        for (i, step) in Self.steps.enumerated() {
            let dy = LoomGlassWaveSpec.shadowDrop + step * LoomGlassWaveSpec.shadowBlur, side = rest + max(0, dy)
            let left = x * (1 - (Double(i) + 0.5) / Double(Self.steps.count) / 2)
            loom_path_begin()
            c.move(width - x, rest)
            c.line(width - left, rest)
            c.line(width - left, side)
            c.line(width - x, side)
            c.line(width - x, rest + dy)
            edge(c, arcs, lowered: dy)
            c.line(x, side)
            c.line(left, side)
            c.line(left, rest)
            c.line(x, rest)
            loom_path_close()
            loom_path_fill(Ink(0, 0, 0, Self.shade / Double(Self.steps.count) * c.alpha).packed, false)
        }
    }
}

extension Painter {
    func glassWave(_ e: Element, _ c: Canvas, _ bounds: CGRect) -> Bool {
        guard bounds.width > 0, bounds.height > 0 else { return false }
        let wave = GlassWave.of(e), colors = wave.spec.colors
        let ends = (0..<2).map { i in
            let value = i < colors.count ? colors[i] : colors.first ?? .null
            return palette.ink(value == .null ? e.effectiveForeground : ColorRef(value), "accent")
        }
        wave.update(e.style.value, ends, active: glass.keyWindow(), still: reducesMotion, at: time)
        wave.paint(c, bounds, at: time)
        return wave.isMoving
    }
}
