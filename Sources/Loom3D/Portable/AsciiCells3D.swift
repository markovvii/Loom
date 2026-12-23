import Foundation
import LoomSIMD

private extension AsciiColor {
    static func luma(_ c: F3) -> Float { c.x * 0.2126 + c.y * 0.7152 + c.z * 0.0722 }

    static func fromLab(_ lab: F3) -> F3 {
        var l = lab.x + 0.3963377774 * lab.y + 0.2158037573 * lab.z
        var m = lab.x - 0.1055613458 * lab.y - 0.0638541728 * lab.z
        var s = lab.x - 0.0894841775 * lab.y - 1.2914855480 * lab.z
        l = l * l * l
        m = m * m * m
        s = s * s * s
        return simd_max(.zero, F3(4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s,
                                  -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
                                  -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s))
    }

    static func shifted(_ lab: F3, _ strength: Float) -> F3 {
        guard strength > 0 else { return lab }
        let t = ((lab.x - 0.5) * 2.4).clamped(-1...1)
        let chroma = (lab.y * lab.y + lab.z * lab.z).squareRoot() + abs(t) * strength * 0.025
        var hue = atan2(lab.z, lab.y)
        var delta = (t > 0 ? 1.4835 : 4.6251) - hue
        delta -= 6.2831853 * floor((delta + 3.1415927) / 6.2831853)
        hue += delta * abs(t) * strength * 0.55
        return F3(lab.x, chroma * cos(hue), chroma * sin(hue))
    }

    static func display(_ c: F3) -> F3 {
        func channel(_ v: Float) -> Float { pow(max(v, 0), 1 / 2.2) }
        return F3(channel(c.x), channel(c.y), channel(c.z))
    }
}

extension AsciiInput3D {
    fileprivate var valid: Bool {
        (1...16384).contains(width) && (1...16384).contains(height) &&
            cols > 0 && rows > 0 && cols <= width && rows <= height && cellWidth > 0 && cellHeight > 0 &&
            info.count == width * height && pixels.count == info.count * 4 &&
            (!(config.edges || config.outline > 0) || depth.count == info.count)
    }

    fileprivate func color(_ i: Int) -> F3 {
        let start = i * 4
        return F3(Float(pixels[start]), Float(pixels[start + 1]), Float(pixels[start + 2])) / 255
    }

    func sample(_ uv: SIMD2<Float>) -> F3 {
        let x = min(Float(width - 1), max(0, uv.x * Float(width) - 0.5))
        let y = min(Float(height - 1), max(0, uv.y * Float(height) - 0.5))
        let left = Int(x), right = min(left + 1, width - 1)
        let top = Int(y) * width, bottom = min(top + width, (height - 1) * width)
        let dx = x - Float(left), dy = y - Float(Int(y))
        let a = color(top + left) * (1 - dx) + color(top + right) * dx
        let b = color(bottom + left) * (1 - dx) + color(bottom + right) * dx
        return a * (1 - dy) + b * dy
    }
}

struct AsciiCells3D {
    static let samplesX = 6
    static let samplesY = 8

    private var blur: [SIMD2<Float>] = []
    private var dog: [UInt8] = []
    private var edges: [UInt8] = []

    var bytes: Int { blur.capacity * MemoryLayout<SIMD2<Float>>.stride + dog.capacity + edges.capacity }

    mutating func analyze(_ frame: AsciiInput3D, glyphs: AsciiGlyphSet) -> [AsciiCell3D] {
        guard frame.valid else { return [] }
        if frame.config.edges || frame.config.outline > 0 {
            findEdges(frame)
        } else {
            blur = []
            dog = []
            edges = []
        }
        let pass = AsciiCellPass(frame, glyphs, edges, level: 1)
        var result: [AsciiCell3D] = []
        result.reserveCapacity(frame.cols * frame.rows)
        for y in 0..<frame.rows {
            for x in 0..<frame.cols { result.append(pass.shade(x, y)) }
        }
        return result
    }

