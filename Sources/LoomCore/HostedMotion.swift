import Foundation

package struct LoomSlide: Equatable {
    package let direction: CGPoint
    package let fade: Bool

    package init?(_ name: Substring) {
        var base = name
        var fade = false
        if base.hasSuffix("Fade") {
            base = base.dropLast(4)
            fade = true
        }
        switch base {
        case "slideRight": direction = CGPoint(x: 1, y: 0)
        case "slideLeft": direction = CGPoint(x: -1, y: 0)
        case "slideBottom": direction = CGPoint(x: 0, y: 1)
        case "slideTop": direction = CGPoint(x: 0, y: -1)
        default: return nil
        }
        self.fade = fade
    }

    package func offset(distance: CGFloat?, size: CGSize, flipped: Bool) -> CGPoint {
        let along = direction.x != 0 ? size.width : size.height
        let length = max(0, distance ?? along)
        return CGPoint(x: direction.x * length, y: direction.y * length * (flipped ? 1 : -1))
    }
}

public struct LoomHostedMotion: Equatable {
    package enum Pace: Equatable {
        case timing(LoomTiming), gentleSpring, bouncySpring
    }

    package struct Slide: Equatable {
        package let offset: CGPoint
        package let pace: Pace
    }

    public struct Scale: Equatable {
        public let factor: CGFloat
        package let pace: Pace
        package let aroundPivot: Bool
    }

    public struct Fade: Equatable {
        public let duration: Double
        public let timing: LoomTiming
    }

    package let duration: Double
    package let slide: Slide?
    public let scale: Scale?
    public let fade: Fade?

    package static let softFade = Fade(duration: 0.2, timing: .named("easeOut"))

    package init?(entering side: LoomTransition.Side, of owner: Element, size: CGSize, flipped: Bool) {
        let motion = LoomSideMotion(side, animation: owner.style.animation, curve: owner.style.animationCurve)
        duration = motion.duration
        if let slide = LoomSlide(side.name) {
            (self.slide, fade) = Self.sliding(slide, side, motion, size: size, flipped: flipped)
            scale = nil
            return
        }
        slide = nil
        switch side.name {
        case "nativeSoftGrow":
            scale = Scale(factor: side.scale ?? 0.1, pace: .gentleSpring, aroundPivot: false)
            fade = Self.softFade
        case "grow", "springGrow":
            let springs = side.name == "springGrow"
            scale = Scale(factor: side.scale ?? 0.2, pace: springs ? .bouncySpring : .timing(motion.timing), aroundPivot: springs)
            fade = Fade(duration: motion.duration, timing: motion.timing)
        case "fade", "opacity":
            scale = nil
            fade = Fade(duration: motion.duration, timing: motion.timing)
        default: return nil
        }
    }

    public init(leaving side: LoomTransition.Side, of owner: Element, size: CGSize, flipped: Bool) {
        let motion = LoomSideMotion(side, animation: owner.style.animation, curve: owner.style.animationCurve)
        duration = motion.duration
        if let slide = LoomSlide(side.name) {
            (self.slide, fade) = Self.sliding(slide, side, motion, size: size, flipped: flipped)
            scale = nil
            return
        }
        slide = nil
        switch side.name {
        case "nativeSoftShrink":
            scale = Scale(factor: side.scale ?? 0.1, pace: .gentleSpring, aroundPivot: false)
            fade = Self.softFade
        case "shrink", "springShrink":
            scale = Scale(factor: side.scale ?? 0.2, pace: side.name == "springShrink" ? .bouncySpring : .timing(motion.timing), aroundPivot: false)
            fade = Fade(duration: motion.duration, timing: motion.timing)
        default:
            scale = nil
            fade = Fade(duration: motion.duration, timing: motion.timing)
        }
    }

    private static func sliding(_ slide: LoomSlide, _ side: LoomTransition.Side, _ motion: LoomSideMotion, size: CGSize, flipped: Bool) -> (Slide, Fade?) {
        let springs = side.curve == .spring
        let step = Slide(offset: slide.offset(distance: side.scale, size: size, flipped: flipped), pace: springs ? .gentleSpring : .timing(motion.timing))
        return (step, slide.fade ? Fade(duration: motion.duration, timing: springs ? .named("easeOut") : motion.timing) : nil)
    }

    package static func center(of size: CGSize, anchor: CGPoint, pivot: CGPoint? = nil) -> CGPoint {
        let pivot = pivot ?? CGPoint(x: size.width * 0.5, y: size.height * 0.5)
        return CGPoint(x: pivot.x - size.width * anchor.x, y: pivot.y - size.height * anchor.y)
    }

    package static func owner(of element: Element) -> Element? {
        var current: Element? = element
        while let candidate = current {
            if candidate.style.transition.contains("|") { return candidate }
            current = candidate.parent
        }
        return nil
    }

    package static func moveCurve(of owner: Element) -> LoomCurve? {
        let duration = owner.style.animation
        guard duration > 0 else { return nil }
        return owner.style.animationCurve ?? LoomCurve(kind: .timing("easeInOut"), duration: duration, delay: 0)
    }
}
