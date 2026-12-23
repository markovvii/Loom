import LoomCore

public typealias SceneGlyph3D = (String, Int, Int, Bool) -> [UInt8]?

public struct Ascii3DConfig: Equatable {
    public static let defaultRamp = " .:-=+*#%@"
    public static let defaultEdges = "|/-\\"
    public static let defaultWater = " .-~=≈"
    public static let defaultGrass = " .,;!|"
    public static let defaultStars = "·+*"
    public static let quietGlyphs = " .,"
    public static let maxRamp = 24
    public static let maxSet = 8
    public static let maxPalette = 16
    public static let cellWidth: ClosedRange<Float> = 4...32
    public static let cellHeight: ClosedRange<Float> = 6...48

    public var cell = SIMD2<Float>(6, 10)
    public var ramp = Ascii3DConfig.defaultRamp
    public var edges = true
    public var edgeGlyphs = Ascii3DConfig.defaultEdges
    public var water = Ascii3DConfig.defaultWater
    public var grass = Ascii3DConfig.defaultGrass
    public var stars: Float = 0
    public var palette: [UInt32] = []
    public var hueShift: Float = 0
    public var fog: SIMD2<Float>? = nil
    public var fogColor: UInt32? = nil
    public var background: UInt32? = nil
    public var horizon: UInt32? = nil
    public var shade: Float = 0.12
    public var exposure: Float = 1
    public var edgeThreshold: Float = 0.15
    public var glow: Float = 1
    public var vignette: Float = 0
    public var animate = true
    public var bold = false
    public var crisp = false
    public var levels = 0
    public var quiet: Float = 0
    public var outline: Float = 0
    public var outlineColor: UInt32? = nil
    public var focus: Float = 0.5
    public var groundDim: Float = 0
    public var aerial: Float = 0
    public var aerialRange: SIMD2<Float>? = nil

    public init() {}

    public init?(_ value: Value?) {
        guard let value else { return nil }
        if case .bool(false) = value { return nil }
        if case .null = value { return nil }
        guard case let .record(r) = value else {
            if value.isTruthy { self.init() } else { return nil }
            return
        }
        if let enabled = r["enabled"], !enabled.isTruthy { return nil }
        self.init()
        if let c = r["cell"] {
            if let list = c.asList, list.count == 2, let w = list[0].asDouble, let h = list[1].asDouble, w.isFinite, h.isFinite {
                cell = SIMD2(Float(w).clamped(Self.cellWidth), Float(h).clamped(Self.cellHeight))
            } else if let s = c.asDouble, s.isFinite {
                cell = SIMD2(Float(s).clamped(Self.cellWidth), (Float(s) * 5 / 3).clamped(Self.cellHeight))
            }
        }
        if let s = r["ramp"]?.asString, !s.isEmpty { ramp = String(s.prefix(Self.maxRamp)) }
        if let e = r["edges"] { edges = e.isTruthy }
        if let s = r["edgeGlyphs"]?.asString, s.count == 4 { edgeGlyphs = s }
        if let s = r["water"]?.asString, !s.isEmpty { water = String(s.prefix(Self.maxSet)) }
        if let s = r["grass"]?.asString, !s.isEmpty { grass = String(s.prefix(Self.maxSet)) }
        stars = Self.number(r["stars"], stars, 0...0.25)
        if let list = r["palette"]?.asList {
            palette = list.prefix(Self.maxPalette).map { Scene3DModel.color($0, 0xFFFF_FFFF) }
        }
        hueShift = Self.number(r["hueShift"], hueShift, 0...1)
        if let f = r["fog"]?.asList, f.count == 2, let near = f[0].asDouble, let far = f[1].asDouble, near.isFinite, far.isFinite {
            let n = Float(near).clamped(0...100_000)
            fog = SIMD2(n, max(n + 0.01, Float(far).clamped(0...100_000)))
        }
        if let c = r["fogColor"] { fogColor = Scene3DModel.color(c, 0xFF00_0000) }
        if let c = r["background"] { background = Scene3DModel.color(c, 0xFF00_0000) }
        if let c = r["horizon"] { horizon = Scene3DModel.color(c, 0xFF00_0000) }
        shade = Self.number(r["shade"], shade, 0...1)
        exposure = Self.number(r["exposure"], exposure, 0.05...8)
        edgeThreshold = Self.number(r["edgeThreshold"], edgeThreshold, 0.02...1)
        glow = Self.number(r["glow"], glow, 0...4)
        vignette = Self.number(r["vignette"], vignette, 0...1)
        if let a = r["animate"] { animate = a.isTruthy }
        if let b = r["bold"] { bold = b.isTruthy }
        if let c = r["crisp"] { crisp = c.isTruthy }
        if let l = r["levels"]?.asDouble, l.isFinite { levels = l < 2 ? 0 : Int(Float(l).clamped(2...64)) }
        quiet = Self.number(r["quiet"], quiet, 0...1)
        (outline, outlineColor) = Self.outline(r["outline"])
        focus = Self.number(r["focus"], focus, 0...1)
        groundDim = Self.number(r["groundDim"], groundDim, 0...1)
        aerial = Self.number(r["aerial"], aerial, 0...1)
        if let f = r["aerialRange"]?.asList, f.count == 2, let near = f[0].asDouble, let far = f[1].asDouble, near.isFinite, far.isFinite {
            let n = Float(near).clamped(0...100_000)
            aerialRange = SIMD2(n, max(n + 0.01, Float(far).clamped(0...100_000)))
        }
    }

