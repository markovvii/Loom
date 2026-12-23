import Foundation
import LoomGeometry
@_exported import struct LoomGeometry.System

public struct LoomSpring: Equatable {
    public let mass: CGFloat
    public let stiffness: CGFloat
    public let damping: CGFloat

    public init(mass: CGFloat, stiffness: CGFloat, damping: CGFloat) {
        self.mass = mass
        self.stiffness = stiffness
        self.damping = damping
    }
}

public struct LoomGlassSpec: Equatable {
    public var radius: CGFloat
    public var tint: CGColor?
    public var tintAlpha: CGFloat
    public var appearance: String?
    public var shadow: Bool
    public var border: Bool
    public var forceBlur: Bool
    public var customTint: Bool

    public init(radius: CGFloat, tint: CGColor? = nil, tintAlpha: CGFloat = 0.3, appearance: String? = nil, shadow: Bool = true, border: Bool = true, forceBlur: Bool = false, customTint: Bool = false) {
        self.radius = radius
        self.tint = tint
        self.tintAlpha = tintAlpha
        self.appearance = appearance
        self.shadow = shadow
        self.border = border
        self.forceBlur = forceBlur
        self.customTint = customTint
    }
}

public enum LoomHostedGlassLayout {
    case standalone
    case grouped
    case deferred
}
