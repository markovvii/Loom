import Foundation
import LoomCore

struct LoomTabInk {
    var icons: [CALayer]
    var neutral: [Double]
    var selected: [Double]
}

final class LoomMetalLens {
    private static var lenses = LoomWeakSet<LoomMetalLens>()

    static func drawAll() {
        for lens in lenses.live { lens.draw() }
    }

    let pill = LoomLensLayers.plain()
    let output = LoomMetalGlassLayer()
    let raised = LoomMetalGlassLayer()
    var sources: [LoomLensSource] = []
    var ink: LoomTabInk?
    var restShown = true
    var redraws: () -> Void = {}
    private weak var items: CALayer?
    private var picked = false
    private var link: LoomFrameLink?
    private var surfaces = LoomSurfaceRing<LoomGlassSurface>()
    private(set) var inFlight = 0
    private var springs = LoomGlassLensSprings()
    private var flex = GlassLensFlex()
    private var dark = false
    private var isDark: Bool { glass?.look.dark ?? dark }
    private let pictures = (0..<3).map { _ in CALayer() }
    private(set) var draws = 0
    private(set) var lastSeconds = 0.0
    var scale: CGFloat = 2

    init(in host: LoomHostLayer) {
        for l in [output, raised] {
            l.anchorPoint = .zero
            l.contentsGravity = .resize
        }
        pill.isHidden = true
        for l in [pill, output] { host.appKitLayer?.addSublayer(l) }
        LoomMetalLens.lenses.insert(self)
    }

    deinit { link?.invalidate() }

    func raise(over items: CALayer, picked: Bool = false) {
        self.items = items
        self.picked = picked
        springs.followsTabs = true
        guard let parent = items.superlayer else { return raised.removeFromSuperlayer() }
        let layers = parent.sublayers ?? []
        guard let index = layers.firstIndex(of: items) else { return }
        if raised.superlayer !== parent || layers.firstIndex(of: raised) != index + 1 { parent.insertSublayer(raised, above: items) }
    }

    private var raises: Bool { items != nil && raised.superlayer != nil && (picked || !sources.isEmpty) }
    private var glass: LoomMetalGlass? {
        guard !picked, let bar = items?.superlayer as? LoomLayer, let glass = bar.surface?.metalGlass, glass.group != nil else { return nil }
        return glass
    }
    private var rests: Bool { items != nil && raised.superlayer != nil && progress <= 0.001 }

    var progress: CGFloat { CGFloat(springs.optics(at: LoomMetalLens.now(), grid: LoomMetalLens.grid)) }

    static func now() -> Double { LoomMetalGlass.clock?() ?? LoomScreenFrames.shared.modelTime }

    private static var grid: MetalGlassSegmentedLens.FrameGrid? {
        LoomMetalGlass.clock == nil ? LoomScreenFrames.shared.frameGrid : LoomMetalGlass.frameGrid
    }

    private func startQueued(waiting: Bool) {
        springs.startQueued(replaying: LoomMetalGlass.clock != nil, grid: LoomMetalLens.grid, timerTime: waiting ? nil : LoomMetalLens.now())
    }

    func update(frame: CGRect, progress: CGFloat, scale: CGFloat, restingTint: CGColor?, animation: LoomLensAnimation) {
        self.scale = scale
        if let c = restingTint?.converted(to: LoomRasterSpace.sRGB, intent: .defaultIntent, options: nil)?.components, c.count >= 3 {
            dark = (c[0] + c[1] + c[2]) / 3 > 0.5
        }
        pill.backgroundColor = restingTint
        if !springs.isPlaced || animation.duration <= 0 || LoomMetalGlass.stills {
            springs.place(frame, progress: Double(progress))
            flex.reset()
            if progress <= 0 { highlight(frame) }
        } else {
            springs.move(to: frame, progress: Double(progress), receipt: LoomMetalGlass.clock?() ?? LoomScreenFrames.shared.hostTime())
            startQueued(waiting: true)
        }
        DispatchQueue.main.async { [weak self] in self?.draw() }
        guard link == nil, !LoomMetalGlass.stills else { return }
        link = LoomScreenFrames.shared.link(maxFps: 0) { [weak self] _ in
            guard let self else { return }
            self.startQueued(waiting: false)
            DispatchQueue.main.async { [weak self] in self?.draw() }
            if self.springs.isSettled(at: LoomMetalLens.now()), self.flex.isSettled(at: LoomMetalLens.now()), self.inFlight == 0, !self.raises || self.progress <= 0.001, self.raised.contents == nil || !self.rests {
                self.link?.invalidate()
                self.link = nil
                DispatchQueue.main.async { [weak self] in self?.draw() }
            }
        }
    }

