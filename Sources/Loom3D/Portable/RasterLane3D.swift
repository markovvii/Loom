import LoomSIMD

struct RasterVertex3D {
    static let left: UInt8 = 1, right: UInt8 = 2, below: UInt8 = 4, above: UInt8 = 8, near: UInt8 = 16, far: UInt8 = 32
    static let outside: UInt8 = 63, wide: UInt8 = 64, invalid: UInt8 = 128
    static let guardBand: Float = 8
    static let subpixels: Float = 256

    var clip: F4
    var world: F3
    var normal: F3
    var color: F4
    var uv = SIMD2<Float>(0, 0)
    var screen = SIMD4<Float>(0, 0, 0, 0)
    var code: UInt8 = 0

    @inline(__always)
    init(clip: F4, world: F3, normal: F3, color: F4, uv: SIMD2<Float> = .zero, half: SIMD2<Float>) {
        (self.clip, self.world, self.normal, self.color, self.uv) = (clip, world, normal, color, uv)
        let w = clip.w
        guard (clip * 0).sum() == 0, (world * 0).sum() == 0, (normal * 0).sum() == 0 else {
            code = Self.invalid
            return
        }
        if clip.x < -w { code |= Self.left }
        if clip.x > w { code |= Self.right }
        if clip.y < -w { code |= Self.below }
        if clip.y > w { code |= Self.above }
        if clip.z < 0 { code |= Self.near }
        if clip.z > w { code |= Self.far }
        let reach = w * Self.guardBand
        if abs(clip.x) > reach || abs(clip.y) > reach { code |= Self.wide }
        if code & (Self.near | Self.wide) == 0 { project(half) }
    }

    @inline(__always)
    mutating func project(_ half: SIMD2<Float>) {
        guard clip.w > 0 else {
            code = Self.invalid
            return
        }
        let inverse = 1 / clip.w
        screen = SIMD4(((clip.x * inverse + 1) * half.x * Self.subpixels).rounded() / Self.subpixels,
                       ((1 - clip.y * inverse) * half.y * Self.subpixels).rounded() / Self.subpixels, clip.z * inverse, inverse)
    }

    func mixed(_ other: RasterVertex3D, _ share: Float) -> RasterVertex3D {
        var made = self
        made.clip += (other.clip - clip) * share
        made.world += (other.world - world) * share
        made.normal += (other.normal - normal) * share
        made.color += (other.color - color) * share
        made.uv += (other.uv - uv) * share
        made.code = 0
        return made
    }
}

struct RasterEdge3D {
    enum Side: UInt8 { case left, right, open, closed }

    var side = Side.open
    var start = 0.0
    var slope = 0.0

    init(_ a: SIMD2<Double>, _ b: SIMD2<Double>) {
        let across = a.y - b.y, down = b.x - a.x, offset = b.y * a.x - b.x * a.y
        if across == 0 {
            side = down > 0 ? .closed : .open
            (start, slope) = (offset, down)
        } else {
            side = across > 0 ? .left : .right
            (start, slope) = (-offset / across, -down / across)
        }
    }
}

struct RasterTriangle3D {
    var a: Int32, b: Int32, c: Int32
    var surface: Int32
    var turned: Bool
    var isEven: Bool
    var even: F4
    var minX: Int32, maxX: Int32, minY: Int32, maxY: Int32
    var edges: (RasterEdge3D, RasterEdge3D, RasterEdge3D)
    var depth: SIMD3<Float>
    var weight: F3, weightX: F3, weightY: F3
}

struct RasterFrame3D {
    var width = 0
    var height = 0
    var clear = SIMD4<UInt8>(0, 0, 0, 0)
    var light = RasterLight3D()
    var asciiSets: AsciiNodeSets?
    var vertices: [RasterVertex3D] = []
    var triangles: [RasterTriangle3D] = []
    var surfaces: [RasterSurface3D] = []
    var textures: [RasterTexture3D] = []
    var bands: [[UInt32]] = []
    var firstEmission = UInt32.max
    var emissions: [RasterEmission3D] = []
    var half = SIMD2<Float>(0, 0)
    var drawnTriangles = 0
    var polygon: [RasterVertex3D] = []
    var clipped: [RasterVertex3D] = []
}

final class RasterLane3D {
    static let bandHeight = 16
    private static let samplesX = SIMD4<Float>(0.375, 0.875, 0.125, 0.625)
    private static let samplesY = SIMD4<Float>(0.125, 0.375, 0.625, 0.875)

