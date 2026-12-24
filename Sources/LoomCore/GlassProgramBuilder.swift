import Foundation

public struct GlassProgramFrame: Equatable, Sendable {
    public var originPixels: [Int]
    public var size: [Int]

    public init(originPixels: [Int], size: [Int]) {
        self.originPixels = originPixels
        self.size = size
    }

    public static func crop(_ plan: MetalGlassPlan) -> GlassProgramFrame {
        GlassProgramFrame(originPixels: plan.originPixels, size: [plan.width, plan.height])
    }

    public static func window(_ pixels: [Int]) -> GlassProgramFrame { GlassProgramFrame(originPixels: [0, 0], size: pixels) }
}

public struct GlassProgramMask {
    public var coverage: [UInt8]
    public var width: Int
    public var height: Int
    public var rect: CGRect

    public init(coverage: [UInt8], width: Int, height: Int, rect: CGRect) {
        self.coverage = coverage
        self.width = width
        self.height = height
        self.rect = rect
    }
}

public struct GlassProgramContent {
    public var rgba: [UInt8]
    public var width: Int
    public var height: Int
    public var rect: [Double]

    public init(rgba: [UInt8], width: Int, height: Int, rect: [Double]) {
        self.rgba = rgba
        self.width = width
        self.height = height
        self.rect = rect
    }
}

public struct GlassProgramOutline {
    public var steps: [MetalGlassPathSDF.Step]
    public var box: [Double]
    public var rect: [Double]
    public var coverage: ((Int, Int) -> [UInt8]?)?

    public init(steps: [MetalGlassPathSDF.Step], box: [Double], rect: [Double], coverage: ((Int, Int) -> [UInt8]?)? = nil) {
        self.steps = steps
        self.box = box
        self.rect = rect
        self.coverage = coverage
    }

    var localSteps: [MetalGlassPathSDF.Step] {
        func p(_ v: [Double]) -> [Double] { [v[0] - rect[0], rect[1] + rect[3] - v[1]] }
        return steps.map { step in
            switch step {
            case let .move(a): .move(p(a))
            case let .line(a): .line(p(a))
            case let .quad(a, b): .quad(p(a), p(b))
            case let .cubic(a, b, c): .cubic(p(a), p(b), p(c))
            case .close: .close
            }
        }
    }
}

public enum GlassProgramMember {
    case rounded(MetalGlassElement, rect: [Double])
    case path(GlassProgramOutline)

    public var rect: [Double] {
        switch self {
        case let .rounded(_, rect): rect
        case let .path(o): o.rect
        }
    }

    var box: [Double] {
        switch self {
        case let .rounded(e, _): e.frame
        case let .path(o): o.box
        }
    }
}

public enum GlassProgramShape {
    case analytic
    case path(GlassProgramOutline, dark: Bool)
    case group([GlassProgramMember], rect: [Double], smoothness: Double, clamp: Double)
}

public struct GlassProgramPress {
    public var state: MetalGlassPress.State
    public var frame: CGRect
    public var radius: Double
    public var dark: Bool
    public var highlight: MetalGlassVibrant?

    public init(state: MetalGlassPress.State, frame: CGRect, radius: Double, dark: Bool, highlight: MetalGlassVibrant? = nil) {
        self.state = state
        self.frame = frame
        self.radius = radius
        self.dark = dark
        self.highlight = highlight
    }
}

public struct GlassProgramGlass {
    public var plan: MetalGlassPlan
    public var shape: GlassProgramShape
    public var content: GlassProgramContent?
    public var foregroundAspect: Double?
    public var opacity: Double?
    public var press: [GlassProgramPress]

    public init(plan: MetalGlassPlan, shape: GlassProgramShape = .analytic, content: GlassProgramContent? = nil, foregroundAspect: Double? = nil,
                opacity: Double? = nil, press: [GlassProgramPress] = []) {
        self.plan = plan
        self.shape = shape
        self.content = content
        self.foregroundAspect = foregroundAspect
        self.opacity = opacity
        self.press = press
    }
}

struct GlassProgramBox: Equatable {
    var x: Int
    var y: Int
    var width: Int
    var height: Int

    var origin: [Float] { [Float(x), Float(y)] }
    var area: [Float] { [Float(x), Float(y), Float(width), Float(height)] }

