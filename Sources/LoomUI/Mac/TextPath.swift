import LoomCore
import LoomCoreAnimationCA
import LoomGeometry

final class TextPathLetters {
    struct Cluster {
        let layer: CALayer
        let distance: CGFloat
        var copy: Int = 0
    }

    let container: CALayer
    let clusters: [Cluster]
    private let boxSerial: UInt64
    private let color: CGColor
    private let size: CGSize
    private let scale: CGFloat
    private var state = LoomTextPathLayout.State()
    private(set) var moves = false
    var placed: LoomTextPathSpec? { state.placed }
    var carried: CGFloat { state.carried }
    private let layout: LoomTextPathSpec

    func builtFor(_ spec: LoomTextPathSpec) -> Bool { layout.sameLayout(as: spec) }

    static let maxClusters = LoomTextPathLayout.maxClusters
    static let animationKey = LoomTextPathLayout.animationKey

    init?(box: TextBox, spec: LoomTextPathSpec, color: CGColor, bounds: CGRect, scale rawScale: CGFloat, inset: Insets, align: Align, space: CGColorSpace) {
        guard let atlas = LoomGlyphAtlas.make(box: box, color: color, bounds: bounds, scale: rawScale, inset: inset, align: align, space: space, limit: TextPathLetters.maxClusters) else { return nil }
        let layerScale = max(1, rawScale)
        let pens = TextPathLetters.pens(box)
        let container = LetterLayer()
        container.frame = bounds
        container.contentsScale = layerScale
        let glyphInputs = zip(atlas.glyphs, atlas.cells).map { letter, cell in
            LoomTextPathLayout.GlyphInput(
                line: letter.line,
                location: letter.unit,
                frame: CGRect(x: cell.x, y: cell.y, width: cell.width, height: cell.height),
                origin: box.origins.indices.contains(letter.line) ? box.origins[letter.line] : .zero
            )
        }
        let layouts = LoomTextPathLayout.clusterLayouts(
            lineCount: box.lines.count,
            boxHeight: box.size.height,
            atlasOrigin: atlas.at,
            pens: pens,
            glyphs: glyphInputs,
            centered: spec.centered,
            copies: spec.copies,
            tracking: spec.tracking
        )
        var clusters: [Cluster] = []
        clusters.reserveCapacity(layouts.count)
        for item in layouts {
            let cell = atlas.cells[item.glyphIndex]
            let l = LetterLayer()
            l.contents = atlas.image
            l.contentsScale = layerScale
            l.contentsRect = CGRect(x: cell.part_x, y: cell.part_y, width: cell.part_width, height: cell.part_height)
            l.bounds = CGRect(x: 0, y: 0, width: cell.width, height: cell.height)
            l.anchorPoint = item.anchorPoint
            l.position = item.center
            container.addSublayer(l)
            clusters.append(Cluster(layer: l, distance: item.distance, copy: item.copy))
        }
        layout = spec
        self.container = container
        self.clusters = clusters
        boxSerial = box.serial
        self.color = color
        size = bounds.size
        scale = rawScale
    }

    func matches(_ box: TextBox, _ color: CGColor, _ size: CGSize, _ scale: CGFloat) -> Bool {
        boxSerial == box.serial && size == self.size && scale == self.scale && CFEqual(color, self.color)
    }

    typealias PenKey = LoomTextPathLayout.PenKey
    typealias Pen = LoomTextPathLayout.Pen

    static func pens(_ box: TextBox) -> [PenKey: Pen] {
        var out: [PenKey: Pen] = [:]
        var lineStart: CGFloat = 0
        for (index, line) in box.lines.enumerated() {
            for cluster in line.clusters(in: box.string) {
                out[PenKey(line: index, location: cluster.location)] = Pen(x: cluster.extent.minX, advance: max(0, cluster.extent.maxX - cluster.extent.minX), lineStart: lineStart)
            }
            lineStart += line.metrics.width
        }
        return out
    }

    func travelled(_ spec: LoomTextPathSpec, on host: CALayer? = nil) -> CGFloat? {
        state.travelled(spec: spec, now: (host ?? container).convertTime(CACurrentMediaTime(), from: nil))
    }