    mutating func refine(_ frame: AsciiInput3D, glyphs: AsciiGlyphSet, parent: [AsciiCell3D]) -> [AsciiCell3D] {
        let level = frame.fineLevel
        guard frame.valid, (2...4).contains(level), parent.count == frame.cols * frame.rows,
              edges.isEmpty || edges.count == frame.info.count else { return [] }
        let count = parent.reduce(0) { $0 + ($1.mode == 0.5 ? 1 : 0) }
        guard (1...AsciiGrid3D.maxFineCells).contains(count) else { return [] }
        let pass = AsciiCellPass(frame, glyphs, edges, level: level)
        var result: [AsciiCell3D] = []
        result.reserveCapacity(count * level * level)
        for i in parent.indices where parent[i].mode == 0.5 {
            let x = i % frame.cols * level, y = i / frame.cols * level
            for j in 0..<level {
                for k in 0..<level { result.append(pass.shade(x + k, y + j)) }
            }
        }
        return result
    }

    private mutating func differenceOfGaussians(_ frame: AsciiInput3D) {
        let width = frame.width, height = frame.height
        if blur.count != 5 * width { blur = Array(repeating: .zero, count: 5 * width) }
        if dog.count != frame.info.count { dog = Array(repeating: 0, count: frame.info.count) }
        func line(_ y: Int) -> Int { min(height - 1, max(0, y)) % 5 * width }
        for y in 0..<(height + 2) {
            if y < height {
                let row = y * width, output = line(y)
                var a = AsciiColor.luma(frame.color(row)), b = a, c = a
                var d = AsciiColor.luma(frame.color(row + min(1, width - 1)))
                for x in 0..<width {
                    let e = AsciiColor.luma(frame.color(row + min(x + 2, width - 1)))
                    let narrow = (b + 2 * c + d) / 4
                    let wide = (a + 4 * b + 6 * c + 4 * d + e) / 16
                    blur[output + x] = SIMD2(narrow, wide)
                    (a, b, c, d) = (b, c, d, e)
                }
            }
            guard y >= 2 else { continue }
            let a = line(y - 4), b = line(y - 3), c = line(y - 2), d = line(y - 1), e = line(y)
            for x in 0..<width {
                let narrow = (blur[b + x].x + 2 * blur[c + x].x + blur[d + x].x) / 4
                let side = blur[a + x].y + 4 * blur[b + x].y + 4 * blur[d + x].y + blur[e + x].y
                let wide = (side + 6 * blur[c + x].y) / 16
                dog[(y - 2) * width + x] = narrow - wide > 0.004 ? 1 : 0
            }
        }
    }

    private static func direction(_ x: Float, _ y: Float) -> UInt8 {
        let angle = atan2(y, x)
        return UInt8((angle < 0 ? angle + 3.1415927 : angle) / 0.7853982 + 0.5) & 3
    }

    private func edge(_ frame: AsciiInput3D, _ i: Int, _ left: Int, _ right: Int, _ top: Int, _ bottom: Int) -> UInt8 {
        func pixel(_ p: Int) -> F3 { F3(frame.depth[p], Float(frame.info[p].w) / 255, Float(dog[p])) }
        let a = pixel(i + top + left), b = pixel(i + top), c = pixel(i + top + right)
        let d = pixel(i + left), e = pixel(i + right)
        let f = pixel(i + bottom + left), g = pixel(i + bottom), h = pixel(i + bottom + right)
        let x = (c + 2 * e + h) - (a + 2 * d + f)
        let y = (f + 2 * g + h) - (a + 2 * b + c)
        let center = frame.depth[i]
        let laplacian = abs(4 * center - b.x - g.x - d.x - e.x)
        let farthestNeighbor = max(max(b.x, g.x), max(d.x, e.x))
        let near = max(1e-6, 1 - max(center, farthestNeighbor))
        let strength = x * x + y * y
        if laplacian > 0.6 * near, strength.x > 0 { return 5 + Self.direction(x.x, y.x) }
        if strength.y > 0.55 * 0.55, center < 1 { return 1 + Self.direction(x.y, y.y) }
        let style = frame.info[i].y
        if style != AsciiNodeStyle.water.rawValue, style != AsciiNodeStyle.grass.rawValue, strength.z > 2.25 {
            return 1 + Self.direction(x.z, y.z)
        }
        return 0
    }