    private var depth: [SIMD4<Float>] = []
    private var owner: [SIMD4<UInt32>] = []
    private var samples: [SIMD4<UInt8>] = []
    private(set) var pixels: [UInt8] = []
    private(set) var ascii = AsciiBuffer3D()

    var bytes: Int { (depth.capacity + owner.capacity) * 16 + samples.capacity * 4 + pixels.capacity + ascii.bytes }

    func resize(width: Int, bands: Int, ascii: Bool) {
        let area = width * Self.bandHeight
        if ascii {
            self.ascii.resize(area: area, bands: bands)
        } else if depth.count != area {
            depth = Array(repeating: .zero, count: area)
            owner = Array(repeating: .zero, count: area)
        }
        if pixels.count != area * bands * 4 { pixels = Array(repeating: 0, count: area * bands * 4) }
    }

    func draw(_ frame: RasterFrame3D, first: Int, step: Int) {
        if frame.asciiSets != nil { return Self.drawAscii(frame, first: first, step: step, &ascii, &pixels) }
        var depth: [SIMD4<Float>] = [], owner: [SIMD4<UInt32>] = [], pixels: [UInt8] = []
        swap(&depth, &self.depth)
        swap(&owner, &self.owner)
        swap(&pixels, &self.pixels)
        var slot = 0
        for band in stride(from: first, to: frame.bands.count, by: step) {
            let top = band * Self.bandHeight, bottom = min(frame.height, top + Self.bandHeight)
            let start = slot * frame.width * Self.bandHeight * 4
            slot += 1
            if frame.bands[band].isEmpty {
                for i in 0..<(bottom - top) * frame.width { Self.put(frame.clear, &pixels, start + i * 4) }
                continue
            }
            for i in depth.indices { depth[i] = SIMD4(repeating: 1) }
            for i in owner.indices { owner[i] = .zero }
            let ids = frame.bands[band]
            var first = ids.endIndex
            if let last = ids.last, last >= frame.firstEmission {
                first = ids.firstIndex { $0 >= frame.firstEmission } ?? first
            }
            for index in ids[..<first] {
                Self.cover(frame.triangles[Int(index)], index &+ 1, top: top, bottom: bottom, width: frame.width, &depth, &owner)
            }
            if first < ids.endIndex {
                Self.blend(frame, ids[first...], top: top, bottom: bottom, depth: depth, owner: owner, samples: &samples, pixels: &pixels, start: start)
            } else {
                Self.shade(frame, top: top, bottom: bottom, owner, &pixels, start)
            }
        }
        swap(&depth, &self.depth)
        swap(&owner, &self.owner)
        swap(&pixels, &self.pixels)
    }

    @inline(__always)
    private static func put(_ color: SIMD4<UInt8>, _ pixels: inout [UInt8], _ at: Int) {
        pixels[at] = color.x
        pixels[at + 1] = color.y
        pixels[at + 2] = color.z
        pixels[at + 3] = color.w
    }

    @inline(__always)
    private static func firstAfter(_ crossing: Double, _ low: Double, _ high: Double) -> Int32 {
        let x = min(max(crossing, low), high), whole = Int32(x)
        return Double(whole) < x ? whole + 1 : whole
    }

    @inline(__always)
    private static func narrow(_ edge: RasterEdge3D, _ y: Double, _ low: Double, _ high: Double, _ from: inout SIMD4<Int32>, _ to: inout SIMD4<Int32>) {
        for s in 0..<4 {
            narrow(edge, Double(samplesX[s]), y + Double(samplesY[s]), low, high, &from[s], &to[s])
        }
    }

    @inline(__always)
    private static func narrow(_ edge: RasterEdge3D, _ x: Double, _ y: Double, _ low: Double, _ high: Double, _ from: inout Int32, _ to: inout Int32) {
        let value = edge.start + edge.slope * y
        switch edge.side {
        case .left: from = max(from, firstAfter(value - x, low, high))
        case .right: to = min(to, firstAfter(value - x, low, high) - 1)
        case .open: if value <= 0 { to = .min }
        case .closed: if value < 0 { to = .min }
        }
    }