    static func outline(_ v: Value?) -> (Float, UInt32?) {
        guard let v else { return (0, nil) }
        if case .bool(let on) = v { return (on ? 1 : 0, nil) }
        if let d = v.asDouble { return (d.isFinite ? Float(d).clamped(0...1) : 0, nil) }
        if v.asString != nil { return (1, Scene3DModel.color(v, 0xFFFF_FFFF)) }
        if let list = v.asList, list.count == 2, list[0].asString != nil {
            let strength = list[1].asDouble.map { $0.isFinite ? Float($0).clamped(0...1) : 1 } ?? 1
            return (strength, Scene3DModel.color(list[0], 0xFFFF_FFFF))
        }
        return (0, nil)
    }

    var asciiAerialRange: SIMD2<Float> { aerialRange ?? fog ?? SIMD2(12, 60) }

    static func number(_ v: Value?, _ fallback: Float, _ range: ClosedRange<Float>) -> Float {
        guard let d = v?.asDouble, d.isFinite else { return fallback }
        return Float(d).clamped(range)
    }
}

struct AsciiGlyphSet: Equatable {
    var ramp: [Character] = []
    var edges: [Character] = []
    var water: [Character] = []
    var grass: [Character] = []
    var stars: [Character] = []
    var quiet: [Character] = Array(Ascii3DConfig.quietGlyphs)

    var all: [Character] { ramp + edges + water + grass + stars + quiet }
    var edgeStart: Int { ramp.count }
    var waterStart: Int { ramp.count + edges.count }
    var grassStart: Int { waterStart + water.count }
    var starStart: Int { grassStart + grass.count }
    var quietStart: Int { starStart + stars.count }
}

extension Ascii3DConfig {
    struct GlyphKey: Equatable {
        var ramp: String
        var edgeGlyphs: String
        var water: String
        var grass: String
        var bold: Bool
    }

    var glyphKey: GlyphKey { GlyphKey(ramp: ramp, edgeGlyphs: edgeGlyphs, water: water, grass: grass, bold: bold) }

    var animatesWithoutNodes: Bool { animate && stars > 0 }
}

extension AsciiGlyphSet {
    init(config: Ascii3DConfig, contains: (Character) -> Bool) {
        func filtered(_ s: String) -> [Character] {
            var out: [Character] = []
            for c in s where contains(c) && !out.contains(c) { out.append(c) }
            return out.isEmpty ? [" "] : out
        }
        self.init()
        ramp = Array(filtered(config.ramp).prefix(Ascii3DConfig.maxRamp))
        edges = config.edgeGlyphs.map { contains($0) ? $0 : " " }
        if edges.count != 4 { edges = Array(Ascii3DConfig.defaultEdges) }
        water = Array(filtered(config.water).prefix(Ascii3DConfig.maxSet))
        grass = Array(filtered(config.grass).prefix(Ascii3DConfig.maxSet))
        stars = Array(filtered(Ascii3DConfig.defaultStars).prefix(4))
    }
}