    private mutating func findEdges(_ frame: AsciiInput3D) {
        differenceOfGaussians(frame)
        if edges.count != dog.count { edges = Array(repeating: 0, count: dog.count) }
        for y in 0..<frame.height {
            let top = y > 0 ? -frame.width : 0, bottom = y < frame.height - 1 ? frame.width : 0
            for x in 0..<frame.width {
                let i = y * frame.width + x
                edges[i] = edge(frame, i, x > 0 ? -1 : 0, x < frame.width - 1 ? 1 : 0, top, bottom)
            }
        }
    }
}

private struct AsciiCellSamples {
    var sum = F3.zero
    var tint = F4.zero
    var fill: Float = 0
    var depth: Float = 0
    var luma: Float = 0
    var squares: Float = 0
    var sky = 0
    var styles = SIMD8<Int>.zero
    var votes = SIMD4<Int>.zero
    var silhouette = 0

    private subscript(_ style: AsciiNodeStyle) -> Int { styles[Int(style.rawValue)] }

    var detail: Int { self[.heroDetail] + self[.standardDetail] }

    var direction: Int {
        var best = 0
        for i in 1..<4 where votes[i] > votes[best] { best = i }
        return best
    }

    func style(_ count: Int) -> AsciiNodeStyle {
        if sky * 2 <= count, (self[.hero] + self[.heroDetail]) * 4 >= count { return .hero }
        var best = 0, highest = self[.standard] + self[.standardDetail]
        for i in 1..<5 where styles[i] > highest { best = i; highest = styles[i] }
        return AsciiNodeStyle(rawValue: UInt8(best)) ?? .standard
    }
}

private struct AsciiCellPass {
    let frame: AsciiInput3D
    let glyphs: AsciiGlyphSet
    let edges: [UInt8]
    let fine: Bool
    let grid: SIMD2<Float>
    let sx: Int
    let sy: Int
    let columns: [Int]
    let rows: [Int]
    let threshold: Float
    let time: Float
    let background: F3
    let horizon: F3?
    let waterSky: F3
    let waterShade: F3
    let fog: F3
    let fogLab: F3
    let outline: F3?
    let palette: [F3]
    let glowSamples: [F3]

    init(_ frame: AsciiInput3D, _ glyphs: AsciiGlyphSet, _ edges: [UInt8], level: Int) {
        self.frame = frame
        self.glyphs = glyphs
        self.edges = edges
        fine = level > 1
        grid = SIMD2(Float(frame.cols * level), Float(frame.rows * level))
        let config = frame.config
        let full = Float(AsciiCells3D.samplesX * AsciiCells3D.samplesY)
        sx = max(1, AsciiCells3D.samplesX / level)
        sy = max(1, AsciiCells3D.samplesY / level)
        threshold = ceil(config.edgeThreshold * full) / full * Float(sx * sy)
        func coordinates(_ count: Int, _ size: Int, _ samples: Int, _ stride: Int) -> [Int] {
            (0..<(count * samples)).map { i in
                let pos = Float(i / samples) + (Float(i % samples) + 0.5) / Float(samples)
                return min(Int(pos / Float(count) * Float(size)), size - 1) * stride
            }
        }
        columns = coordinates(frame.cols * level, frame.width, sx, 1)
        rows = coordinates(frame.rows * level, frame.height, sy, frame.width)
        time = config.animate && frame.time.isFinite ? frame.time : 0
        let base = Scene3DModel.rgb(config.background ?? frame.background)
        background = AsciiColor.linear(base)
        let sky = config.horizon.map { Scene3DModel.rgb($0) }
        horizon = sky.map { AsciiColor.linear($0) }
        waterSky = AsciiColor.oklab(sky.map { base * 0.4 + $0 * 0.6 } ?? base * 1.4)
        waterShade = AsciiColor.linear(AsciiColor.fromLab(waterSky)) * config.shade * 1.5
        fog = AsciiColor.linear(Scene3DModel.rgb(config.fogColor ?? frame.fogColor))
        fogLab = AsciiColor.fromLinear(fog)
        outline = config.outlineColor.map { AsciiColor.oklab(Scene3DModel.rgb($0)) }
        palette = config.palette.prefix(Ascii3DConfig.maxPalette).map { AsciiColor.oklab(Scene3DModel.rgb($0)) }
        if config.glow > 0, frame.info.contains(where: { $0.y == AsciiNodeStyle.glow.rawValue }) {
            let ratio = Float(frame.cellHeight) / Float(frame.cellWidth)
            glowSamples = (0..<12).map { k in
                let angle = Float(k) * 0.5235988 + (k >= 6 ? 0.26 : 0)
                let radius: Float = k % 2 == 0 ? 1.6 : 3.4
                return F3(cos(angle) * radius * ratio, sin(angle) * radius, k % 2 == 0 ? 1 : 0.6)
            }
        } else {
            glowSamples = []
        }
    }