    func remove() {
        link?.invalidate()
        link = nil
        for l in [pill, output, raised] {
            l.removeAllAnimations()
            l.removeFromSuperlayer()
        }
        output.contents = nil
        surfaces.clear()
        raised.contents = nil
        sources = []
        springs.remove()
        highlight(nil)
    }

    private func highlight(_ frame: CGRect?) {
        guard let glass, let host = output.superlayer else { return }
        let next = restShown ? frame.map { host.convert($0, to: glass.layer) } : nil
        glass.keepsClean = frame == nil && springs.isPlaced
        guard glass.highlight != next else { return }
        glass.highlight = next
        redraws()
    }

    private func rest(at frame: CGRect, size: CGSize) {
        guard let glass else { return show(pill: frame, size: size) }
        highlight(frame)
        pill.isHidden = true
        if output.contents != nil { output.contents = nil }
        guard raised.contents != nil, LoomMetalGlass.stills || glass.shownHighlight != nil || !restShown else { return }
        LoomLayerTransaction.still { raised.contents = nil }
    }

    private func show(pill frame: CGRect, size: CGSize) {
        LoomLayerTransaction.still {
            pill.isHidden = false
            pill.position = frame.origin
            pill.bounds = CGRect(origin: .zero, size: size)
            pill.setAffineTransform(CGAffineTransform(scaleX: frame.width / size.width, y: frame.height / size.height))
            pill.cornerRadius = min(size.width, size.height) / 2
            for l in [output, raised] where l.contents != nil { l.contents = nil }
        }
    }

    private struct Sheets {
        var below: CALayer
        var inside: CALayer?
        var rest: CALayer
        var selected: CALayer?
        var neutral: CALayer?
    }

