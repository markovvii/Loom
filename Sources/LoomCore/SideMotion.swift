
public struct LoomSideMotion: Equatable {
    public let duration: Double
    public let timing: LoomTiming

    public init(_ side: LoomTransition.Side, animation: Double, curve: LoomCurve?) {
        let own = LoomSideMotion.timing(ofSide: side.curve)
        if let given = side.duration {
            duration = given
            timing = own ?? .named("easeInOut")
        } else {
            duration = LoomSideMotion.isSoft(side.name) ? 0.3 : LoomSideMotion.duration(animation)
            timing = own ?? LoomSideMotion.timing(ofView: curve)
        }
    }

    package static func duration(_ animation: Double) -> Double {
        animation > 0 ? animation : 0.2
    }

    package static func timing(ofView curve: LoomCurve?) -> LoomTiming {
        switch curve?.kind {
        case let .timing(name)?: return .named(name)
        case let .bezier(a, b, c, d)?: return .bezier(a, b, c, d)
        case .spring?, nil: return .named("easeInOut")
        }
    }

    package static func isSoft(_ name: Substring) -> Bool {
        name == "softGrow" || name == "softGrowHold" || name == "softShrink" || name == "nativeSoftGrow" || name == "nativeSoftShrink"
    }

    private static func timing(ofSide curve: LoomTransition.Side.Curve?) -> LoomTiming? {
        switch curve {
        case .linear?: return .named("linear")
        case .easeIn?: return .named("easeIn")
        case .easeOut?: return .named("easeOut")
        case .easeOutCirc?: return .bezier(0, 0.55, 0.45, 1)
        case .easeInOut?: return .named("easeInOut")
        case .spring?, nil: return nil
        }
    }
}
