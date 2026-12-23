import Foundation
import LoomCore
import LoomGeometry

struct LoomPixelGrid {
    let width: Int
    let height: Int
    let bytesPerRow: Int
    let pixels: [UInt8]

    init(width: Int, height: Int, bytesPerRow: Int, pixels: [UInt8]) {
        (self.width, self.height, self.bytesPerRow, self.pixels) = (width, height, bytesPerRow, pixels)
    }

    func pixel(_ x: Int, _ y: Int) -> SIMD4<Float> {
        let start = max(0, min(height - 1, y)) * bytesPerRow + max(0, min(width - 1, x)) * 4
        return SIMD4(Float(pixels[start]), Float(pixels[start + 1]), Float(pixels[start + 2]), Float(pixels[start + 3])) / 255
    }

    func smooth(_ x: CGFloat, _ y: CGFloat) -> SIMD4<Float> {
        let left = (x - 0.5).rounded(.down), top = (y - 0.5).rounded(.down)
        let fx = Float(LoomPixelTaps.blend(Double(x - 0.5 - left))), fy = Float(LoomPixelTaps.blend(Double(y - 0.5 - top))), column = Int(left), row = Int(top)
        if fx == 0, fy == 0 { return pixel(column, row) }
        let upper = pixel(column, row) * (1 - fx) + pixel(column + 1, row) * fx
        let lower = pixel(column, row + 1) * (1 - fx) + pixel(column + 1, row + 1) * fx
        return upper * (1 - fy) + lower * fy
    }

    func resampled(columns: [LoomPixelTaps], rows: [LoomPixelTaps]) -> LoomPixelGrid {
        let left = columns.map(\.first).min() ?? 0, right = columns.map { $0.first + $0.weights.count }.max() ?? 0, row = columns.count * 4
        var result = [UInt8](repeating: 0, count: row * rows.count), sums = [Double](repeating: 0, count: (right - left) * 4)
        for (y, down) in rows.enumerated() {
            for index in 0 ..< sums.count { sums[index] = 0 }
            for (line, weight) in down.weights.enumerated() {
                let start = (down.first + line) * bytesPerRow + left * 4
                for index in 0 ..< sums.count { sums[index] += Double(pixels[start + index]) * weight }
            }
            for (x, across) in columns.enumerated() {
                var sum = SIMD4<Double>.zero, start = (across.first - left) * 4
                for weight in across.weights {
                    sum += SIMD4(sums[start], sums[start + 1], sums[start + 2], sums[start + 3]) * weight
                    start += 4
                }
                let alpha = max(0, min(255, sum.w.rounded())), target = y * row + x * 4
                for channel in 0 ..< 3 { result[target + channel] = UInt8(max(0, min(alpha, sum[channel].rounded()))) }
                result[target + 3] = UInt8(alpha)
            }
        }
        return LoomPixelGrid(width: columns.count, height: rows.count, bytesPerRow: row, pixels: result)
    }
}

struct LoomPixelTaps {
    private static let blends = [0, 0.0625, 0.125, 0.25, 0.5, 0.75, 0.875, 0.9375, 1]

    let first: Int
    let weights: [Double]

    init(at center: Double, step: Double, count: Int, quality: LoomPictureDrawing.Quality) {
        let center = max(0, min(Double(count), center)), step = min(step, Double(count))
        let reach = quality == .medium ? step / 2 : step * 2
        guard step > 1.0001, quality != .low else {
            let left = (center - 0.5).rounded(.down), blend = Self.blend(center - 0.5 - left), low = Int(left)
            if blend == 0 || low + 1 >= count || low < 0 {
                (first, weights) = (max(0, min(count - 1, low)), [1])
            } else {
                (first, weights) = (low, [1 - blend, blend])
            }
            return
        }
        let from = max(0, center - reach), to = min(Double(count), center + reach), start = min(count - 1, Int(from))
        let pixels = start ..< max(start + 1, Int(to.rounded(.up)))
        let shares = pixels.map { pixel in
            quality == .medium ? min(to, Double(pixel + 1)) - max(from, Double(pixel)) : Self.lanczos((Double(pixel) + 0.5 - center) / step)
        }
        let total = shares.reduce(0, +)
        (first, weights) = (start, shares.map { $0 / total })
    }