    private func collect(_ x: Int, _ y: Int) -> AsciiCellSamples {
        var result = AsciiCellSamples()
        for j in 0..<sy {
            let row = rows[y * sy + j]
            for i in 0..<sx {
                let p = row + columns[x * sx + i], info = frame.info[p]
                let index = min(Int(info.z), AsciiNodeSets.capacity - 1)
                let node = index < frame.sets.count ? frame.sets[index] : AsciiNodeSets.defaults
                let tint = index < frame.tints.count ? frame.tints[index] : .zero
                result.tint += F4(tint.x * tint.w, tint.y * tint.w, tint.z * tint.w, tint.w)
                result.fill += node.y
                let code = edges.isEmpty ? 0 : Int(edges[p])
                if code > 4 || (code > 0 && node.z < 0.5) { result.votes[(code - 1) & 3] += 1 }
                if code > 4 { result.silhouette += 1 }
                let color = frame.color(p) * node.x
                result.sum += color
                let luma = AsciiColor.luma(color)
                result.luma += luma
                result.squares += luma * luma
                if info.x == 255 { result.sky += 1 } else { result.depth += Float(info.x) / 255 }
                result.styles[min(Int(info.y), 7)] += 1
            }
        }
        return result
    }

    private func halo(_ cell: SIMD2<Float>) -> F3 {
        guard !glowSamples.isEmpty else { return .zero }
        var intensity: Float = 0, color = F3.zero
        for sample in glowSamples {
            let uv = (cell + 0.5 + SIMD2(sample.x, sample.y)) / grid
            let x = Int(min(Float(frame.width - 1), max(0, uv.x * Float(frame.width))))
            let y = Int(min(Float(frame.height - 1), max(0, uv.y * Float(frame.height))))
            if frame.info[y * frame.width + x].y == AsciiNodeStyle.glow.rawValue {
                intensity += sample.z
                color += frame.sample(uv)
            }
        }
        guard intensity > 0 else { return .zero }
        let rgb = simd_min(color / (intensity / 0.8), F3(repeating: 1))
        return AsciiColor.linear(rgb) * frame.config.glow * smooth(0, 0.5, intensity / 9.6)
    }

    private func smooth(_ lo: Float, _ hi: Float, _ value: Float) -> Float {
        let t = ((value - lo) / (hi - lo)).clamped(0...1)
        return t * t * (3 - 2 * t)
    }

    private func mix(_ a: F3, _ b: F3, _ t: Float) -> F3 { a + (b - a) * t }

    private func slot(_ value: Float, _ count: Int) -> Int {
        value > 0 ? Int(min(value, Float(count - 1))) : 0
    }

    private func hash(_ cell: SIMD2<Float>) -> Float {
        func fract(_ x: Float) -> Float { x - floor(x) }
        let x = fract(cell.x * 0.1031), y = fract(cell.y * 0.1031)
        let d = x * (y + 33.33) + y * (x + 33.33) + x * (x + 33.33)
        return fract(((x + d) + (y + d)) * (x + d))
    }

    private func sky(_ cell: SIMD2<Float>, _ seed: Float, _ ink: inout F3, _ paper: inout F3) -> Int {
        let down = cell.y / max(1, grid.y - 1)
        if let horizon {
            paper = mix(background, horizon, smooth(0, 0.55, down) * 0.85 + 0.15 * down)
        } else {
            paper = background * (0.6 + 0.9 * down)
        }
        guard seed < frame.config.stars, !glyphs.stars.isEmpty else { return 0 }
        let twinkle: Float = frame.config.animate ? 0.65 + 0.35 * sin(time * (1.3 + seed * 3) + seed * 40) : 1
        ink = AsciiColor.fromLinear(F3(0.86, 0.85, 0.80) * twinkle)
        return glyphs.starStart + slot(hash(cell + 17) * Float(glyphs.stars.count), glyphs.stars.count)
    }

