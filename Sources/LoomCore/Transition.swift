import Foundation

public struct LoomTransition {
    private let enterText: Substring
    private let exitText: Substring?

    public init(_ text: String) {
        if text == "none" {
            enterText = "none"
            exitText = "none"
            return
        }
        let (enter, exit) = Substring(text).cut(at: "|")
        enterText = enter
        exitText = exit?.isEmpty == false ? exit : nil
    }

    public var enter: Side { Side(enterText) }
    public var exit: Side? { exitText.map(Side.init) }
    public var hasExit: Bool { exitText != nil }

    public struct Side: Equatable {
        public enum Curve: String {
            case linear, easeIn, easeOut, easeOutCirc, easeInOut, spring
        }

        public let name: Substring
        public let scale: CGFloat?
        public let duration: Double?
        public let curve: Curve?
        public let offset: CGPoint?
        public let blurRadius: CGFloat?
        public let blurDuration: Double?
        public let sinksBelowSiblings: Bool
        public let lifts: Bool
        public let isImmediate: Bool

        init(_ text: Substring) {
            let (motion, effects) = text.cut(at: "+")
            let (kind, timing) = motion.cut(at: "/")
            let (name, scale) = kind.cut(at: "@")
            let (duration, curve) = timing?.cut(at: "/") ?? ("", nil)
            self.name = name
            self.scale = scale.flatMap { Double($0) }.map { CGFloat($0) }
            self.duration = Double(duration)
            self.curve = curve.flatMap { Curve(rawValue: String($0)) }
            isImmediate = text == "none"

            var offset: CGPoint?
            var blurRadius: Double?
            var blurDuration: Double?
            var sinks = false
            var lifts = false
            for effect in effects?.split(separator: "+") ?? [] {
                if effect == "below" {
                    sinks = true
                } else if effect.hasPrefix("lift") {
                    lifts = true
                } else if effect.hasPrefix("blur") {
                    let (radius, duration) = effect.dropFirst(4).cut(at: "/")
                    blurRadius = Double(radius)
                    if let duration { blurDuration = Double(duration) }
                } else if let axis = effect.first, axis == "x" || axis == "y", let value = Double(effect.dropFirst()), value.isFinite {
                    let clamped = CGFloat(max(-100_000, min(100_000, value)))
                    var moved = offset ?? .zero
                    if axis == "x" { moved.x = clamped } else { moved.y = clamped }
                    offset = moved
                }
            }
            self.offset = offset
            self.blurRadius = blurRadius.map { CGFloat(max(0, $0)) }
            self.blurDuration = blurDuration.map { max(0, $0) }
            sinksBelowSiblings = sinks
            self.lifts = lifts
        }
    }
}

public extension ElementStyle {
    var ownFade: LoomCurve? { transition == "fade" || transition == "opacity" ? animationCurve : nil }
}

public enum LoomExit {
    case transition(LoomTransition.Side, Element)
    case own(LoomCurve)
    case timed(Double)

    public init?(_ element: Element, root: Element, ownFade: @autoclosure () -> LoomCurve?, animation: Double) {
        var current: Element? = element
        while let x = current {
            if let side = LoomTransition(x.style.transition).exit {
                self = .transition(side, x)
                return
            }
            if x === root { break }
            current = x.parent
        }
        if let own = ownFade() {
            self = .own(own)
        } else if animation > 0 {
            self = .timed(animation)
        } else {
            return nil
        }
    }
}

private extension Substring {
    func cut(at separator: Character) -> (head: Substring, tail: Substring?) {
        guard let index = firstIndex(of: separator) else { return (self, nil) }
        return (self[..<index], self[self.index(after: index)...])
    }
}