    static func blend(_ part: Double) -> Double { blends[Int((max(0, min(1, part)) * 8).rounded())] }

    private static func lanczos(_ distance: Double) -> Double {
        let angle = abs(distance) * .pi
        if angle < 1e-6 { return 1 }
        return angle < 2 * .pi ? sin(angle) / angle * sin(angle / 2) / (angle / 2) : 0
    }
}

struct LoomPixelSampler {
    private let grid: LoomPixelGrid
    private let rect: CGRect
    private let nearest: Bool
    private let place: CGAffineTransform
    private let size: CGSize
    private let origin: CGPoint
    private let corner: (x: Int, y: Int)?

    init?(_ grid: LoomPixelGrid, in rect: CGRect, quality: LoomPictureDrawing.Quality, place: CGAffineTransform, visible: CGRect) {
        guard rect.width > 0, rect.height > 0, grid.width > 0, grid.height > 0 else { return nil }
        (self.rect, self.place, nearest) = (rect, place, quality == .none)
        let across = CGFloat(grid.width) / rect.width, down = CGFloat(grid.height) / rect.height
        let stepX = hypot(place.a, place.c) * across, stepY = hypot(place.b, place.d) * down
        guard stepX.isFinite, stepY.isFinite, across.isFinite, down.isFinite, place.tx.isFinite, place.ty.isFinite else { return nil }
        let isSmaller = max(stepX, stepY) > 1.0001, reduces = isSmaller && !nearest && quality != .low
        if !nearest, !isSmaller, place.b == 0, place.c == 0 {
            let left = (place.a * (visible.minX + 0.5) + place.tx - rect.minX) * across, top = (rect.maxY - place.d * (visible.minY + 0.5) - place.ty) * down
            self.grid = grid.resampled(
                columns: (0 ..< Int(visible.width)).map { LoomPixelTaps(at: Double(left + CGFloat($0) * place.a * across), step: Double(stepX), count: grid.width, quality: quality) },
                rows: (0 ..< Int(visible.height)).map { LoomPixelTaps(at: Double(top - CGFloat($0) * place.d * down), step: Double(stepY), count: grid.height, quality: quality) })
            (size, origin, corner) = (.zero, .zero, (Int(visible.minX), Int(visible.minY)))
            return
        }
        corner = nil
        func side(_ count: Int, _ step: CGFloat) -> Int { reduces && step > 1.0001 ? max(1, Int((CGFloat(count) / step - 0.001).rounded(.up))) : count }
        let width = side(grid.width, stepX), height = side(grid.height, stepY)
        size = CGSize(width: CGFloat(width), height: CGFloat(height))
        guard width < grid.width || height < grid.height else {
            (self.grid, origin) = (grid, .zero)
            return
        }
        func span(_ low: CGFloat, _ high: CGFloat, _ count: Int) -> Range<Int> {
            let limit = CGFloat(count), start = max(0, min(limit - 1, (low * limit).rounded(.down) - 1))
            return Int(start) ..< Int(max(start + 1, min(limit, (high * limit).rounded(.up) + 1)))
        }
        func taps(_ range: Range<Int>, _ count: Int, from length: Int) -> [LoomPixelTaps] {
            let step = Double(length) / Double(count), stride = quality == .medium || count == 1 ? step : Double(length - 1) / Double(count - 1)
            let start = quality == .medium || count == 1 ? step / 2 : 0.5
            return range.map { LoomPixelTaps(at: start + Double($0) * stride, step: step, count: length, quality: quality) }
        }
        let shown = visible.applying(place)
        let columns = span((shown.minX - rect.minX) / rect.width, (shown.maxX - rect.minX) / rect.width, width)
        let rows = span((rect.maxY - shown.maxY) / rect.height, (rect.maxY - shown.minY) / rect.height, height)
        self.grid = grid.resampled(columns: taps(columns, width, from: grid.width), rows: taps(rows, height, from: grid.height))
        origin = CGPoint(x: CGFloat(columns.lowerBound), y: CGFloat(rows.lowerBound))
    }