    private func water(_ cell: SIMD2<Float>, _ seed: Float, _ level: Float, _ lightness: Float, _ ink: inout F3, _ paper: inout F3) -> Int {
        let wave: Float = frame.config.animate ? sin(time * 1.9 + cell.x * 0.55 + cell.y * 1.35 + seed * 2) : 0
        let fresnel = 0.38 + 0.12 * wave
        ink = mix(ink, F3(max(waterSky.x, ink.x), waterSky.y, waterSky.z), fresnel)
        paper = mix(paper, waterShade, fresnel * 0.6)
        ink.x = min(1, ink.x * (0.88 + 0.18 * wave))
        if frame.config.animate, lightness > 0.32, hash(cell + floor(time * 2.5 + seed * 7)) > 0.975 {
            ink.x = 0.97
            return glyphs.starStart + glyphs.stars.count - 1
        }
        let value = min(1, level + fresnel * 0.25) * Float(glyphs.water.count) + wave * 0.9 + 0.35
        return glyphs.waterStart + slot(value, glyphs.water.count)
    }

    private func grass(_ cell: SIMD2<Float>, _ seed: Float, _ level: Float, _ ink: inout F3) -> Int {
        var sway: Float = 0
        if frame.config.animate {
            sway = sin(time * 1.3 + cell.x * 0.35 + seed * 6.2831)
            let ripple = 0.8 * sin(time * 0.31 + cell.y * 0.13)
            let band = sin(cell.x * 0.09 - time * 1.1 + cell.y * 0.05 + ripple)
            let patch = 0.5 + 0.5 * sin(cell.y * 0.19 - cell.x * 0.03 + time * 0.37)
            let gust = smooth(0.955, 0.995, band) * smooth(0.3, 0.75, patch)
            if gust > 0.4, level > 0.12 {
                ink.x = min(1, ink.x + 0.07 * gust)
                return glyphs.edgeStart + 1
            }
        }
        let value = level * Float(glyphs.grass.count) + 0.3 * sway + (seed - 0.5) * 0.9
        return glyphs.grassStart + slot(value, glyphs.grass.count)
    }

    private func nearestInk(_ ink: F3) -> F3 {
        guard !palette.isEmpty else { return ink }
        var nearest = ink, distance = Float.greatestFiniteMagnitude
        for color in palette {
            let delta = (color - ink) * F3(1, 1.6, 1.6)
            let d = (delta * delta).sum()
            if d < distance { distance = d; nearest = color }
        }
        nearest.x += (ink.x - nearest.x) * 0.35
        return nearest
    }