    func union(_ o: GlassProgramBox) -> GlassProgramBox {
        let l = min(x, o.x), t = min(y, o.y)
        return GlassProgramBox(x: l, y: t, width: max(x + width, o.x + o.width) - l, height: max(y + height, o.y + o.height) - t)
    }
}

struct GlassProgramField {
    var image: Int
    var rect: [Float]
}

public final class GlassProgramBuilder {
    public let frame: GlassProgramFrame
    public private(set) var textures: [GlassProgramTexture] = []
    public private(set) var images: [GlassProgramImage] = []
    public private(set) var steps: [GlassProgramStep] = []
    var bounds: GlassProgramBox?
    private var failed = false

    public init(frame: GlassProgramFrame) {
        self.frame = frame
    }

    public func finish() -> GlassProgram? {
        guard !failed, let bounds, !steps.isEmpty else { return nil }
        let program = GlassProgram(bounds: bounds.area, textures: textures, images: images, steps: steps)
        return program.isValid ? program : nil
    }

    func fail() -> Bool {
        failed = true
        return false
    }

    static func padded(_ v: [Float], _ count: Int) -> [Float] {
        var out = v.prefix(count).map { $0.isNaN ? $0 : min(max($0, -1e30), 1e30) }
        out += [Float](repeating: 0, count: count - out.count)
        return out
    }