    func color(x: Int, y: Int) -> SIMD4<Float> {
        if let corner { return grid.pixel(x - corner.x, y - corner.y) }
        let point = CGPoint(x: CGFloat(x) + 0.5, y: CGFloat(y) + 0.5).applying(place)
        let u = (point.x - rect.minX) / rect.width * size.width - origin.x, v = (rect.maxY - point.y) / rect.height * size.height - origin.y
        guard abs(u) < 1e9, abs(v) < 1e9 else { return .zero }
        return nearest ? grid.pixel(Int(u.rounded(.down)), Int(v.rounded(.down))) : grid.smooth(u, v)
    }
}

struct LoomShapeCoverage {
    enum Shape {
        case rect(CGRect)
        case ellipse(CGRect)

        var bounds: CGRect {
            switch self {
            case let .rect(rect), let .ellipse(rect): return rect
            }
        }

        func contains(_ point: CGPoint) -> Bool {
            switch self {
            case let .rect(rect):
                return point.x >= rect.minX && point.x < rect.maxX && point.y >= rect.minY && point.y < rect.maxY
            case let .ellipse(rect):
                let x = (point.x - rect.midX) / (rect.width / 2), y = (point.y - rect.midY) / (rect.height / 2)
                return x * x + y * y <= 1
            }
        }
    }

    private static let grid = 8

    private let shape: Shape
    private let place: CGAffineTransform
    private let frame: CGRect
    private let isUpright: Bool

    init?(_ shape: Shape, transform: CGAffineTransform) {
        let bounds = shape.bounds, determinant = transform.a * transform.d - transform.b * transform.c
        guard bounds.width > 0, bounds.height > 0, determinant != 0, determinant.isFinite else { return nil }
        self.shape = shape
        place = transform.inverted()
        frame = bounds.applying(transform)
        guard LoomRuntimeLimits.isSane(frame) else { return nil }
        if case .rect = shape { isUpright = (transform.b == 0 && transform.c == 0) || (transform.a == 0 && transform.d == 0) } else { isUpright = false }
    }

    func visible(in width: Int, _ height: Int) -> CGRect? {
        let columns = columns(in: width), rows = rows(in: height)
        guard !columns.isEmpty, !rows.isEmpty else { return nil }
        return CGRect(x: CGFloat(columns.lowerBound), y: CGFloat(rows.lowerBound), width: CGFloat(columns.count), height: CGFloat(rows.count))
    }

    func columns(in width: Int) -> Range<Int> { Self.span(frame.minX, frame.maxX, limit: width) }
    func rows(in height: Int) -> Range<Int> { Self.span(frame.minY, frame.maxY, limit: height) }

    private static func span(_ low: CGFloat, _ high: CGFloat, limit: Int) -> Range<Int> {
        let start = max(0, min(CGFloat(limit), low.rounded(.down))), end = max(start, min(CGFloat(limit), high.rounded(.up)))
        return Int(start) ..< Int(end)
    }

    func value(x: Int, y: Int) -> Float {
        let left = CGFloat(x), top = CGFloat(y)
        if isUpright {
            let width = min(left + 1, frame.maxX) - max(left, frame.minX), height = min(top + 1, frame.maxY) - max(top, frame.minY)
            return Float(max(0, width) * max(0, height))
        }
        func holds(_ dx: CGFloat, _ dy: CGFloat) -> Bool { shape.contains(CGPoint(x: left + dx, y: top + dy).applying(place)) }
        if holds(0, 0), holds(1, 0), holds(0, 1), holds(1, 1) { return 1 }
        var hits = 0
        let side = CGFloat(Self.grid)
        for row in 0 ..< Self.grid {
            for column in 0 ..< Self.grid where holds((CGFloat(column) + 0.5) / side, (CGFloat(row) + 0.5) / side) { hits += 1 }
        }
        return Float(hits) / Float(Self.grid * Self.grid)
    }
}