    func shade(_ x: Int, _ y: Int) -> AsciiCell3D {
        let config = frame.config, cell = SIMD2(Float(x), Float(y))
        let samples = collect(x, y), count = sx * sy, n = Float(count)
        let style = samples.style(count), isSky = samples.sky * 2 > count
        let direction = samples.direction
        let depth = samples.depth / Float(max(1, count - samples.sky))
        let distance = isSky || depth >= 0.999 ? 1e6 : 8 * depth / max(1 - depth, 1e-3)
        let avg = AsciiColor.linear(samples.sum / n), glow = halo(cell)
        let lit = avg * config.exposure
        var lab = AsciiColor.fromLinear(lit + glow * 0.3)
        var paper = lit * config.shade + glow * 0.1
        if let range = config.fog, !isSky {
            let amount = smooth(range.x, range.y, distance)
            lab = mix(lab, fogLab, amount)
            paper = mix(paper, fog * config.shade, amount)
        }
        lab = AsciiColor.shifted(lab, config.hueShift)
        let seed = hash(cell)
        let range = config.asciiAerialRange
        let far = config.aerial > 0 && !isSky ? config.aerial * smooth(range.x, range.y, distance) : 0
        let outlined = config.outline > 0 && !isSky && style != .plain && Float(samples.silhouette) >= threshold
        let mean = samples.luma / n
        let contrast = max(0, samples.squares / n - mean * mean).squareRoot()
        let votes = samples.votes
        let activity = contrast * 2.2 + Float(votes.x + votes.y + votes.z + votes.w) / n
        let calm = config.quiet > 0 && !isSky && !outlined && style == .grass && activity < 0.05 + 0.17 * config.quiet
        var level = ((lab.x - 0.12) / 0.78).clamped(0...1) * (1 - 0.5 * far)
        var ink = F3(min(1, lab.x * 1.12 + 0.1), lab.y * 1.2, lab.z * 1.2)
        if style == .grass {
            let dim = config.groundDim
            level *= 1 - 0.4 * dim
            ink *= F3(1 - 0.45 * dim, 1 - 0.65 * dim, 1 - 0.65 * dim)
            paper *= 1 - 0.5 * dim
        }
        let fill = isSky ? 0 : samples.fill / n
        if fill > 0 { paper = mix(paper, lit * 0.85, fill) }
        if style == .hero {
            let focus = config.focus
            level = min(1, level + 0.2 * focus)
            ink.x = min(1, ink.x + 0.12 * focus)
            ink *= F3(1, 1 + 0.4 * focus, 1 + 0.4 * focus)
            paper *= 1 + 0.8 * focus
        }

        var glyph = slot(level * Float(glyphs.ramp.count), glyphs.ramp.count)
        var mode: Float = 0
        if isSky {
            glyph = sky(cell, seed, &ink, &paper)
        } else {
            switch style {
            case .water:
                glyph = water(cell, seed, level, lab.x, &ink, &paper)
            case .grass:
                glyph = grass(cell, seed, level, &ink)
                if calm {
                    let quiet = config.quiet
                    if glyph != glyphs.edgeStart + 1 {
                        let density = 0.5 - 0.43 * quiet
                        glyph = glyphs.quietStart + (seed < density ? (hash(cell + 5) < 0.6 ? 1 : 2) : 0)
                        ink.x += (AsciiColor.fromLinear(paper).x + 0.16 - ink.x) * (0.45 * quiet)
                    }
                    paper = mix(paper, lit * max(config.shade, 0.1), 0.35 * quiet)
                }
            case .glow:
                glyph = glyphs.ramp.count - 1
                ink = F3(max(0.82, ink.x), ink.y * 1.25, ink.z * 1.25)
                paper = avg * 0.55
            case .plain:
                mode = 1
            default:
                break
            }
            if config.edges, !calm, style != .glow, style != .plain, Float(samples.votes[direction]) >= threshold {
                glyph = glyphs.edgeStart + direction
            }
            if outlined {
                glyph = glyphs.edgeStart + direction
                ink = mix(ink, outline ?? F3(0.97, ink.y * 0.45, ink.z * 0.45), config.outline)
                paper *= 1 - 0.6 * config.outline
            }
            if far > 0 {
                var faded = AsciiColor.fromLinear(paper)
                faded *= F3(1, 1 - 0.75 * far, 1 - 0.75 * far)
                paper = AsciiColor.fromLab(faded)
                ink *= F3(1, 1 - 0.85 * far, 1 - 0.85 * far)
                ink.x += (faded.x + 0.16 - ink.x) * (0.55 * far)
            }
            let tint = samples.tint
            if tint.w > 0 { ink = mix(ink, F3(tint.x, tint.y, tint.z) / tint.w, min(1, tint.w / n)) }
            if fine, samples.silhouette > 0, mode == 0 {
                glyph = glyphs.edgeStart + direction
                ink = F3(max(ink.x, 0.93), ink.y * 0.4, ink.z * 0.4)
            }
        }
        ink = nearestInk(ink)
        if !isSky {
            let base = AsciiColor.fromLinear(paper).x
            if fill > 0.25, base > 0.55, style != .glow {
                ink.x = min(ink.x, base - 0.3)
            } else if !(outlined && outline != nil) {
                ink.x = max(ink.x, base + 0.14)
            }
        }
        if !fine, mode == 0, frame.fineLevel > 1, samples.detail * 2 >= count,
           frame.fineRects.prefix(AsciiGrid3D.maxFineRects).contains(where: { cell.x >= $0.x && cell.x < $0.z && cell.y >= $0.y && cell.y < $0.w }) {
            mode = 0.5
        }
        return AsciiCell3D(ink: AsciiColor.display(AsciiColor.fromLab(ink)), paper: AsciiColor.display(paper), glyph: glyph, mode: mode)
    }
}
