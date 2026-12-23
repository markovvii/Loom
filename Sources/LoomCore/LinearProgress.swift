import Foundation

public struct LoomLinearOptions: Equatable {
    public enum Align { case bottom, center, top }

    public var align: Align = .bottom
    public var round = false
    public var radius: CGFloat?
    public var minimum = false
    public var fetching: CGFloat = 0
    public var fetchingColor: Value = .null
    public var ranges: [Range<CGFloat>] = []
    public var preview: CGFloat?
    public var previewColor: Value = .null
    public var scrubber = ""
    public var live = true
    public var scrubUsesControlWidth = false

    public struct Playback: Equatable {
        public var duration: Double
        public var begin: Double?
        public var offset: Double
        public var speed: Float
        public var seek: Int?

        public init(duration: Double, begin: Double?, offset: Double, speed: Float, seek: Int?) {
            self.duration = duration
            self.begin = begin
            self.offset = offset
            self.speed = speed
            self.seek = seek
        }
    }

    public init(_ v: Value) {
        guard case let .record(r) = v else { return }
        for (k, value) in r {
            switch k {
            case "align":
                switch value.text {
                case "center": align = .center
                case "top": align = .top
                default: align = .bottom
                }
            case "round": round = value.isTruthy
            case "radius": radius = value.asDouble.map { CGFloat($0) }
            case "minimum": minimum = value.isTruthy
            case "fetching": fetching = value.asDouble.map { CGFloat($0) } ?? 0
            case "fetchingColor": fetchingColor = value
            case "preview": preview = value.asDouble.map { CGFloat($0) }
            case "previewColor": previewColor = value
            case "scrubber": scrubber = value.text
            case "live": live = value.isTruthy
            case "scrubUsesControlWidth": scrubUsesControlWidth = value.isTruthy
            case "ranges":
                ranges = (value.asList ?? []).compactMap { item in
                    guard let pair = item.asList, pair.count == 2, let a = pair[0].asCoordinate, let b = pair[1].asCoordinate, a <= b else { return nil }
                    return a..<b
                }
            default: break
            }
        }
    }

    private static let durationField = LoomFieldSite.make("duration")
    private static let beginField = LoomFieldSite.make("begin")
    private static let offsetField = LoomFieldSite.make("offset")
    private static let speedField = LoomFieldSite.make("speed")
    private static let seekField = LoomFieldSite.make("seek")

    public static func playback(_ v: Value) -> Playback? {
        guard case let .record(p) = v, let duration = durationField.read(p).asDouble else { return nil }
        return Playback(duration: duration, begin: beginField.read(p).asDouble, offset: offsetField.read(p).asDouble ?? 0, speed: Float(speedField.read(p).asDouble ?? 1), seek: seekField.read(p).asDouble.flatMap { Int(exactly: $0.rounded(.towardZero)) })
    }
}

public struct LoomLinearGeometry {
    public var options = LoomLinearOptions(.null)
    public var height: CGFloat = 4
    public var insets = Insets()

    public init() {}

    public static func floor(_ v: CGFloat, _ scale: CGFloat) -> CGFloat {
        let s = max(1, scale)
        return (v * s).rounded(.down) / s
    }

    private static func unit(_ v: CGFloat) -> CGFloat { min(max(v.isNaN ? 0 : v, 0), 1) }

    public var radius: CGFloat { options.round ? height / 2 : 0 }
    public var progressRadius: CGFloat { options.radius ?? radius }

    public func container(in bounds: CGRect, scale: CGFloat) -> CGRect {
        let w = bounds.width - insets.leading - insets.trailing
        switch options.align {
        case .bottom: return CGRect(x: insets.leading, y: bounds.height - height, width: w, height: height)
        case .top: return CGRect(x: insets.leading, y: 0, width: w, height: height)
        case .center: return CGRect(x: insets.leading, y: Self.floor((bounds.height - height) / 2, scale), width: w, height: height)
        }
    }

    public func fraction(atX x: CGFloat, bounds: CGRect, scale: CGFloat) -> CGFloat {
        let c = container(in: bounds, scale: scale)
        guard c.width > 0 else { return 0 }
        return min(max(max(x - c.minX, 0) / c.width, 0), 1)
    }

    public func scrubFraction(atX x: CGFloat, bounds: CGRect, scale: CGFloat) -> Double {
        guard options.scrubUsesControlWidth else { return Double(Float(fraction(atX: x, bounds: bounds, scale: scale))) }
        guard bounds.width > 0 else { return 0 }
        return Double(min(max((x - bounds.minX) / bounds.width, 0), 1))
    }