    func box(_ r: CGRect, scale: Double, outset: Int = 1, even: Bool = true) -> GlassProgramBox? {
        let ox = Double(frame.originPixels[0]), oy = Double(frame.originPixels[1])
        func clamp(_ v: Double, _ hi: Int) -> Int { Int(min(max(v, 0), Double(hi))) }
        guard [r.minX, r.minY, r.maxX, r.maxY].allSatisfy({ $0.isFinite }) else { return nil }
        var x0 = clamp((Double(r.minX) * scale - ox).rounded(.down) - Double(outset), frame.size[0])
        var y0 = clamp((Double(r.minY) * scale - oy).rounded(.down) - Double(outset), frame.size[1])
        let x1 = clamp((Double(r.maxX) * scale - ox).rounded(.up) + Double(outset), frame.size[0])
        let y1 = clamp((Double(r.maxY) * scale - oy).rounded(.up) + Double(outset), frame.size[1])
        if even {
            x0 &= ~1
            y0 &= ~1
        }
        guard x1 > x0, y1 > y0 else { return nil }
        return GlassProgramBox(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }

    var whole: GlassProgramBox { GlassProgramBox(x: 0, y: 0, width: frame.size[0], height: frame.size[1]) }

    private func cropped(_ plan: MetalGlassPlan) -> GlassProgramBox? {
        let x = plan.originPixels[0] - frame.originPixels[0], y = plan.originPixels[1] - frame.originPixels[1]
        let left = max(x, 0) & ~1, top = max(y, 0) & ~1
        let right = min(x + plan.width, frame.size[0]), bottom = min(y + plan.height, frame.size[1])
        guard right > left, bottom > top else { return nil }
        return GlassProgramBox(x: left, y: top, width: right - left, height: bottom - top)
    }

    func cover(_ b: GlassProgramBox) {
        bounds = bounds.map { $0.union(b) } ?? b
    }

    func texture(_ width: Int, _ height: Int, _ format: GlassProgramFormat, mips: Int = 1) -> Int {
        textures.append(GlassProgramTexture(width: width, height: height, format: format, mips: mips))
        return textures.count - 1
    }

    static func hash(_ bytes: [UInt8]) -> UInt64 {
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        for b in bytes { h = (h ^ UInt64(b)) &* 0x0000_0100_0000_01b3 }
        return h
    }

    func image(_ texture: GlassProgramTexture, _ content: GlassProgramImage.Content) -> Int {
        var w = GlassProgramWriter()
        w.texture(texture)
        switch content {
        case let .pixels(p):
            w.int(0)
            w.bytes.append(contentsOf: p)
        case let .steps(own, inner):
            w.int(1)
            own.forEach { w.texture($0) }
            inner.forEach { w.step($0, imageName: { self.images[$0].id }) }
        }
        let id = GlassProgramBuilder.hash(w.bytes)
        if let i = images.firstIndex(where: { $0.id == id && $0.texture == texture && $0.content == content }) { return i }
        images.append(GlassProgramImage(id: id, texture: texture, content: content))
        return images.count - 1
    }

    func pixels(_ width: Int, _ height: Int, _ format: GlassProgramFormat, _ data: [UInt8]) -> Int {
        image(GlassProgramTexture(width: width, height: height, format: format), .pixels(data))
    }

    func noField() -> Int { pixels(1, 1, .rgba16Float, [UInt8](repeating: 0, count: 8)) }

    func noise() -> Int {
        let side = MetalGlassGlowTables.noiseSide
        return pixels(side, side, .r8Unorm, MetalGlassGlowTables.noise)
    }

    func compute(_ shader: GlassProgramShader, _ entry: GlassProgramEntry, _ bindings: [GlassProgramBinding], _ target: GlassProgramTarget, _ size: [Int]) -> GlassProgramStep {
        GlassProgramStep(shader: shader, entry: entry, target: target, action: .compute(x: (size[0] + 7) / 8, y: (size[1] + 7) / 8), bindings: bindings)
    }

    func draw(_ shader: GlassProgramShader, _ entry: GlassProgramEntry, _ bindings: [GlassProgramBinding], _ target: GlassProgramTarget,
              blend: GlassProgramBlend = .replace, area: GlassProgramBox?) {
        steps.append(GlassProgramStep(shader: shader, entry: entry, target: target,
                                      action: .draw(blend: blend, first: 0, count: 3, area: area?.area), bindings: bindings))
        if target == .frame, let area { cover(area) }
    }

    func pyramid(_ plan: MetalGlassPlan) -> GlassProgramBinding {
        let p = plan.pyramid
        let stored = p.storedSize
        let format: GlassProgramFormat = p.captureHalf ? .rgba16Float : .rgba8Unorm
        let cap = texture(p.capSize[0], p.capSize[1], format)
        let pyr = p.skipsPyramid ? cap : texture(stored[0], stored[1], .rgba8Unorm, mips: p.mips)
        let ro = plan.scene.renderOptions
        func pass(_ entry: GlassProgramEntry, _ source: GlassProgramBinding, _ target: Int, _ mip: Int, _ size: [Int], _ params: [Float]) {
            let half = target == cap && p.captureHalf
            steps.append(compute(half ? .pyramid16 : .pyramid8, entry,
                                 [source, .target, .uniform(GlassProgramBuilder.padded(params, 16)), .linearSampler],
                                 .texture(target, mip: mip), size))
        }
        let co = p.capOriginCanvas
        pass(.capture, .frame, cap, 0, p.capSize, p.captureParameters(rootPixels: plan.rootPixels, originPixels: frame.originPixels))
        let captured = CGRect(x: Double(co[0]) * p.cpx, y: Double(co[1]) * p.cpx, width: Double(p.capSize[0]) * p.cpx, height: Double(p.capSize[1]) * p.cpx)
        if let b = box(captured, scale: 1, outset: 2) { cover(b) }
        if p.skipsPyramid { return .texture(cap) }
        func copy(_ entry: GlassProgramEntry, to level: Int, _ size: (width: Int, height: Int)) {
            pass(entry, .texture(cap), pyr, level, [size.width, size.height], p.copyValues(size.width, size.height, ro.pyramidEdgeMode) { Float($0) })
        }
        if !p.noBaseMip { copy(.copyBase, to: 0, p.levelSize(0)) }
        if p.blurredLevel < p.mips { copy(.copyBlur, to: p.blurredLevel, p.blurredSize) }
        for l in p.downsampledLevels {
            let size = p.levelSize(l)
            pass(.downsample, .textureMip(pyr, mip: l - 1), pyr, l, [size.width, size.height], p.downsampleParameters(width: size.width, height: size.height))
        }
        return .texture(pyr)
    }

    private func uniforms(_ plan: MetalGlassPlan, offset: [Int] = [0, 0]) -> [Float] {
        var s = plan.root
        s.originPx = [Double(frame.originPixels[0] + offset[0]), Double(frame.originPixels[1] + offset[1])]
        return GlassProgramBuilder.padded(MetalGlassPacker.pack(scene: s, capture: plan.pyramid.geometry), 332)
    }

    private func glassBindings(_ source: GlassProgramBinding, _ u: [Float], _ v: [Float], _ field: GlassProgramField?) -> [GlassProgramBinding] {
        [source, .linearSampler, .uniform(u), .uniform(GlassProgramBuilder.padded(v, 52)), .image(field?.image ?? noField()),
         .uniform(field?.rect ?? [0, 0, 1, 1])]
    }

    func controlBindings(_ source: GlassProgramBinding, uniforms u: [Float]? = nil, values: [Float] = [], params: [Float], aux: GlassProgramBinding? = nil,
                         field: GlassProgramField? = nil) -> [GlassProgramBinding] {
        glassBindings(source, u ?? [Float](repeating: 0, count: 332), values, field)
            + [.uniform(GlassProgramBuilder.padded(params, 84)), aux ?? .image(noField()), .image(noise())]
    }

    func controlParameters(_ values: [Float] = [], aux: GlassProgramBox? = nil, target: GlassProgramBox? = nil, table: [Float] = [0, 0]) -> [Float] {
        var p = GlassProgramBuilder.padded(values, 76)
        p += [Float(frame.originPixels[0]), Float(frame.originPixels[1])]
        p += aux?.origin ?? [0, 0]
        p += target?.origin ?? [0, 0]
        p += table
        return p
    }

    func composite(_ texture: Int, _ area: GlassProgramBox, opacity: Double, hardware: Bool) {
        let p = controlParameters([Float(opacity)], aux: area)
        draw(.controls, hardware ? .overFrag : .groupFrag, controlBindings(.frame, params: p, aux: .texture(texture)), .frame,
             blend: hardware ? .sourceOver : .replace, area: area)
    }

    func mixed(_ area: GlassProgramBox, opacity: Double?, _ body: () -> Void) {
        guard let opacity, opacity < 1 else { return body() }
        let kept = texture(area.width, area.height, .rgba8Unorm)
        let p: [Float] = [Float(area.x), Float(area.y), Float(opacity), 0]
        draw(.opacity, .keepFrag, [.frame, .image(noField()), .uniform(p)], .texture(kept, mip: 0), area: nil)
        body()
        draw(.opacity, .mixFrag, [.frame, .texture(kept), .uniform(p)], .frame, area: area)
    }

    private func pathPasses(_ outline: GlassProgramOutline, size: [Int], scale: Double, distances: (zero: Double, one: Double), target: GlassProgramTarget,
                            own: inout [GlassProgramTexture], inner: inout [GlassProgramStep]) -> Bool {
        let plan = MetalGlassFieldPasses(steps: outline.localSteps, width: size[0], height: size[1])
        let first = own.count, pixel = Float(1 / scale), thr = MetalGlassPathSDF.threshold
        own += plan.images.map { image in
            let seeds = image == .seeds || image == .spareSeeds
            return GlassProgramTexture(width: size[0], height: size[1], format: seeds ? .rgba8Unorm : .r32Float)
        }
        var mask: [GlassProgramBinding] = []
        if plan.floods {
            guard let coverage = outline.coverage?(size[0], size[1]), coverage.count == size[0] * size[1] else { return false }
            mask = [.image(pixels(size[0], size[1], .r8Unorm, coverage))]
        }
        func source(_ image: MetalGlassFieldPasses.Image) -> GlassProgramBinding { .texture(first + plan.index(image)) }
        func into(_ image: MetalGlassFieldPasses.Image) -> GlassProgramTarget { .texture(first + plan.index(image), mip: 0) }
        for pass in plan.passes {
            switch pass {
            case let .exact(segments):
                let buffer = [Float(segments.count / 4), pixel, 0, 0] + segments
                inner.append(compute(.sdf, .pathCS, [.storage(GlassProgramBuilder.padded(buffer, (MetalGlassPathSDF.segmentLimit + 1) * 4)), .target],
                                     into(.distance), size))
            case let .edges(target):
                inner.append(compute(.flood, .floodInitCS, [.uniform([thr, 0, 0, 0]), .target] + mask, into(target), size))
            case let .jump(jump, from, to):
                inner.append(compute(.flood, .floodJumpCS, [.uniform([Float(jump), thr, 0, 0]), .target] + mask + [source(from)], into(to), size))
            case let .nearest(from):
                inner.append(compute(.flood, .floodFieldCS, [.uniform([thr, pixel, 0, 0]), .target] + mask + [source(from)], into(.distance), size))
            case let .blur(parameters, from, to):
                inner.append(compute(.sdf, .blurCS, [.uniform(GlassProgramBuilder.padded(parameters, 16)), .target, source(from)], into(to), size))
            case .gradients:
                inner.append(compute(.sdf, .gradientsCS, [.uniform(GlassProgramBuilder.padded([Float(distances.zero), Float(distances.one)], 16)), .target,
                                                          source(.distance), source(.blurred)], target, size))
            }
        }
        return true
    }

    private func bordered(_ source: GlassProgramBinding, size: [Int]) -> GlassProgramStep {
        compute(.sdf, .borderCS, [.uniform([Float](repeating: 0, count: 16)), .target, source], .image, [size[0] + 2, size[1] + 2])
    }

    private func field(_ plan: MetalGlassPlan, rect: [Double], size: [Int], own: [GlassProgramTexture], inner: [GlassProgramStep]) -> GlassProgramField {
        let image = image(GlassProgramTexture(width: size[0] + 2, height: size[1] + 2, format: .rgba16Float), .steps(textures: own, steps: inner))
        let r = plan.rootRect(rect)
        let tw = r[2] / Double(size[0]), th = r[3] / Double(size[1])
        return GlassProgramField(image: image, rect: [Float(r[0] - tw), Float(r[1] - th), Float(r[2] + 2 * tw), Float(r[3] + 2 * th)])
    }

    private func pathField(_ outline: GlassProgramOutline, dark: Bool, plan: MetalGlassPlan) -> GlassProgramField? {
        let scale = plan.scene.scale
        guard let (w, h) = MetalGlassPathSDF.pixelSize(width: outline.rect[2], height: outline.rect[3], scale: scale) else { return nil }
        var own = [GlassProgramTexture(width: w, height: h, format: .rgba16Float)]
        var inner: [GlassProgramStep] = []
        guard pathPasses(outline, size: [w, h], scale: scale, distances: MetalGlassPathSDF.distances(side: min(outline.box[2], outline.box[3]), dark: dark),
                         target: .texture(0, mip: 0), own: &own, inner: &inner) else { return nil }
        inner.append(bordered(.texture(0), size: [w, h]))
        return field(plan, rect: outline.rect, size: [w, h], own: own, inner: inner)
    }

    private func groupField(_ group: [GlassProgramMember], rect: [Double], smoothness: Double, clamp: Double, plan: MetalGlassPlan) -> GlassProgramField? {
        let scale = plan.scene.scale
        let members = group.map { (rect: CGRect(x: $0.rect[0], y: $0.rect[1], width: $0.rect[2], height: $0.rect[3]), shape: CGSize(width: $0.box[2], height: $0.box[3])) }
        guard let union = MetalGlassFieldUnion(members, rect: CGRect(x: rect[0], y: rect[1], width: rect[2], height: rect[3]),
                                               smoothness: smoothness, clamp: clamp, scale: scale) else { return nil }
        let size = [union.width, union.height]
        let own = [GlassProgramTexture](repeating: GlassProgramTexture(width: size[0], height: size[1], format: .rgba16Float), count: 2)
        var inner = [compute(.sdf, .clearCS, [.uniform(GlassProgramBuilder.padded([Float(clamp)], 16)), .target], .texture(0, mip: 0), size)]
        for (i, part) in union.parts.enumerated() {
            var textures: [GlassProgramTexture] = []
            var passes: [GlassProgramStep] = []
            switch group[i] {
            case let .rounded(e, _):
                let values = MetalGlassPathSDF.roundedParameters(e, in: members[i].rect, pixel: Float(1 / scale))
                passes = [compute(.sdf, .roundedCS, [.uniform(GlassProgramBuilder.padded(values, 16)), .target], .image, [part.width, part.height])]
            case let .path(o):
                guard pathPasses(o, size: [part.width, part.height], scale: scale, distances: union.distances, target: .image, own: &textures, inner: &passes) else { return nil }
            }
            let made = image(GlassProgramTexture(width: part.width, height: part.height, format: .rgba16Float), .steps(textures: textures, steps: passes))
            inner.append(compute(.sdf, .unionCS, [.uniform(GlassProgramBuilder.padded(part.parameters, 16)), .target, .texture(part.from), .image(made)],
                                 .texture(part.into, mip: 0), size))
        }
        inner.append(bordered(.texture(union.result), size: size))
        return field(plan, rect: rect, size: size, own: own, inner: inner)
    }

    @discardableResult
    public func glass(_ g: GlassProgramGlass, beforeRim: ((GlassProgramBuilder) -> Bool)? = nil) -> Bool {
        let plan = g.plan
        let scene = plan.root
        let scale = scene.scale, gamma = scene.renderOptions.targetGamma
        func extra() -> Bool {
            for press in g.press {
                if let highlight = press.highlight {
                    vibrant(highlight, canvas: CGSize(width: scene.canvas[0], height: scene.canvas[1]), scale: scale, gamma: gamma)
                }
                let map: (CGPoint) -> CGPoint = { CGPoint(x: press.frame.minX + $0.x * CGFloat(press.state.scale), y: press.frame.minY + $0.y * CGFloat(press.state.scale)) }
                for v in MetalGlassVibrant.glows(press.state, shape: press.frame, map: map, scale: press.state.scale, radius: press.radius, dark: press.dark) {
                    vibrant(v, canvas: CGSize(width: scene.canvas[0], height: scene.canvas[1]), scale: scale, gamma: gamma)
                }
            }
            return beforeRim?(self) ?? true
        }
        guard scene.renderOptions.drawGlass, !scene.elements.isEmpty else { return extra() }
        guard let area = cropped(plan) else { return extra() }
        var analytic = false
        if case .analytic = g.shape { analytic = true }
        if let o = g.opacity, o < 1, g.content == nil, analytic {
            return group(g, area: area, opacity: o, extra: extra)
        }
        let source = pyramid(plan)
        let u = uniforms(plan)
        let sdf: GlassProgramField?
        switch g.shape {
        case .analytic: sdf = nil
        case let .path(o, dark):
            sdf = pathField(o, dark: dark, plan: plan)
            if sdf == nil { return fail() }
        case let .group(members, rect, smoothness, clamp):
            sdf = groupField(members, rect: rect, smoothness: smoothness, clamp: clamp, plan: plan)
            if sdf == nil { return fail() }
        }
        mixed(area, opacity: g.opacity) {
            draw(.body, .glassFrag, glassBindings(source, u, [], sdf), .frame, blend: .sourceOver, area: area)
        }
        if let t = scene.tint {
            draw(.overlay, .tintFrag, glassBindings(.frame, u, MetalGlassTintPacker.pack(t, gamma: gamma, offscreen8: true), sdf), .frame, area: area)
        }
        if let f = scene.contentFill {
            draw(.overlay, .tintFrag, glassBindings(.frame, u, MetalGlassTintPacker.pack(f, gamma: gamma), sdf), .frame, area: area)
        }
        if let f = scene.foreground, let content = g.content {
            guard content.rgba.count == content.width * content.height * 4, content.width > 0, content.height > 0 else { return fail() }
            let r = plan.rootRect(content.rect)
            let v = MetalGlassForegroundPacker.pack(f, scale: scale, width: content.width, height: content.height,
                                                    content: CGRect(x: r[0], y: r[1], width: r[2], height: r[3]))
            let picture = pixels(content.width, content.height, .rgba8Unorm, content.rgba)
            draw(.controls, .foregroundFrag, controlBindings(.image(picture), uniforms: u, values: v, params: controlParameters(), field: sdf), .frame,
                 blend: .sourceOver, area: area)
        } else if let f = scene.foreground {
            let v = foregroundValues(f, plan: plan, aspect: g.foregroundAspect)
            mixed(area, opacity: g.opacity) {
                draw(.controls, .foregroundFrag, controlBindings(.frame, uniforms: u, values: v, params: controlParameters(), field: sdf), .frame,
                     blend: .sourceOver, area: area)
            }
        }
        guard extra() else { return fail() }
        if let rim = scene.rimValues() {
            mixed(area, opacity: g.opacity) {
                draw(.overlay, .rimFrag, glassBindings(.frame, u, rim, sdf), .frame, area: area)
            }
        }
        return true
    }

    private func foregroundValues(_ f: MetalGlassForeground, plan: MetalGlassPlan, aspect: Double?) -> [Float] {
        MetalGlassForegroundPacker.pack(f, scale: plan.root.scale, width: plan.rootPixels[0], height: plan.rootPixels[1], aspect: aspect)
            + [Float(frame.originPixels[0]), Float(frame.originPixels[1])]
    }

    private func group(_ g: GlassProgramGlass, area: GlassProgramBox, opacity o: Double, extra: () -> Bool) -> Bool {
        let plan = g.plan
        let scene = plan.root
        let source = pyramid(plan)
        let off = texture(area.width, area.height, .rgba8Unorm)
        let shifted = uniforms(plan, offset: [area.x, area.y])
        draw(.body, .glassFrag, glassBindings(source, shifted, [], nil), .texture(off, mip: 0), area: nil)
        composite(off, area, opacity: o, hardware: false)
        if let f = scene.foreground {
            let v = foregroundValues(f, plan: plan, aspect: g.foregroundAspect)
            draw(.controls, .foregroundFrag, controlBindings(.frame, uniforms: shifted, values: v, params: controlParameters()), .texture(off, mip: 0), area: nil)
            composite(off, area, opacity: o, hardware: true)
        }
        guard extra() else { return fail() }
        if let values = scene.rimValues(opacity: o) {
            draw(.overlay, .rimFrag, glassBindings(.frame, uniforms(plan), values, nil), .frame, area: area)
        }
        return true
    }

    @discardableResult
    public func vibrant(_ v: MetalGlassVibrant, mask: GlassProgramMask? = nil, canvas: CGSize, scale: Double, gamma: Double) -> Bool {
        var v = v
        var aux: GlassProgramBinding?
        var table: [Float] = [0, 0]
        if let mask {
            let w = mask.width, h = mask.height
            guard w > 0, h > 0, w < GlassProgram.maxSide, h < GlassProgram.maxSide, mask.coverage.count == w * h else { return fail() }
            var texels = [UInt8](repeating: 0, count: (w + 2) * (h + 2))
            for row in 0..<h {
                let start = (row + 1) * (w + 2) + 1
                texels.replaceSubrange(start..<start + w, with: mask.coverage[row * w..<(row + 1) * w])
            }
            let tw = mask.rect.width / CGFloat(w), th = mask.rect.height / CGFloat(h)
            v.mask = mask.rect.insetBy(dx: -tw, dy: -th)
            aux = .image(pixels(w + 2, h + 2, .r8Unorm, texels))
        } else if v.mask != nil {
            return fail()
        } else if let k = v.shadowTable {
            let t = MetalGlassGlowTables.shadows[k]
            aux = .image(pixels(t.side, t.side, .r8Unorm, Array(MetalGlassGlowTables.shadowTexels[t.offset..<t.offset + t.side * t.side])))
            table = [Float(t.left), Float(t.top)]
        }
        let values = v.parameters(canvas: canvas, scale: scale, gamma: gamma)
        var reach: CGRect?
        for r in [v.shape?.0, v.mask, v.clip?.0].compactMap({ $0 }) {
            reach = reach.map { $0.intersection(r) } ?? r
        }
        let area: GlassProgramBox
        if let reach {
            guard !reach.isNull, let b = box(reach, scale: scale) else { return true }
            area = b
        } else {
            area = whole
        }
        if v.glow && !v.direct {
            let off = texture(area.width, area.height, .rgba8Unorm)
            let p = controlParameters(values, target: area, table: table)
            draw(.controls, .vibrantFrag, controlBindings(.frame, params: p, aux: aux), .texture(off, mip: 0), area: nil)
            composite(off, area, opacity: 1, hardware: true)
        } else {
            let p = controlParameters(values, table: table)
            draw(.controls, .vibrantFrag, controlBindings(.frame, params: p, aux: aux), .frame, area: area)
        }
        return true
    }
}
