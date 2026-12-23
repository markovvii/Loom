import Foundation
import LoomCoreAnimation

public struct LoomTextMorph {
    public struct Letter: Hashable {
        public let bytes: Range<Int>
        public let units: Range<Int>
    }

    public struct Text {
        public private(set) var letters: [Letter] = []
        fileprivate var glyphs: [TextMorphGlyph] = []
        fileprivate let string: String

        public init(_ string: String) { self.string = string }

        public mutating func add(_ letter: Letter, line: Int, frame: CGRect, baseline: CGFloat, style: Int) {
            letters.append(letter)
            glyphs.append(TextMorphGlyph(location: letter.units.lowerBound, line: line, ink: CGPoint(x: frame.minX, y: baseline), frame: frame, cell: .zero, style: style))
        }

        public func center(of letter: Int) -> CGPoint { CGPoint(x: glyphs[letter].frame.midX, y: glyphs[letter].frame.midY) }
    }

    public struct Pose: Equatable {
        public static let rest = Pose()

        public var x = 0.0
        public var y = 0.0
        public var scale = 1.0
        public var opacity = 1.0

        fileprivate func mixed(_ other: Pose, move: Double, fade: Double) -> Pose {
            Pose(x: x + (other.x - x) * move, y: y + (other.y - y) * move, scale: scale + (other.scale - scale) * move,
                 opacity: opacity + (other.opacity - opacity) * fade)
        }
    }

    public struct Step: Equatable {
        public let letter: Int
        public let isNew: Bool
        public let pose: Pose
    }

    private struct Track {
        let letter: Int
        let isNew: Bool
        let from: Pose
        let to: Pose
        let move: LoomAnimationTiming
        let fade: LoomAnimationTiming
    }

    public static var maxLetters: Int { 600 }

    public let old: Text
    public let new: Text
    private let tracks: [Track]
    private let start: Double
    private let duration: Double

    public init?(from old: Text, to new: Text, sameInk: Bool, shift: CGPoint, curve: LoomCurve?, interrupting running: LoomTextMorph? = nil, at time: Double) {
        guard !old.glyphs.isEmpty, !new.glyphs.isEmpty, old.glyphs.count + new.glyphs.count <= Self.maxLetters else { return nil }
        let timing = TextMorphTiming(curve: curve), lines = max(old.lines, new.lines)
        let plan = TextMorphGlyphPlan(from: old.glyphs, to: new.glyphs, pairs: TextMorphDiff.pairs(old.string as NSString, new.string as NSString),
                                      sameInk: sameInk, shift: shift, timing: timing, lines: lines)
        var shown = [Pose](repeating: .rest, count: old.glyphs.count)
        if let running, running.isRunning(at: time), running.new.letters == old.letters {
            for step in running.steps(at: time) where step.isNew { shown[step.letter] = step.pose }
        }
        func ease(_ seconds: Double, _ delay: Double = 0) -> LoomAnimationTiming { LoomAnimationTiming(kind: .bezier(0.22, 1, 0.36, 1), duration: seconds, delay: delay) }
        func fade(_ seconds: Double, _ delay: Double = 0) -> LoomAnimationTiming { LoomAnimationTiming(kind: .timing("easeOut"), duration: seconds, delay: delay) }
        let move = curve ?? ease(timing.duration)
        var ghosts: [Track] = [], moved: [Track] = [], leaving: [Track] = [], entering: [Track] = []
        for step in plan.moves {
            let known = shown[step.old], target = new.center(of: step.new), left = old.center(of: step.old)
            let from = Pose(x: Double(step.from.x - target.x) + known.x, y: Double(step.from.y - target.y) + known.y, scale: known.scale, opacity: step.ghost == nil ? known.opacity : 0)
            moved.append(Track(letter: step.new, isNew: true, from: from, to: .rest, move: move, fade: fade(timing.duration)))
            guard let ghost = step.ghost else { continue }
            ghosts.append(Track(letter: step.old, isNew: false,
                                from: Pose(x: Double(ghost.from.x - left.x) + known.x, y: Double(ghost.from.y - left.y) + known.y, scale: known.scale, opacity: known.opacity),
                                to: Pose(x: Double(ghost.to.x - left.x), y: Double(ghost.to.y - left.y), opacity: 0), move: move, fade: fade(timing.duration)))
        }
        for step in plan.removed {
            var from = shown[step.glyph]
            from.x += Double(shift.x)
            from.y += Double(shift.y)
            leaving.append(Track(letter: step.glyph, isNew: false, from: from, to: Pose(x: from.x, y: from.y - 2, scale: 0.82, opacity: 0),
                                 move: ease(timing.fadeOut, step.delay), fade: fade(timing.fadeOut, step.delay)))
        }
        for step in plan.inserted {
            entering.append(Track(letter: step.glyph, isNew: true, from: Pose(y: 3, scale: 0.88, opacity: 0), to: .rest,
                                  move: ease(timing.fadeIn, step.delay), fade: fade(timing.fadeIn, step.delay)))
        }
        self.old = old
        self.new = new
        tracks = leaving + ghosts + moved + entering
        start = time
        duration = max(timing.settle, plan.insertionEnd, plan.removed.isEmpty ? 0 : plan.removalEnd)
    }

    public static func letters(of string: String) -> [Letter] {
        var bytes = 0
        return TextMorphDiff.graphemes(string as NSString).compactMap { grapheme in
            let start = bytes
            bytes += grapheme.text.utf8.count
            return grapheme.kind == .space ? nil : Letter(bytes: start..<bytes, units: grapheme.location..<grapheme.location + grapheme.text.utf16.count)
        }
    }

    public func isRunning(at time: Double) -> Bool { time < start + duration }

    public func steps(at time: Double) -> [Step] {
        let elapsed = time - start
        var steps: [Step] = []
        steps.reserveCapacity(tracks.count)
        var move = 0.0, fade = 0.0
        for i in tracks.indices {
            let track = tracks[i]
            if i == 0 || track.move != tracks[i - 1].move { move = track.move.progress(at: elapsed) }
            if i == 0 || track.fade != tracks[i - 1].fade { fade = track.fade.progress(at: elapsed) }
            let pose = track.from.mixed(track.to, move: move, fade: fade)
            if pose.opacity > 0 { steps.append(Step(letter: track.letter, isNew: track.isNew, pose: pose)) }
        }
        return steps
    }
}

private extension LoomTextMorph.Text {
    var lines: Int { (glyphs.last?.line ?? 0) + 1 }
}