    private func sheets(_ items: CALayer, lens frame: CGRect, size: CGSize, progress: CGFloat, lift: CGFloat, shown: CGFloat) -> Sheets? {
        let live = !LoomMetalGlass.stills
        guard let host = output.superlayer else { return nil }
        let lens = items.convert(frame, from: host), rounded = CGMutablePath(), radius = min(size.width, size.height) / 2
        let corner = CGSize(width: min(lens.width / 2, radius * lens.width / size.width), height: min(lens.height / 2, radius * lens.height / size.height))
        rounded.addRoundedRect(in: lens, cornerWidth: corner.width, cornerHeight: corner.height)
        let icons = ink?.icons ?? [], limit = LoomLayerCopyLimit(stop: CALayer(), skipped: Set(icons.map(ObjectIdentifier.init)))
        guard let whole = LoomLayerCopy(items, presentation: live, limit: limit) else { return nil }
        let everything = items.bounds.union(lens).insetBy(dx: -64, dy: -64)
        func placed(_ copy: LoomLayerCopy, at origin: CGPoint) -> CALayer {
            let layer = copy.make()
            layer.anchorPoint = .zero
            layer.position = origin
            layer.transform = CATransform3DIdentity
            return layer
        }
        func sheet(_ layers: [CALayer]) -> CALayer {
            let sheet = LoomLensLayers.plain()
            sheet.bounds = items.bounds
            for layer in layers { sheet.addSublayer(layer) }
            return sheet
        }
        func clipped(_ layers: [CALayer], outside: Bool, opacity: CGFloat = 1) -> CALayer {
            let clip = sheet(layers), window = CAShapeLayer(), path = CGMutablePath()
            clip.position = items.bounds.origin
            clip.bounds.origin = items.bounds.origin
            if outside { path.addRect(everything) }
            path.addPath(rounded)
            window.path = path
            window.fillRule = outside ? .evenOdd : .nonZero
            clip.mask = window
            clip.opacity = Float(opacity)
            return clip
        }
        func white(_ layers: [CALayer]) -> CALayer {
            let fill = LoomLensLayers.plain(), shape = LoomLensLayers.plain()
            for l in [fill, shape] {
                l.frame = everything
                l.bounds.origin = everything.origin
            }
            fill.backgroundColor = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
            for layer in layers { shape.addSublayer(layer) }
            fill.mask = shape
            return fill
        }
        func glyphs() -> [CALayer] {
            icons.compactMap { icon in LoomLayerCopy(icon, presentation: live).map { placed($0, at: items.convert(icon.bounds, from: icon).origin) } }
        }
        func magnified(_ content: (LoomLensSource) -> [CALayer]) -> [CALayer] {
            let magnification = 1 + 0.16 * lift
            return sources.compactMap { source in
                let frame = items.convert(source.layer.bounds, from: source.layer)
                guard frame.intersects(lens) else { return nil }
                let layer = LoomLensLayers.plain()
                layer.setAffineTransform(CGAffineTransform(translationX: frame.midX * (1 - magnification), y: frame.midY * (1 - magnification)).scaledBy(x: magnification, y: magnification))
                for item in content(source) { layer.addSublayer(item) }
                return layer
            }
        }
        let below = sheet([innerShadow(lens, corner: corner, progress: progress)])
        guard !sources.isEmpty else {
            below.addSublayer(placed(whole, at: .zero))
            return Sheets(below: below, rest: sheet([]))
        }
        let origin = items.bounds.origin
        var inside = [clipped(magnified { source in
            LoomLayerCopy(source.layer, presentation: live, limit: limit).map { [placed($0, at: items.convert(source.layer.bounds, from: source.layer).origin)] } ?? []
        }, outside: false, opacity: shown)]
        if shown < 1 { inside.insert(clipped([placed(whole, at: origin)], outside: false), at: 0) }
        var made = Sheets(below: below, inside: sheet(inside), rest: sheet([clipped([placed(whole, at: origin)], outside: true)]))
        guard !icons.isEmpty else { return made }
        var selected = [clipped([white(magnified { source in
            icons.filter { $0.isDescendant(of: source.layer) }.compactMap { icon in LoomLayerCopy(icon, presentation: live).map { placed($0, at: items.convert(icon.bounds, from: icon).origin) } }
        })], outside: false, opacity: shown)]
        if shown < 1 { selected.insert(clipped([white(glyphs())], outside: false), at: 0) }
        made.selected = sheet(selected)
        made.neutral = sheet([clipped([white(glyphs())], outside: true)])
        return made
    }

    private func innerShadow(_ lens: CGRect, corner: CGSize, progress: CGFloat) -> CALayer {
        let clip = LoomLensLayers.plain(), window = CAShapeLayer(), ring = CAShapeLayer(), path = CGMutablePath()
        clip.frame = lens
        window.path = CGPath(roundedRect: clip.bounds, cornerWidth: min(corner.width, clip.bounds.width / 2), cornerHeight: min(corner.height, clip.bounds.height / 2), transform: nil)
        clip.mask = window
        path.addRect(clip.bounds.insetBy(dx: -32, dy: -32))
        path.addRoundedRect(in: clip.bounds.insetBy(dx: -1, dy: -1), cornerWidth: corner.width + 1, cornerHeight: corner.height + 1)
        ring.frame = clip.bounds
        ring.path = path
        ring.fillRule = .evenOdd
        ring.fillColor = CGColor(gray: 0, alpha: 1)
        ring.shadowColor = CGColor(gray: 0, alpha: 1)
        ring.shadowOffset = CGSize(width: 0, height: 7 * progress)
        ring.shadowRadius = 3 * progress
        ring.shadowOpacity = Float(0.06 * progress)
        clip.addSublayer(ring)
        return clip
    }