    public func progress(at value: CGFloat, in container: CGRect, scale: CGFloat) -> CGRect {
        CGRect(x: 0, y: 0, width: Self.floor(max(container.width * value, options.minimum ? height : 0), scale), height: height)
    }

    public func fetching(in container: CGRect, scale: CGFloat) -> CGRect {
        CGRect(x: 0, y: 0, width: max(0, Self.floor(container.width * options.fetching, scale)), height: max(0, height))
    }

    public func visibleRanges(at value: CGFloat) -> [Range<CGFloat>] {
        var count = 0
        for r in options.ranges where r.contains(value) { count += 1 }
        return count == options.ranges.count ? options.ranges : options.ranges.filter { $0.contains(value) }
    }

    public func frame(of range: Range<CGFloat>, in container: CGRect, scale: CGFloat) -> CGRect {
        CGRect(x: range.lowerBound * container.width, y: Self.floor((container.height - height) / 2, scale), width: (range.upperBound - range.lowerBound) * container.width, height: height)
    }

    public func preview(at value: CGFloat, in container: CGRect, scale: CGFloat) -> (frame: CGRect, hidden: Bool)? {
        guard let preview = options.preview else { return nil }
        let p = Self.unit(preview)
        return (CGRect(x: 0, y: 0, width: Self.floor(container.width * p, scale), height: height), p <= Self.unit(value))
    }

    public func scrubber(size: CGSize, progressWidth: CGFloat, in container: CGRect, bounds: CGRect, scale: CGFloat) -> CGRect {
        let x = max(0, min(container.minX + progressWidth - size.width / 2, container.maxX - size.width))
        return CGRect(origin: CGPoint(x: x, y: Self.floor((bounds.height - size.height) / 2, scale)), size: size)
    }

    public func keepsPlaybackLayout(from a: CGFloat, to b: CGFloat) -> Bool {
        for r in options.ranges where r.contains(a) != r.contains(b) { return false }
        guard let preview = options.preview else { return true }
        let p = Self.unit(preview)
        return (p <= Self.unit(a)) == (p <= Self.unit(b))
    }
}

public struct LoomLinearPlayback {
    public enum Step: Equatable {
        case keep
        case finish
        case start(LoomLinearOptions.Playback)
    }

    private struct Applied {
        let seek: Int?
        let duration: Double
        let begin: Double
        let offset: Double
        let speed: Float
        let width: CGFloat
        let scrubber: CGRect

        var end: Double { begin + (duration - offset) / Double(speed) }

        func time(at t: Double) -> Double { (t - begin) * Double(speed) + offset }

        func continues(_ b: Applied) -> Bool {
            seek == b.seek && speed == b.speed && duration == b.duration && width == b.width && scrubber == b.scrubber
                && abs((offset - b.offset) + (b.begin - begin) * Double(speed)) < 0.2
        }
    }

    private var applied: Applied?
    public private(set) var source: LoomLinearOptions.Playback?
    private var startedAt: Double?

    public init() {}

    public var isPlaying: Bool { applied != nil }

    public mutating func reposition() { applied = nil }

    public func isRunning(at t: Double) -> Bool {
        guard let a = applied else { return false }
        return a.speed <= 0 || t < a.end
    }

    public mutating func apply(_ p: LoomLinearOptions.Playback, at t: Double, width: CGFloat, scrubber: CGRect, attached: Bool) -> Step {
        if source == p, attached { return .keep }
        var run = p
        if p.begin == nil { run.begin = source == p ? startedAt : nil }
        source = p
        let next = Applied(seek: p.seek, duration: p.duration, begin: run.begin ?? t, offset: run.offset, speed: p.speed, width: width, scrubber: scrubber)
        startedAt = next.begin
        if let a = applied, attached, a.continues(next) { return .keep }
        if next.speed > 0, t >= next.end {
            applied = nil
            return .finish
        }
        applied = next
        return .start(run)
    }

    public func fraction(at t: Double) -> Double {
        guard let a = applied, a.duration > 0 else { return 1 }
        let fraction = a.time(at: t) / a.duration
        return fraction.isNaN ? 0 : max(0, min(1, fraction))
    }

    public func wait(at t: Double, steps: Double) -> Double? {
        guard let a = applied, a.duration > 0, a.speed != 0, steps > 0 else { return nil }
        let time = a.time(at: t), forward = a.speed > 0
        let left = forward ? a.duration - time : time, early = forward ? -time : time - a.duration
        guard left > 0 else { return nil }
        let wait = (early > 0 ? early : min(left, a.duration / steps)) / abs(Double(a.speed))
        return wait.isFinite ? wait : nil
    }
}