    private static func coverCenter(_ t: RasterTriangle3D, _ id: UInt32, top: Int, bottom: Int, width: Int, _ buffer: inout AsciiBuffer3D, _ start: Int) {
        let low = Double(t.minX), high = Double(t.maxX) + 1
        let first = max(top, Int(t.minY)), end = min(bottom, Int(t.maxY) + 1)
        guard first < end else { return }
        for y in first..<end {
            var from = t.minX, to = t.maxX
            let line = Double(y) + 0.5
            narrow(t.edges.0, 0.5, line, low, high, &from, &to)
            narrow(t.edges.1, 0.5, line, low, high, &from, &to)
            narrow(t.edges.2, 0.5, line, low, high, &from, &to)
            guard from <= to else { continue }
            let base = t.depth.x + t.depth.z * (Float(y - Int(t.minY)) + 0.5)
            let row = (y - top) * width
            for x in from...to {
                let i = row + Int(x), z = base + t.depth.y * (Float(x - t.minX) + 0.5)
                if z < buffer.depth[start + i] {
                    buffer.depth[start + i] = max(0, z)
                    buffer.owner[i] = id
                }
            }
        }
    }

    @inline(__always)
    private static func spans(_ t: RasterTriangle3D, top: Int, bottom: Int, _ row: (Int, SIMD4<Int32>, SIMD4<Int32>, SIMD4<Float>) -> Void) {
        let low = Double(t.minX), high = Double(t.maxX) + 1
        let spread = samplesX * t.depth.y + samplesY * t.depth.z
        for y in max(top, Int(t.minY))..<max(max(top, Int(t.minY)), min(bottom, Int(t.maxY) + 1)) {
            var from = SIMD4(repeating: t.minX), to = SIMD4(repeating: t.maxX)
            narrow(t.edges.0, Double(y), low, high, &from, &to)
            narrow(t.edges.1, Double(y), low, high, &from, &to)
            narrow(t.edges.2, Double(y), low, high, &from, &to)
            guard from.min() <= to.max() else { continue }
            row(y, from, to, spread + (t.depth.x + t.depth.z * Float(y - Int(t.minY))))
        }
    }

    private static func cover(_ t: RasterTriangle3D, _ id: UInt32, top: Int, bottom: Int, width: Int, _ depth: inout [SIMD4<Float>], _ owner: inout [SIMD4<UInt32>]) {
        let mark = SIMD4(repeating: id)
        spans(t, top: top, bottom: bottom) { y, from, to, base in
            let first = from.min(), last = to.max()
            let innerFirst = from.max(), innerLast = to.min()
            var across = Float(first - t.minX)
            let row = (y - top) * width
            let solidFrom = innerFirst <= innerLast ? innerFirst : last + 1, solidTo = max(solidFrom, innerLast + 1)
            for x in first..<solidFrom { cut(x) }
            for x in solidFrom..<solidTo {
                let i = row + Int(x), z = base + t.depth.y * across, before = depth[i], closer = z .< before
                depth[i] = before.replacing(with: z, where: closer)
                owner[i] = owner[i].replacing(with: mark, where: closer)
                across += 1
            }
            for x in solidTo..<max(solidTo, last + 1) { cut(x) }

            @inline(__always)
            func cut(_ x: Int32) {
                let i = row + Int(x), z = base + t.depth.y * across, before = depth[i], at = SIMD4(repeating: x)
                let closer = (z .< before) .& (at .>= from) .& (at .<= to)
                depth[i] = before.replacing(with: z, where: closer)
                owner[i] = owner[i].replacing(with: mark, where: closer)
                across += 1
            }
        }
    }