struct LoomLinearRamp {
    private let colors: [SIMD4<Float>]
    private let start: CGPoint
    private let axis: CGPoint
    private let place: CGAffineTransform

    init?(_ colors: [SIMD4<Float>], from start: CGPoint, to end: CGPoint, place: CGAffineTransform) {
        let dx = end.x - start.x, dy = end.y - start.y, length = dx * dx + dy * dy
        guard !colors.isEmpty, length > 0, length.isFinite else { return nil }
        (self.colors, self.start, self.place, axis) = (colors, start, place, CGPoint(x: dx / length, y: dy / length))
    }

    func color(x: Int, y: Int) -> SIMD4<Float> {
        let point = CGPoint(x: CGFloat(x) + 0.5, y: CGFloat(y) + 0.5).applying(place)
        let part = (point.x - start.x) * axis.x + (point.y - start.y) * axis.y
        let position = Float(max(0, min(1, part))) * Float(colors.count - 1), index = min(Int(position), colors.count - 1)
        let next = min(index + 1, colors.count - 1), fraction = position - Float(index)
        return LoomSoftwarePicture.premultiplied(colors[index] * (1 - fraction) + colors[next] * fraction)
    }
}

struct LoomSoftwarePicture {
    private enum Source {
        case color(SIMD4<Float>)
        case ramp(LoomLinearRamp)
        case picture(LoomPixelSampler)

        func color(x: Int, y: Int) -> SIMD4<Float> {
            switch self {
            case let .color(color): return color
            case let .ramp(ramp): return ramp.color(x: x, y: y)
            case let .picture(sampler): return sampler.color(x: x, y: y)
            }
        }
    }

    private struct Cut {
        let area: LoomShapeCoverage
        let sampler: LoomPixelSampler

        func value(x: Int, y: Int) -> Float { area.value(x: x, y: y) * sampler.color(x: x, y: y).w }
    }

    let width: Int
    let height: Int
    let bytesPerRow: Int
    private(set) var pixels: [UInt8]
    private let isOpaque: Bool

    init?(_ drawing: LoomPictureDrawing, grid: (LoomPixelImage) -> LoomPixelGrid?) {
        guard let (width, height) = LoomRuntimeLimits.bitmap(width: CGFloat(drawing.pixelWidth), height: CGFloat(drawing.pixelHeight), scale: 1) else { return nil }
        (self.width, self.height, bytesPerRow, isOpaque) = (width, height, LoomBitmapPlan.rowBytes(width), drawing.isOpaque)
        pixels = [UInt8](repeating: 0, count: bytesPerRow * height)
        if isOpaque { for index in stride(from: 3, to: pixels.count, by: 4) { pixels[index] = 255 } }
        let base = CGAffineTransform(a: drawing.scale, b: 0, c: 0, d: -drawing.scale, tx: 0, ty: CGFloat(height))
        var mask: LoomPictureDrawing.Mask?, cut: Cut?
        for step in drawing.steps {
            if step.mask != mask {
                mask = step.mask
                cut = mask.flatMap { Self.cut($0, base: base, width: width, height: height, grid: grid) }
            }
            if mask == nil || cut != nil { draw(step, transform: step.transform.concatenating(base), cut: cut, grid: grid) }
        }
    }

    static func premultiplied(_ color: SIMD4<Float>) -> SIMD4<Float> {
        SIMD4(color.x * color.w, color.y * color.w, color.z * color.w, color.w)
    }

    private static func parts(_ color: LoomColor?) -> SIMD4<Float> {
        guard let parts = color?.components, let first = parts.first, let alpha = parts.last, parts.count > 1 else { return SIMD4(0, 0, 0, 1) }
        return parts.count == 4 ? SIMD4(Float(parts[2]), Float(parts[1]), Float(first), Float(alpha)) : SIMD4(Float(first), Float(first), Float(first), Float(alpha))
    }