    private func shownCenter(_ frame: CGRect, in host: CALayer) -> Double {
        let root = LoomMetalGlassLayer.captureRoot(for: host), point = CGPoint(x: frame.midX, y: frame.midY)
        guard let shown = host.presentation(), let top = root.presentation() else { return Double(host.convert(point, to: root).x) }
        return Double(shown.convert(point, to: top).x)
    }

    func draw() {
        guard #available(macOS 10.14, *), let host = output.superlayer, let pipelines = LoomMetalGlassPipelines.shared, springs.isPlaced else { return }
        let t = LoomMetalGlass.stills ? (LoomMetalGlass.clock?() ?? LoomHostClock.now + 10) : LoomMetalLens.now()
        let grid = LoomMetalLens.grid
        let progress = springs.optics(at: t, grid: grid)
        let lift = springs.progress(at: t, grid: grid)
        var frame = springs.frame(at: t, grid: grid)
        let size = frame.size
        if springs.followsTabs, !LoomMetalGlass.stills {
            let goal = springs.goal
            frame = flex.apply(to: frame, at: t)
            flex.follow(shownCenter(frame, in: host), from: shownCenter(goal, in: host), size: goal.size, lifted: lift > 0.001, at: t, period: grid?.period ?? 1.0 / 60)
        }
        guard frame.width >= 2, frame.height >= 2 else {
            output.contents = nil
            raised.contents = nil
            return
        }
        if items != nil, raised.superlayer != nil, progress <= 0.001 { return rest(at: frame, size: size) }
        pill.isHidden = true
        let shown = raises ? raised : output, hidden = raises ? output : raised
        if !LoomMetalGlass.stills, inFlight >= 2 { return }
        let root = LoomMetalGlassLayer.captureRoot(for: host, still: LoomMetalGlass.stills)
        let start = LoomHostClock.now
        let rect = host.convert(frame, to: root)
        let canvas = [Double(root.bounds.width), Double(root.bounds.height)]
        let tabs = springs.followsTabs ? GlassTabLens(rect: rect, size: size, optics: progress, progress: lift) : nil
        let bar = items?.superlayer.map { LoomMetalGlassGroup.rootFrame($0, in: root, live: !LoomMetalGlass.stills) } ?? rect
        guard let area = MetalGlassControlScenes.lens(frame: tabs == nil ? rect : rect.union(bar), canvas: canvas, scale: Double(scale)),
              var lens = tabs == nil ? area : tabs?.scene(canvas: canvas, scale: Double(scale)) else { return }
        let space = LoomMetalGlass.stills ? LoomMetalGlassSpace.sRGB : .shown(under: root)
        lens.renderOptions.targetGamma = space.gamma
        guard let plan = LoomMetalGlassGroup.plan(area, pad: raises ? 28 : 4).map({ LoomMetalGlassGroup.plan(lens, sharing: $0) }),
              let copy = LoomLayerCopy(root, presentation: !LoomMetalGlass.stills, limit: LoomLayerCopyLimit(stop: output, skipped: [], clip: plan.canvas)),
              let backdrop = pipelines.capture(copy, origin: plan.canvas.origin, width: plan.width, height: plan.height, scale: scale,
                                               background: root.backgroundColor ?? CGColor(gray: 1, alpha: 1), space: space.cgSpace, owner: self) else { return }
        guard let surface = surfaces.current(space: space.name, fits: { $0.width == plan.width && $0.height == plan.height },
                                             make: { LoomShaders.shared.makeStillTarget(width: plan.width, height: plan.height, space: space.cgSpace.copyPropertyList())?.0 }),
              let target = pipelines.device.makeTexture(descriptor: LoomMetalGlassPipelines.surfaceDescriptor(plan.width, plan.height), iosurface: surface, plane: 0) else { return }
        var keep: [Float]?
        let content: (MTLCommandBuffer, MTLTexture) -> Bool
        if raises, let items, let tabs {
            guard let made = sheets(items, lens: frame, size: size, progress: CGFloat(progress), lift: CGFloat(lift), shown: CGFloat(tabs.iconOpacity)) else { return }
            let grown = items.convert(items.bounds, to: root), origin = items.convert(plan.canvas.origin, from: root)
            let stretch = CGSize(width: grown.width / max(1, items.bounds.width), height: grown.height / max(1, items.bounds.height))
            func picture(_ layer: CALayer, owner: CALayer) -> MTLTexture? {
                let sheet = LoomLensLayers.plain()
                layer.setAffineTransform(CGAffineTransform(scaleX: stretch.width, y: stretch.height))
                sheet.addSublayer(layer)
                return pipelines.capture(origin: CGPoint(x: origin.x * stretch.width, y: origin.y * stretch.height), width: plan.width, height: plan.height, scale: scale,
                                         background: CGColor(gray: 0, alpha: 0), space: space.cgSpace, owner: owner) { sheet }
            }
            var drawn = LoomTabSheets()
            guard let below = picture(made.below, owner: raised), let rest = picture(made.rest, owner: pictures[0]) else { return }
            (drawn.below, drawn.rest) = (below, rest)
            if let inside = made.inside {
                drawn.inside = picture(inside, owner: pill)
                guard drawn.inside != nil else { return }
            }
            if let ink, let selected = made.selected, let neutral = made.neutral {
                guard let marked = picture(selected, owner: pictures[1]), let plain = picture(neutral, owner: pictures[2]) else { return }
                drawn.selected = (marked, GlassTabInk.blend(GlassTabInk.selected(ink.selected, dark: isDark), from: ink.selected, by: tabs.iconOpacity))
                drawn.neutral = (plain, GlassTabInk.blend(GlassTabInk.neutral(dark: isDark), from: ink.neutral, by: tabs.iconOpacity))
            }
            drawn.clean = glass?.group?.clean
            drawn.press = glass?.pressed(in: root, live: !LoomMetalGlass.stills)
            let shape = { (rect: CGRect) in LoomMetalGlassPipelines.keep(rect.offsetBy(dx: -plan.canvas.minX, dy: -plan.canvas.minY), radius: Double(rect.height) / 2, scale: Double(self.scale)) }
            keep = shape(rect).map { $0 + (shape(bar) ?? $0) }
            content = pipelines.tabContent(plan, tabs: tabs, canvas: canvas, scale: Double(scale), dark: isDark, sheets: drawn)
        } else {
            content = pipelines.lensContent(plan, rect: rect, canvas: canvas, scale: Double(scale), progress: progress, dark: dark)
        }
        surfaces.advance()
        let place = { [weak self] in
            guard let self, let parent = shown.superlayer else { return }
            let f = parent.convert(plan.canvas, from: root)
            if shown.frame != f { shown.frame = f }
            if shown.contentsScale != self.scale { shown.contentsScale = self.scale }
            if shown.opacity != 1 { shown.opacity = 1 }
            if hidden.contents != nil { hidden.contents = nil }
        }
        if LoomMetalGlass.stills {
            guard pipelines.renderControl(plan, backdrop: backdrop, overlay: target, keep: keep, keepComposite: true, content: content) != nil else { return }
            shown.contents = LoomShaders.readBack(target)
            place()
            if shown === raised { highlight(nil) }
        } else {
            inFlight += 1
            guard pipelines.renderControl(plan, backdrop: backdrop, overlay: target, keep: keep, keepComposite: false, content: content, completion: { [weak self] ok, _ in
                guard let self else { return }
                self.inFlight -= 1
                guard ok, self.springs.isPlaced, !self.rests else { return }
                LoomLayerTransaction.still {
                    shown.contents = surface
                    place()
                }
                if shown === self.raised { self.highlight(nil) }
            }) != nil else {
                inFlight -= 1
                return
            }
        }
        draws += 1
        lastSeconds = LoomHostClock.now - start
    }
}