    private static func blend(_ frame: RasterFrame3D, _ ids: ArraySlice<UInt32>, top: Int, bottom: Int, depth: [SIMD4<Float>],
                              owner: [SIMD4<UInt32>], samples: inout [SIMD4<UInt8>], pixels: inout [UInt8], start: Int) {
        let count = (bottom - top) * frame.width
        if samples.count < count * 4 { samples = Array(repeating: .zero, count: count * 4) }
        var brush = Brush(clear: frame.clear)
        for y in top..<bottom {
            let row = (y - top) * frame.width
            for x in 0..<frame.width {
                let i = row + x, face = owner[i]
                var color = brush.color(frame, face.x, x: x, y: y)
                samples[i * 4] = color
                for s in 1..<4 {
                    if face[s] != face[s - 1] { color = brush.color(frame, face[s], x: x, y: y) }
                    samples[i * 4 + s] = color
                }
            }
        }
        for id in ids {
            let t = frame.triangles[Int(id)], paint = RasterSpriteBrush3D(frame, t)
            spans(t, top: top, bottom: bottom) { y, from, to, base in
                let row = (y - top) * frame.width
                let weight = t.weight + t.weightY * Float(y - Int(t.minY))
                for x in from.min()...to.max() {
                    let i = row + Int(x), at = SIMD4(repeating: x)
                    let dx = Float(x - t.minX), z = base + t.depth.y * dx
                    let covered = (at .>= from) .& (at .<= to) .& (z .<= depth[i])
                    guard any(covered) else { continue }
                    let source = paint.color(weight + t.weightX * dx)
                    guard source.w > 0 else { continue }
                    for s in 0..<4 where covered[s] {
                        let j = i * 4 + s
                        samples[j] = paint.blend(source, over: samples[j])
                    }
                }
            }
        }
        if frame.emissions.first?.linear == true {
            for i in stride(from: 0, to: count * 4, by: 4) {
                let pixel = RasterSpriteBrush3D.resolveLinear(samples[i], samples[i + 1], samples[i + 2], samples[i + 3])
                put(pixel, &pixels, start + i)
            }
        } else {
            for i in stride(from: 0, to: count * 4, by: 4) {
                var sum = SIMD4<UInt32>(repeating: 2)
                for s in 0..<4 { sum &+= SIMD4(truncatingIfNeeded: samples[i + s]) }
                put(SIMD4(truncatingIfNeeded: sum &>> 2), &pixels, start + i)
            }
        }
    }

    private struct Brush {
        private var id: UInt32 = 0
        private var paint = SIMD4<UInt8>(0, 0, 0, 0)
        private var isPlain = true
        private var isEven = false
        private var isTurned = false
        private var even = F4.zero
        private var left: Float = 0, top: Float = 0
        private var weight = F4.zero, weightX = F4.zero, weightY = F4.zero
        private var worldA = F4.zero, worldB = F4.zero, worldC = F4.zero
        private var normalA = F4.zero, normalB = F4.zero, normalC = F4.zero
        private var colorA = F4.zero, colorB = F4.zero, colorC = F4.zero
        private var uvA = SIMD2<Float>(0, 0), uvB = SIMD2<Float>(0, 0), uvC = SIMD2<Float>(0, 0)
        private var surface = RasterSurface3D(material: RasterSurface3D.unlit, roughness: 0, metalness: 0)

        init(clear: SIMD4<UInt8>) { paint = clear }

        private mutating func load(_ frame: RasterFrame3D, _ next: UInt32) {
            id = next
            isPlain = true
            guard next > 0 else { return paint = frame.clear }
            let t = frame.triangles[Int(next) - 1]
            (isEven, isTurned, even) = (t.isEven, t.turned, t.even)
            guard !isEven || frame.light.fogs else { return paint = Self.bytes(even) }
            isPlain = false
            (left, top) = (Float(t.minX), Float(t.minY))
            (weight, weightX, weightY) = (F4(t.weight, 0), F4(t.weightX, 0), F4(t.weightY, 0))
            let a = frame.vertices[Int(t.a)], b = frame.vertices[Int(t.b)], c = frame.vertices[Int(t.c)]
            (worldA, worldB, worldC) = (F4(a.world, 0), F4(b.world, 0), F4(c.world, 0))
            guard !isEven else { return }
            (normalA, normalB, normalC) = (F4(a.normal, 0), F4(b.normal, 0), F4(c.normal, 0))
            (colorA, colorB, colorC) = (a.color, b.color, c.color)
            (uvA, uvB, uvC) = (a.uv, b.uv, c.uv)
            surface = frame.surfaces[Int(t.surface)]
        }

        @inline(__always)
        private static func bytes(_ color: F4) -> SIMD4<UInt8> {
            func byte(_ part: Float) -> UInt8 { UInt8((part > 0 ? min(part, 1) : 0) * 255 + 0.5) }
            return SIMD4(byte(color.x), byte(color.y), byte(color.z), 255)
        }

        mutating func color(_ frame: RasterFrame3D, _ next: UInt32, x: Int, y: Int) -> SIMD4<UInt8> {
            if next != id { load(frame, next) }
            return isPlain ? paint : shaded(frame, Float(x) - left, Float(y) - top)
        }

        mutating func fill(_ frame: RasterFrame3D, _ next: UInt32, _ row: Range<Int>, y: Int, _ pixels: inout [UInt8], _ start: Int) {
            if next != id { load(frame, next) }
            if isPlain {
                for x in row { RasterLane3D.put(paint, &pixels, start + x * 4) }
            } else {
                for x in row { RasterLane3D.put(shaded(frame, Float(x) - left, Float(y) - top), &pixels, start + x * 4) }
            }
        }