    private static func cut(_ mask: LoomPictureDrawing.Mask, base: CGAffineTransform, width: Int, height: Int, grid: (LoomPixelImage) -> LoomPixelGrid?) -> Cut? {
        let transform = mask.transform.concatenating(base)
        guard let area = LoomShapeCoverage(.rect(mask.rect), transform: transform), let visible = area.visible(in: width, height), let grid = grid(mask.image),
              let sampler = LoomPixelSampler(grid, in: mask.rect, quality: mask.quality, place: transform.inverted(), visible: visible) else { return nil }
        return Cut(area: area, sampler: sampler)
    }

    private mutating func draw(_ step: LoomPictureDrawing.Step, transform: CGAffineTransform, cut: Cut?, grid: (LoomPixelImage) -> LoomPixelGrid?) {
        let shape: LoomShapeCoverage.Shape?, source: Source?
        switch step.content {
        case let .clear(rect):
            (shape, source) = (.rect(rect), nil)
        case let .fill(color, rect):
            (shape, source) = (.rect(rect), .color(Self.premultiplied(Self.parts(color))))
        case let .ellipse(color, rect):
            (shape, source) = (.ellipse(rect), .color(Self.premultiplied(Self.parts(color))))
        case let .image(image, rect, quality):
            guard let visible = LoomShapeCoverage(.rect(rect), transform: transform)?.visible(in: width, height), let grid = grid(image),
                  let sampler = LoomPixelSampler(grid, in: rect, quality: quality, place: transform.inverted(), visible: visible) else { return }
            (shape, source) = (.rect(rect), .picture(sampler))
        case let .gradient(colors, start, end):
            guard transform.a * transform.d - transform.b * transform.c != 0,
                  let ramp = LoomLinearRamp(colors.map(Self.parts), from: start, to: end, place: transform.inverted()) else { return }
            (shape, source) = (nil, .ramp(ramp))
        }
        let area = shape.flatMap { LoomShapeCoverage($0, transform: transform) }
        guard shape == nil || area != nil else { return }
        let columns = area?.columns(in: width) ?? 0 ..< width, opacity = Float(max(0, min(1, step.opacity)))
        for y in area?.rows(in: height) ?? 0 ..< height {
            for x in columns {
                let coverage = (area?.value(x: x, y: y) ?? 1) * (cut?.value(x: x, y: y) ?? 1)
                if coverage > 0 { blend(source.map { $0.color(x: x, y: y) * opacity }, step.blend, coverage: coverage, x: x, y: y) }
            }
        }
    }

    private mutating func blend(_ source: SIMD4<Float>?, _ mode: LoomPictureDrawing.Blend, coverage: Float, x: Int, y: Int) {
        let start = y * bytesPerRow + x * 4
        let under = SIMD4(Float(pixels[start]), Float(pixels[start + 1]), Float(pixels[start + 2]), Float(pixels[start + 3])) / 255
        var result = SIMD4<Float>.zero
        if let source {
            switch mode {
            case .normal: result = source + under * (1 - source.w)
            case .copy: result = source
            case .softLight: result = Self.softLight(source, over: under)
            case .sourceIn: result = source * under.w
            case .destinationIn: result = under * source.w
            }
        }
        let mixed = (coverage < 1 ? under * (1 - coverage) + result * coverage : result) * 255
        for channel in 0 ..< 3 { pixels[start + channel] = UInt8(max(0, min(255, mixed[channel].rounded()))) }
        pixels[start + 3] = isOpaque ? 255 : UInt8(max(0, min(255, mixed.w.rounded())))
    }

    private static func softLight(_ source: SIMD4<Float>, over under: SIMD4<Float>) -> SIMD4<Float> {
        guard source.w > 0, under.w > 0 else { return source + under * (1 - source.w) }
        var result = source * (1 - under.w) + under * (1 - source.w)
        for channel in 0 ..< 3 {
            let top = source[channel] / source.w, below = under[channel] / under.w
            let value = below + (2 * top - 1) * below * (1 - below)
            result[channel] += value * source.w * under.w
        }
        result.w = source.w + under.w * (1 - source.w)
        return result
    }
}