    func place(_ spec: LoomTextPathSpec, bounds: CGRect, animate: Bool, carried: CGFloat = 0) {
        let clusterSpecs = clusters.map { LoomTextPathLayout.ClusterSpec(distance: $0.distance, copy: $0.copy) }
        moves = animate
        guard let plan = state.place(
            spec: spec,
            bounds: bounds,
            animate: animate,
            carried: carried,
            now: container.convertTime(CACurrentMediaTime(), from: nil),
            clusters: clusterSpecs
        ) else { return }
        LoomLayerTransaction.begin(animated: false)
        for (c, at) in zip(clusters, plan.placements) {
            c.layer.position = at.point
            c.layer.transform = CATransform3DMakeRotation(at.angle, 0, 0, 1)
            c.layer.removeAnimation(forKey: TextPathLetters.animationKey)
            c.layer.removeAnimation(forKey: LoomTextPathLayout.rotationAnimationKey)
        }
        if let animation = plan.animation, let begin = state.animatedFrom {
            let points = animation.points.map { NSValue(point: $0) }
            let angles = animation.angles.map { NSNumber(value: $0) }
            let times = animation.keyTimes.map { NSNumber(value: $0) }
            for (c, timeOffset) in zip(clusters, animation.timeOffsets) {
                let move = CAKeyframeAnimation("position", values: points, times: times)
                let turn = CAKeyframeAnimation("transform.rotation.z", values: angles, times: times)
                for a in [move, turn] {
                    a.duration = animation.duration
                    a.repeatCount = .infinity
                    a.beginTime = begin
                    a.timeOffset = timeOffset
                    a.isRemovedOnCompletion = false
                }
                c.layer.add(move, forKey: TextPathLetters.animationKey)
                c.layer.add(turn, forKey: LoomTextPathLayout.rotationAnimationKey)
            }
        }
        LoomLayerTransaction.commit()
    }

    func remove() {
        container.removeFromSuperlayer()
    }
}

final class TextStream {
    private static let opaque = CGColor(gray: 0, alpha: 1)
    private let cover = CALayer()
    private let solid = CALayer()
    private weak var host: CALayer?
    private var outgoing: CALayer?
    private var start: CGFloat = 0

    var visiblePrefix: CGFloat {
        solid.presentation().map { LoomTextStreamPlan.visiblePrefix(shown: $0.bounds.width, outset: TextLayer.outset) } ?? start
    }

    static func supports(_ box: TextBox) -> Bool {
        box.lines.count <= 1 && box.key.host == nil && box.emojis.isEmpty
            && box.images.isEmpty && box.spoilers.isEmpty && box.quotes.isEmpty
    }

    static func outgoing(_ image: CGImage, in frame: CGRect, suffix rect: CGRect, scale: CGFloat) -> CALayer {
        let ghost = CALayer()
        ghost.frame = frame
        ghost.contents = image
        ghost.contentsScale = scale
        ghost.contentsGravity = .center
        ghost.opacity = 0
        ghost.name = "loom.stream.outgoing"
        let suffix = CALayer()
        suffix.backgroundColor = opaque
        suffix.frame = rect
        ghost.mask = suffix
        return ghost
    }

    func run(on host: CALayer, in parent: CALayer, plan: LoomTextStreamPlan, outgoing: CALayer?, interrupted: Bool, completion: @escaping () -> Void) {
        self.host = host
        self.outgoing = outgoing
        start = plan.start
        let curve = LoomCurve.timingFunction(LoomTextStreamPlan.timing)
        let edge = CAGradientLayer()

        LoomLayerTransaction.begin(animated: false)
        cover.name = "loom.stream.cover"
        cover.frame = plan.cover
        solid.anchorPoint = .zero
        solid.frame = plan.solid
        solid.backgroundColor = Self.opaque
        edge.anchorPoint = .zero
        edge.frame = plan.edge
        edge.colors = [Self.opaque, CGColor(gray: 0, alpha: 0)]
        edge.startPoint = CGPoint(x: 0, y: 0.5)
        edge.endPoint = CGPoint(x: 1, y: 0.5)
        cover.addSublayer(solid)
        cover.addSublayer(edge)
        host.mask = cover
        if let outgoing {
            parent.insertSublayer(outgoing, below: host)
            let leave = CABasicAnimation("opacity", from: 1, to: 0, seconds: LoomTextStreamPlan.fadeOut, curve: .init(name: .easeOut))
            outgoing.add(leave, forKey: "loom.stream.leave")
        }
        let begin = host.convertTime(CACurrentMediaTime() + plan.wait, from: nil)
        let grow = CABasicAnimation("bounds.size.width", from: plan.from, to: plan.to, seconds: plan.duration, curve: curve)
        grow.beginTime = begin
        grow.fillMode = .backwards
        let slide = grow.copy() as! CABasicAnimation
        slide.keyPath = "position.x"
        if !interrupted {
            let show = CABasicAnimation("opacity", from: 0, to: 1, seconds: LoomTextStreamPlan.fadeIn)
            show.beginTime = begin
            show.fillMode = .backwards
            edge.add(show, forKey: "loom.stream.show")
        }
        CATransaction.setCompletionBlock { [weak self] in
            self?.finish()
            completion()
        }
        solid.add(grow, forKey: "loom.stream.grow")
        edge.add(slide, forKey: "loom.stream.slide")
        LoomLayerTransaction.commit()
    }

    func finish() {
        LoomLayerTransaction.begin(animated: false)
        if host?.mask === cover { host?.mask = nil }
        outgoing?.removeFromSuperlayer()
        outgoing = nil
        LoomLayerTransaction.commit()
    }
}