        @inline(__always)
        private func interpolate(_ x: Float, _ y: Float) -> (F4, F4) {
            var share = weight + weightX * x + weightY * y
            let sum = share.x + share.y + share.z
            share = sum > 0 ? share / sum : F4(repeating: 1 / 3)
            return (share, worldA * share.x + worldB * share.y + worldC * share.z)
        }

        @inline(__always)
        private func shaded(_ frame: RasterFrame3D, _ x: Float, _ y: Float) -> SIMD4<UInt8> {
            let (share, world) = interpolate(x, y)
            if isEven { return Self.bytes(frame.light.fogged(even, at: world)) }
            let normal = normalA * share.x + normalB * share.y + normalC * share.z
            return lit(frame, share, world, normal)
        }

        mutating func asciiColor(_ frame: RasterFrame3D, _ next: UInt32, x: Int, y: Int, info: inout SIMD4<UInt8>) -> SIMD4<UInt8> {
            guard next != 0 else {
                info = AsciiBuffer3D.clear
                return frame.clear
            }
            if next != id { load(frame, next) }
            let (share, world) = interpolate(Float(x) - left, Float(y) - top)
            let normal = normalA * share.x + normalB * share.y + normalC * share.z
            info = AsciiBuffer3D.sample(surface, eye: frame.light.eye, world: world, normal: normal)
            return lit(frame, share, world, normal)
        }

        @inline(__always)
        private func lit(_ frame: RasterFrame3D, _ share: F4, _ world: F4, _ normal: F4) -> SIMD4<UInt8> {
            let tint = colorA * share.x + colorB * share.y + colorC * share.z
            var base = tint
            if surface.texture >= 0 { base *= frame.textures[surface.texture].sample(uvA * share.x + uvB * share.y + uvC * share.z) }
            let lit = frame.light.color(surface, base: base, occlusion: tint.w, world: world, normal: isTurned ? -normal : normal)
            return Self.bytes(frame.light.fogged(lit, at: world))
        }
    }

    private static func drawAscii(_ frame: RasterFrame3D, first: Int, step: Int, _ buffer: inout AsciiBuffer3D, _ pixels: inout [UInt8]) {
        var start = 0
        for band in stride(from: first, to: frame.bands.count, by: step) {
            let top = band * bandHeight, bottom = min(frame.height, top + bandHeight)
            let area = (bottom - top) * frame.width
            for i in 0..<area {
                buffer.depth[start + i] = 1
                buffer.owner[i] = 0
            }
            for index in frame.bands[band] {
                coverCenter(frame.triangles[Int(index)], index &+ 1, top: top, bottom: bottom, width: frame.width, &buffer, start)
            }
            var brush = Brush(clear: frame.clear)
            for y in top..<bottom {
                let row = (y - top) * frame.width
                for x in 0..<frame.width {
                    let i = start + row + x
                    let color = brush.asciiColor(frame, buffer.owner[row + x], x: x, y: y, info: &buffer.info[i])
                    put(color, &pixels, i * 4)
                }
            }
            start += area
        }
    }

    private static func shade(_ frame: RasterFrame3D, top: Int, bottom: Int, _ owner: [SIMD4<UInt32>], _ pixels: inout [UInt8], _ start: Int) {
        var brush = Brush(clear: frame.clear)
        for y in top..<bottom {
            let row = (y - top) * frame.width, line = start + row * 4
            var x = 0
            while x < frame.width {
                let ids = owner[row + x]
                if ids == SIMD4(repeating: ids.x) {
                    let from = x
                    repeat { x += 1 } while x < frame.width && owner[row + x] == ids
                    brush.fill(frame, ids.x, from..<x, y: y, &pixels, line)
                    continue
                }
                var last = brush.color(frame, ids.x, x: x, y: y), sum = SIMD4<UInt32>(truncatingIfNeeded: last) &+ 2
                for s in 1..<4 {
                    if ids[s] != ids[s - 1] { last = brush.color(frame, ids[s], x: x, y: y) }
                    sum &+= SIMD4(truncatingIfNeeded: last)
                }
                put(SIMD4(truncatingIfNeeded: sum &>> 2), &pixels, line + x * 4)
                x += 1
            }
        }
    }
}
