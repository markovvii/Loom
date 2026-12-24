import Foundation

public struct LoomNavShape: Hashable {
    public enum Kind: UInt8 { case circle, box }

    public static let coordinateLimit: Float = 1e6
    public static let sizeLimit: Float = 1e5

    public let kind: Kind
    public let x: Float
    public let z: Float
    public let halfWidth: Float
    public let halfDepth: Float
    public let degrees: Float
    let cosine: Float
    let sine: Float
    let extentX: Float
    let extentZ: Float

    public init?(circleX x: Float, z: Float, radius: Float) {
        guard Self.valid(x, z), radius.isFinite, radius > 0, radius <= Self.sizeLimit else { return nil }
        kind = .circle
        self.x = x
        self.z = z
        halfWidth = radius
        halfDepth = radius
        degrees = 0
        cosine = 1
        sine = 0
        extentX = radius
        extentZ = radius
    }

    public init?(boxX x: Float, z: Float, width: Float, depth: Float, degrees turn: Float = 0) {
        guard Self.valid(x, z), width.isFinite, depth.isFinite, width > 0, depth > 0, width <= 2 * Self.sizeLimit, depth <= 2 * Self.sizeLimit,
              turn.isFinite, abs(turn) <= 1e6 else { return nil }
        var angle = turn.truncatingRemainder(dividingBy: 360)
        if angle < 0 { angle += 360 }
        kind = .box
        self.x = x
        self.z = z
        halfWidth = width * 0.5
        halfDepth = depth * 0.5
        degrees = angle
        switch angle {
        case 0: (cosine, sine) = (1, 0)
        case 90: (cosine, sine) = (0, 1)
        case 180: (cosine, sine) = (-1, 0)
        case 270: (cosine, sine) = (0, -1)
        default:
            let radians = Double(angle) * .pi / 180
            (cosine, sine) = (Float(cos(radians)), Float(sin(radians)))
        }
        extentX = abs(cosine) * halfWidth + abs(sine) * halfDepth
        extentZ = abs(sine) * halfWidth + abs(cosine) * halfDepth
    }

    static func valid(_ x: Float, _ z: Float) -> Bool {
        x.isFinite && z.isFinite && abs(x) <= coordinateLimit && abs(z) <= coordinateLimit
    }

    public static func == (a: LoomNavShape, b: LoomNavShape) -> Bool {
        a.kind == b.kind && a.x == b.x && a.z == b.z && a.halfWidth == b.halfWidth && a.halfDepth == b.halfDepth && a.degrees == b.degrees
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(kind)
        hasher.combine(x)
        hasher.combine(z)
        hasher.combine(halfWidth)
        hasher.combine(halfDepth)
        hasher.combine(degrees)
    }

    @inline(__always)
    public func distance(x px: Float, z pz: Float) -> Float {
        let dx = px - x, dz = pz - z
        if kind == .circle { return (dx * dx + dz * dz).squareRoot() - halfWidth }
        let lx = abs(dx * cosine - dz * sine) - halfWidth
        let lz = abs(dx * sine + dz * cosine) - halfDepth
        let ox = max(lx, 0), oz = max(lz, 0)
        return (ox * ox + oz * oz).squareRoot() + min(max(lx, lz), 0)
    }
}

public struct LoomNavPath: Equatable {
    public var points: [SIMD2<Float>]
    public var reached: Bool
}

struct LoomNavCellRect {
    var i0: Int, j0: Int, i1: Int, j1: Int
    var isEmpty: Bool { i0 > i1 || j0 > j1 }
    var count: Int { isEmpty ? 0 : (i1 - i0 + 1) * (j1 - j0 + 1) }

    func intersection(_ other: LoomNavCellRect) -> LoomNavCellRect {
        LoomNavCellRect(i0: max(i0, other.i0), j0: max(j0, other.j0), i1: min(i1, other.i1), j1: min(j1, other.j1))
    }
}

private extension LoomNavShape {
    func interval(from a: SIMD2<Double>, delta: SIMD2<Double>, radius: Double, opening: Bool) -> Range<Double>? {
        let c = Double(cosine), s = Double(sine)
        let x = a.x - Double(self.x), z = a.y - Double(self.z)
        let px = x * c - z * s, pz = x * s + z * c
        let dx = delta.x * c - delta.y * s, dz = delta.x * s + delta.y * c
        let w = Double(halfWidth), h = Double(halfDepth)

        func disk(_ x: Double, _ z: Double, _ r: Double) -> Range<Double>? {
            let lengthSquared = dx * dx + dz * dz
            let cross = x * dz - z * dx
            let discriminant = r * r * lengthSquared - cross * cross
            guard discriminant > 0 else { return nil }
            let projection = -(x * dx + z * dz), span = discriminant.squareRoot()
            let low = max(0, (projection - span) / lengthSquared)
            let high = min(1, (projection + span) / lengthSquared)
            return low < high ? low..<high : nil
        }

        @inline(__always) func clip(_ part: Range<Double>, _ p: Double, _ d: Double, _ extent: Double) -> Range<Double>? {
            if d == 0 { return (opening ? abs(p) <= extent : abs(p) < extent) ? part : nil }
            let a = (-extent - p) / d, b = (extent - p) / d
            let low = max(part.lowerBound, min(a, b)), high = min(part.upperBound, max(a, b))
            return low < high ? low..<high : nil
        }

        func box(_ width: Double, _ depth: Double) -> Range<Double>? {
            clip(0..<1, px, dx, width).flatMap { clip($0, pz, dz, depth) }
        }

        if kind == .circle {
            let r = opening ? w - radius : w + radius
            return r > 0 ? disk(px, pz, r) : nil
        }
        if opening {
            guard w >= radius, h >= radius else { return nil }
            return box(w - radius, h - radius)
        }
        if radius == 0 { return box(w, h) }
        guard let bounds = box(w + radius, h + radius) else { return nil }
        @inline(__always) func join(_ a: Range<Double>?, _ b: Range<Double>?) -> Range<Double>? {
            guard let a, let b else { return a ?? b }
            return min(a.lowerBound, b.lowerBound)..<max(a.upperBound, b.upperBound)
        }
        let sides = join(box(w + radius, h), box(w, h + radius))
        if sides == bounds { return bounds }
        let near = join(disk(px - w, pz - h, radius), disk(px - w, pz + h, radius))
        let far = join(disk(px + w, pz - h, radius), disk(px + w, pz + h, radius))
        return join(sides, join(near, far))
    }
}

public final class LoomNavGrid {
    public static let bucketSpan = 8
    public static let radiusCells: Float = 4
    static let diagonalStep: Float = 1.4142135
    static let neighbours: [(Int, Int)] = [(1, 0), (-1, 0), (0, 1), (0, -1), (1, 1), (-1, 1), (1, -1), (-1, -1)]

    public let originX: Float
    public let originZ: Float
    public let sizeX: Float
    public let sizeZ: Float
    public let cell: Float
    public let columns: Int
    public let rows: Int
    public let maxRadius: Float
    public let shapeCellBudget: Int
    let cap: Float
    private let sampleWidthX: Float
    private let sampleWidthZ: Float

    public private(set) var blocked: [LoomNavShape] = []
    public private(set) var open: [LoomNavShape] = []
    public private(set) var ignoredShapes = 0
    public private(set) var version = 0
    public private(set) var lastUpdatedCells = 0
    public private(set) var lastExpanded = 0
    public private(set) var work = 0

    public private(set) var clearance: [Float]
    private let bucketColumns: Int
    private let bucketRows: Int
    private var bucketFirst: [Int32]
    private var bucketItems: [Int32] = []
    private var shapeStamps: [UInt32] = []
    private var shapeGeneration: UInt32 = 0
    private var candidates: [Int32] = []

    private struct Visit {
        var cost: Float = 0
        var parent: Int32 = -1
        var opened: UInt32 = 0
        var closed: UInt32 = 0
    }

    private var visits: [Visit] = []
    private var searchGeneration: UInt32 = 0
    private var heap = LoomPathHeap()
    private var components: [Int32] = []
    private var componentVersion = -1
    private var componentRadius: Float = -1
    private var previousRadius: Float = -1
    private var previousComponents: [Int32] = []

    public var cellCount: Int { columns * rows }

    public init?(originX: Float, originZ: Float, sizeX: Float, sizeZ: Float, cell: Float, maxCells: Int = 1 << 20, shapeCellBudget: Int? = nil) {
        guard LoomNavShape.valid(originX, originZ), cell.isFinite, cell >= 0.01, cell <= 100,
              sizeX.isFinite, sizeZ.isFinite, sizeX > 0, sizeZ > 0, sizeX <= LoomNavShape.sizeLimit, sizeZ <= LoomNavShape.sizeLimit, maxCells > 0 else { return nil }
        let columns = max(1, Int((sizeX / cell - 0.5).rounded(.up)))
        let rows = max(1, Int((sizeZ / cell - 0.5).rounded(.up)))
        guard columns <= maxCells, rows <= maxCells, columns * rows <= maxCells else { return nil }
        self.originX = originX
        self.originZ = originZ
        self.sizeX = sizeX
        self.sizeZ = sizeZ
        self.cell = cell
        let halfCell = cell * 0.5
        sampleWidthX = sizeX < halfCell ? sizeX : cell
        sampleWidthZ = sizeZ < halfCell ? sizeZ : cell
        self.columns = columns
        self.rows = rows
        maxRadius = cell * Self.radiusCells
        cap = maxRadius + cell
        self.shapeCellBudget = max(0, shapeCellBudget ?? min(maxCells, .max / 16) * 16)
        clearance = [Float](repeating: maxRadius + cell, count: columns * rows)
        bucketColumns = (columns + Self.bucketSpan - 1) / Self.bucketSpan
        bucketRows = (rows + Self.bucketSpan - 1) / Self.bucketSpan
        bucketFirst = [Int32](repeating: 0, count: bucketColumns * bucketRows + 1)
    }

    @inline(__always)
    func centerX(_ i: Int) -> Float { originX + (Float(i) + 0.5) * sampleWidthX }

    @inline(__always)
    func centerZ(_ j: Int) -> Float { originZ + (Float(j) + 0.5) * sampleWidthZ }

    @inline(__always)
    func center(_ c: Int) -> SIMD2<Float> {
        let j = c / columns
        return SIMD2(centerX(c - j * columns), centerZ(j))
    }

    func column(_ x: Float) -> Int {
        Int(min(max(((x - originX) / cell).rounded(.down), 0), Float(columns - 1)))
    }

    func row(_ z: Float) -> Int {
        Int(min(max(((z - originZ) / cell).rounded(.down), 0), Float(rows - 1)))
    }

    func cellIndex(_ p: SIMD2<Float>) -> Int { row(p.y) * columns + column(p.x) }

    public func clamp(_ p: SIMD2<Float>) -> SIMD2<Float> {
        SIMD2(min(max(p.x, originX), originX + sizeX), min(max(p.y, originZ), originZ + sizeZ))
    }

    func cells(minX: Float, maxX: Float, minZ: Float, maxZ: Float) -> LoomNavCellRect {
        func bounds(_ low: Float, _ high: Float, _ origin: Float, _ sampleWidth: Float, _ count: Int) -> (Int, Int) {
            if sampleWidth < cell {
                let center = origin + 0.5 * sampleWidth
                return low <= center && center <= high ? (0, 0) : (1, -1)
            }
            let first = Int(min(max(((low - origin) / cell - 0.5).rounded(.up), 0), Float(count)))
            let last = Int(min(max(((high - origin) / cell - 0.5).rounded(.down), -1), Float(count - 1)))
            return (first, last)
        }
        let (i0, i1) = bounds(minX, maxX, originX, sampleWidthX, columns)
        let (j0, j1) = bounds(minZ, maxZ, originZ, sampleWidthZ, rows)
        return LoomNavCellRect(i0: i0, j0: j0, i1: i1, j1: j1)
    }

    func cells(_ s: LoomNavShape, pad: Float) -> LoomNavCellRect {
        cells(minX: s.x - s.extentX - pad, maxX: s.x + s.extentX + pad, minZ: s.z - s.extentZ - pad, maxZ: s.z + s.extentZ + pad)
    }

    public func clearance(at p: SIMD2<Float>) -> Float {
        evaluate(clamp(p))
    }

    @discardableResult
    public func update(blocked newBlocked: [LoomNavShape], open newOpen: [LoomNavShape]) -> Int {
        var budget = shapeCellBudget
        var ignored = 0
        func accept(_ shapes: [LoomNavShape], pad: Float) -> [LoomNavShape] {
            var out: [LoomNavShape] = []
            out.reserveCapacity(shapes.count)
            for s in shapes {
                let area = cells(s, pad: pad).count
                if area > budget {
                    ignored += 1
                    continue
                }
                budget -= area
                out.append(s)
            }
            return out
        }
        let nextBlocked = accept(newBlocked, pad: cap)
        let nextOpen = accept(newOpen, pad: 0)
        ignoredShapes = ignored
        lastUpdatedCells = 0
        if version > 0 && nextBlocked == blocked && nextOpen == open { return 0 }
        var dirty: [LoomNavCellRect] = []
        var full = version == 0
        if !full {
            let changedBlocked = Self.changed(blocked, nextBlocked), changedOpen = Self.changed(open, nextOpen)
            if changedBlocked.count + changedOpen.count > 32 {
                full = true
            } else {
                dirty = (changedBlocked.map { cells($0, pad: cap) } + changedOpen.map { cells($0, pad: 0) }).filter { !$0.isEmpty }
                if dirty.reduce(0, { $0 + $1.count }) > cellCount / 2 {
                    full = true
                } else {
                    Self.mergeDirtyRects(&dirty)
                }
            }
        }
        blocked = nextBlocked
        open = nextOpen
        rebuildBuckets()
        if full { dirty = [LoomNavCellRect(i0: 0, j0: 0, i1: columns - 1, j1: rows - 1)] }
        var updated = 0
        for rect in dirty {
            recompute(rect)
            updated += rect.count
        }
        version += 1
        lastUpdatedCells = updated
        return updated
    }

    private static func mergeDirtyRects(_ rects: inout [LoomNavCellRect]) {
        guard rects.count > 1 else { return }
        if rects.count > 2 {
            rects.sort { ($0.j0, $0.i0, $0.j1, $0.i1) < ($1.j0, $1.i0, $1.j1, $1.i1) }
        }
        var count = 0
        for read in rects.indices {
            var next = rects[read]
            var i = 0
            while i < count {
                let prior = rects[i]
                if next.i0 <= prior.i1 && prior.i0 <= next.i1 && next.j0 <= prior.j1 && prior.j0 <= next.j1 {
                    let joined = LoomNavCellRect(i0: min(next.i0, prior.i0), j0: min(next.j0, prior.j0),
                                                 i1: max(next.i1, prior.i1), j1: max(next.j1, prior.j1))
                    let overlap = next.intersection(prior)
                    if joined.count == next.count + prior.count - overlap.count {
                        next = joined
                        count -= 1
                        rects[i] = rects[count]
                        i = 0
                        continue
                    }
                }
                i += 1
            }
            rects[count] = next
            count += 1
        }
        rects.removeLast(rects.count - count)
    }

    static func changed(_ old: [LoomNavShape], _ new: [LoomNavShape]) -> [LoomNavShape] {
        var counts: [LoomNavShape: Int] = [:]
        let common = min(old.count, new.count)
        for i in 0..<common where old[i] != new[i] {
            counts[old[i], default: 0] += 1
            counts[new[i], default: 0] -= 1
        }
        for s in old.dropFirst(common) { counts[s, default: 0] += 1 }
        for s in new.dropFirst(common) { counts[s, default: 0] -= 1 }
        return counts.compactMap { $0.value == 0 ? nil : $0.key }
    }

    private func rebuildBuckets() {
        let span = Self.bucketSpan
        let bucketCount = bucketColumns * bucketRows
        let total = blocked.count + open.count
        var ranges: [LoomNavCellRect] = []
        ranges.reserveCapacity(total)
        for i in 0..<bucketFirst.count { bucketFirst[i] = 0 }
        for k in 0..<total {
            let isBlocked = k < blocked.count
            let r = cells(isBlocked ? blocked[k] : open[k - blocked.count], pad: isBlocked ? cap + cell : cell)
            let range = r.isEmpty ? r : LoomNavCellRect(i0: r.i0 / span, j0: r.j0 / span, i1: r.i1 / span, j1: r.j1 / span)
            ranges.append(range)
            guard !range.isEmpty else { continue }
            for bj in range.j0...range.j1 {
                for bi in range.i0...range.i1 { bucketFirst[bj * bucketColumns + bi + 1] += 1 }
            }
        }
        for b in 0..<bucketCount { bucketFirst[b + 1] += bucketFirst[b] }
        var cursor = Array(bucketFirst.prefix(bucketCount))
        bucketItems = [Int32](repeating: 0, count: Int(bucketFirst[bucketCount]))
        for k in 0..<total {
            let range = ranges[k]
            guard !range.isEmpty else { continue }
            for bj in range.j0...range.j1 {
                for bi in range.i0...range.i1 {
                    let b = bj * bucketColumns + bi
                    bucketItems[Int(cursor[b])] = Int32(k)
                    cursor[b] += 1
                }
            }
        }
        if shapeStamps.count < total {
            shapeStamps = [UInt32](repeating: 0, count: total)
            shapeGeneration = 0
        }
    }

    private func beginCandidates() {
        if shapeGeneration == UInt32.max {
            for i in shapeStamps.indices { shapeStamps[i] = 0 }
            shapeGeneration = 0
        }
        shapeGeneration += 1
        candidates.removeAll(keepingCapacity: true)
    }

    private func collectCandidates(in rect: LoomNavCellRect) {
        let span = Self.bucketSpan
        for bj in (rect.j0 / span)...(rect.j1 / span) {
            for bi in (rect.i0 / span)...(rect.i1 / span) {
                let b = bj * bucketColumns + bi
                for k in Int(bucketFirst[b])..<Int(bucketFirst[b + 1]) {
                    let item = bucketItems[k]
                    if shapeStamps[Int(item)] != shapeGeneration {
                        shapeStamps[Int(item)] = shapeGeneration
                        candidates.append(item)
                    }
                }
            }
        }
    }

    private func recompute(_ rect: LoomNavCellRect) {
        for j in rect.j0...rect.j1 {
            let base = j * columns
            for i in rect.i0...rect.i1 { clearance[base + i] = cap }
        }
        beginCandidates()
        collectCandidates(in: rect)
        candidates.sort()
        for item in candidates {
            let k = Int(item)
            if k < blocked.count {
                let s = blocked[k]
                let r = cells(s, pad: cap).intersection(rect)
                guard !r.isEmpty else { continue }
                work += r.count
                for j in r.j0...r.j1 {
                    let z = centerZ(j), base = j * columns
                    for i in r.i0...r.i1 {
                        let d = s.distance(x: centerX(i), z: z)
                        if d < clearance[base + i] { clearance[base + i] = d }
                    }
                }
            } else {
                let s = open[k - blocked.count]
                let r = cells(s, pad: 0).intersection(rect)
                guard !r.isEmpty else { continue }
                work += r.count
                for j in r.j0...r.j1 {
                    let z = centerZ(j), base = j * columns
                    for i in r.i0...r.i1 {
                        let depth = -s.distance(x: centerX(i), z: z)
                        if depth >= 0 && depth > clearance[base + i] { clearance[base + i] = depth }
                    }
                }
            }
        }
    }

    @inline(__always)
    private func bucket(_ i: Int, _ j: Int) -> Int { (j / Self.bucketSpan) * bucketColumns + i / Self.bucketSpan }

    func evaluate(_ p: SIMD2<Float>) -> Float {
        work += 1
        let b = bucket(column(p.x), row(p.y))
        var value = cap
        for k in Int(bucketFirst[b])..<Int(bucketFirst[b + 1]) {
            let item = Int(bucketItems[k])
            if item < blocked.count {
                let s = blocked[item]
                if abs(p.x - s.x) > s.extentX + cap || abs(p.y - s.z) > s.extentZ + cap { continue }
                let d = s.distance(x: p.x, z: p.y)
                if d < value { value = d }
            } else {
                let s = open[item - blocked.count]
                if abs(p.x - s.x) > s.extentX || abs(p.y - s.z) > s.extentZ { continue }
                let depth = -s.distance(x: p.x, z: p.y)
                if depth >= 0 && depth > value { value = depth }
            }
        }
        return value
    }

    func segmentClear(_ a: SIMD2<Float>, _ b: SIMD2<Float>, _ r: Float, _ fa: Float, _ fb: Float, limit: Int = .max) -> Bool {
        if fa < r || fb < r { return false }
        if a == b || blocked.isEmpty { return true }
        let forward = a.x != b.x ? a.x < b.x : a.y < b.y
        let (first, last) = forward ? (a, b) : (b, a)
        let start = SIMD2<Double>(first), delta = SIMD2<Double>(last) - start
        let margin = Double(min(fa, fb)) - Double(r)
        if 4 * margin * margin >= (delta * delta).sum() { return true }
        let span = Double(cell) * Double(Self.bucketSpan)
        let count = max(1, Int((max(abs(delta.x), abs(delta.y)) / span).rounded(.up)))
        guard count <= limit - work else { return false }
        work += count
        let blocked = self.blocked, open = self.open
        let middle = start + delta * 0.5, reach = SIMD2(abs(delta.x), abs(delta.y)) * 0.5 + Double(r)
        var obstacles: [Range<Double>] = [], openings: [Range<Double>] = []
        func crosses(_ item: Int32) -> Bool {
            let k = Int(item)
            let opening = k >= blocked.count
            let shape = opening ? open[k - blocked.count] : blocked[k]
            let gap = SIMD2(abs(Double(shape.x) - middle.x), abs(Double(shape.z) - middle.y)) - reach
            if gap.x > Double(shape.extentX) * 1.001 || gap.y > Double(shape.extentZ) * 1.001 { return true }
            guard let interval = shape.interval(from: start, delta: delta, radius: Double(r), opening: opening) else { return true }
            if opening {
                openings.append(interval)
            } else {
                if open.isEmpty { return false }
                obstacles.append(interval)
            }
            return true
        }
        var i = column(first.x), j = row(first.y)
        let b = bucket(i, j)
        if count == 1, b == bucket(column(last.x), row(last.y)) {
            for k in bucketFirst[b]..<bucketFirst[b + 1] where !crosses(bucketItems[Int(k)]) { return false }
        } else {
            beginCandidates()
            for step in 1...count {
                let p = step == count ? last : SIMD2<Float>(start + delta * (Double(step) / Double(count)))
                let ni = column(p.x), nj = row(p.y)
                collectCandidates(in: LoomNavCellRect(i0: min(i, ni), j0: min(j, nj), i1: max(i, ni), j1: max(j, nj)))
                i = ni
                j = nj
            }
            for item in candidates where !crosses(item) { return false }
        }
        if obstacles.isEmpty { return true }
        obstacles.sort { $0.lowerBound < $1.lowerBound }
        openings.sort { $0.lowerBound < $1.lowerBound }
        var covered = 0.0, next = 0
        for interval in obstacles {
            covered = max(covered, interval.lowerBound)
            while covered < interval.upperBound {
                guard next < openings.count, openings[next].lowerBound <= covered else { return false }
                covered = max(covered, openings[next].upperBound)
                next += 1
            }
        }
        return true
    }

    @inline(__always)
    func edgeClear(_ c: Int, _ n: Int, _ r: Float) -> Bool {
        segmentClear(center(c), center(n), r, clearance[c], clearance[n])
    }

    func radius(_ r: Float) -> Float {
        r.isFinite ? min(max(r, 0), maxRadius) : 0
    }

    func nearestWalkable(_ p: SIMD2<Float>, _ r: Float) -> Int? {
        let ci = column(p.x), cj = row(p.y)
        if clearance[cj * columns + ci] >= r { return cj * columns + ci }
        var best = -1
        var bestDistance = Float.infinity
        func consider(_ c: Int) {
            work += 1
            guard clearance[c] >= r else { return }
            let q = center(c) - p
            let d = q.x * q.x + q.y * q.y
            if d < bestDistance || (d == bestDistance && c < best) {
                best = c
                bestDistance = d
            }
        }
        let rings = max(ci, columns - 1 - ci, cj, rows - 1 - cj)
        var ring = 1
        while ring <= rings {
            if best >= 0, (Float(ring) - 0.5) * cell > bestDistance.squareRoot() { break }
            let j0 = cj - ring, j1 = cj + ring, i0 = ci - ring, i1 = ci + ring
            let span = max(i0, 0)...min(i1, columns - 1)
            if j0 >= 0 {
                for i in span { consider(j0 * columns + i) }
            }
            if i0 >= 0 || i1 < columns {
                for j in max(0, j0 + 1)..<min(rows, j1) {
                    if i0 >= 0 { consider(j * columns + i0) }
                    if i1 < columns { consider(j * columns + i1) }
                }
            }
            if j1 < rows {
                for i in span { consider(j1 * columns + i) }
            }
            ring += 1
        }
        return best >= 0 ? best : nil
    }

    private func startCell(_ p: SIMD2<Float>, _ r: Float) -> Int? {
        let fp = evaluate(p)
        if fp < r { return nearestWalkable(p, r) }
        return visibleCells(p, r, fp).first
    }

    private func visibleCells(_ p: SIMD2<Float>, _ r: Float, _ fp: Float) -> [Int] {
        guard fp >= r else { return [] }
        let ci = column(p.x), cj = row(p.y)
        var found: [(Float, Int)] = []
        for j in max(cj - 1, 0)...min(cj + 1, rows - 1) {
            for i in max(ci - 1, 0)...min(ci + 1, columns - 1) {
                let c = j * columns + i
                guard clearance[c] >= r else { continue }
                let q = center(c) - p
                found.append((q.x * q.x + q.y * q.y, c))
            }
        }
        found.sort { $0.0 != $1.0 ? $0.0 < $1.0 : $0.1 < $1.1 }
        return found.compactMap { segmentClear(p, center($0.1), r, fp, clearance[$0.1]) ? $0.1 : nil }
    }

    private func nextSearchGeneration() -> UInt32 {
        if visits.count != cellCount || searchGeneration == .max {
            visits = [Visit](repeating: Visit(), count: cellCount)
            searchGeneration = 0
        }
        searchGeneration += 1
        return searchGeneration
    }

    private struct Steps {
        let straight: Float
        let diagonal: Float

        init(_ grid: LoomNavGrid, radius: Float) {
            let far = max(abs(grid.originX), abs(grid.originZ), abs(grid.originX + grid.sizeX), abs(grid.originZ + grid.sizeZ))
            straight = radius + grid.cell * 0.501 + far.ulp * 2
            diagonal = radius + grid.cell * LoomNavGrid.diagonalStep * 0.501 + far.ulp * 2
        }

        @inline(__always)
        func areOpen(_ from: Float, _ to: Float, direction: Int) -> Bool {
            min(from, to) >= (direction < 4 ? straight : diagonal)
        }
    }

    private func search(from start: Int, goals: [Int], aim: Int, slack: Float, target: SIMD2<Float>, radius r: Float, maxExpanded: Int) -> (end: Int, reached: Bool) {
        let stamp = nextSearchGeneration()
        var visits: [Visit] = [], heap = LoomPathHeap()
        swap(&visits, &self.visits)
        swap(&heap, &self.heap)
        defer {
            swap(&visits, &self.visits)
            swap(&heap, &self.heap)
        }
        heap.removeAll()
        let ai = aim % columns, aj = aim / columns
        let cell = self.cell, columns = self.columns, rows = self.rows, clearance = self.clearance
        let steps = Steps(self, radius: r)
        let diagonal = cell * Self.diagonalStep
        func heuristic(_ i: Int, _ j: Int) -> Float {
            let dx = abs(i - ai), dz = abs(j - aj)
            return max(0, cell * (Float(max(dx, dz)) + (Self.diagonalStep - 1) * Float(min(dx, dz))) - slack)
        }
        visits[start].cost = 0
        visits[start].parent = -1
        visits[start].opened = stamp
        heap.push(node: Int32(start), score: heuristic(start % columns, start / columns), cost: 0)
        var best = start
        var bestDistance = Float.infinity
        var bestCost = Float.infinity
        var expanded = 0
        var reached = false
        let neighbours = Self.neighbours
        while !heap.isEmpty {
            let top = heap.pop()
            let c = Int(top.node)
            if visits[c].closed == stamp || top.cost > visits[c].cost { continue }
            if expanded >= maxExpanded { break }
            visits[c].closed = stamp
            expanded += 1
            let j = c / columns, i = c - j * columns
            let q = SIMD2(centerX(i), centerZ(j)) - target
            let d = q.x * q.x + q.y * q.y
            if d < bestDistance || (d == bestDistance && (top.cost < bestCost || (top.cost == bestCost && c < best))) {
                best = c
                bestDistance = d
                bestCost = top.cost
            }
            if goals.contains(c) {
                best = c
                reached = true
                break
            }
            let room = clearance[c]
            for direction in 0..<8 {
                let ni = i + neighbours[direction].0, nj = j + neighbours[direction].1
                guard ni >= 0, ni < columns, nj >= 0, nj < rows else { continue }
                let n = nj * columns + ni
                guard clearance[n] >= r else { continue }
                let known = visits[n]
                if known.closed == stamp { continue }
                let cost = top.cost + (direction < 4 ? cell : diagonal)
                if known.opened == stamp && cost >= known.cost { continue }
                guard steps.areOpen(room, clearance[n], direction: direction) || edgeClear(c, n, r) else { continue }
                visits[n] = Visit(cost: cost, parent: Int32(c), opened: stamp, closed: known.closed)
                heap.push(node: Int32(n), score: cost + heuristic(ni, nj), cost: cost)
            }
        }
        work += expanded
        lastExpanded = expanded
        return (best, reached)
    }

    public func path(from: SIMD2<Float>, to: SIMD2<Float>, radius: Float, maxExpanded: Int = 20_000, smoothingWork: Int = 50_000) -> LoomNavPath? {
        guard from.x.isFinite, from.y.isFinite, to.x.isFinite, to.y.isFinite else { return nil }
        lastExpanded = 0
        let r = self.radius(radius)
        let a = clamp(from), b = clamp(to)
        if segmentClear(a, b, r, evaluate(a), evaluate(b)) { return LoomNavPath(points: a == b ? [a] : [a, b], reached: b == to) }
        guard let start = startCell(a, r) else { return nil }
        let exits = visibleCells(b, r, evaluate(b))
        let goals: [Int]
        let aim: Int
        let slack: Float
        if exits.isEmpty {
            guard let near = nearestWalkable(b, r) else { return nil }
            goals = [near]
            aim = near
            slack = 0
        } else {
            goals = exits
            aim = cellIndex(b)
            slack = cell * Self.diagonalStep
        }
        let (end, reached) = search(from: start, goals: goals, aim: aim, slack: slack, target: b, radius: r, maxExpanded: max(1, maxExpanded))
        var chain: [Int] = []
        var cursor = end
        while cursor >= 0 && chain.count < cellCount {
            chain.append(cursor)
            cursor = cursor == start ? -1 : Int(visits[cursor].parent)
        }
        var points: [SIMD2<Float>] = [a]
        for c in chain.reversed() {
            let p = center(c)
            if p != points[points.count - 1] { points.append(p) }
        }
        let exact = reached && !exits.isEmpty
        if exact && b != points[points.count - 1] { points.append(b) }
        let limit = work + max(0, smoothingWork)
        return LoomNavPath(points: smooth(points, r, limit: limit), reached: exact && b == to)
    }

    func smooth(_ points: [SIMD2<Float>], _ r: Float, limit: Int) -> [SIMD2<Float>] {
        guard points.count > 2 else { return points }
        let values = points.map { evaluate($0) }
        var out: [SIMD2<Float>] = [points[0]]
        var anchor = 0
        while anchor < points.count - 1 {
            var next = anchor + 1
            var j = anchor + 2
            while j < points.count, work < limit, segmentClear(points[anchor], points[j], r, values[anchor], values[j], limit: limit) {
                next = j
                j += 1
            }
            if points[next] != out[out.count - 1] { out.append(points[next]) }
            anchor = next
        }
        return out
    }

    private func ensureComponents(_ r: Float) {
        if componentVersion == version {
            if componentRadius == r { return }
            swap(&components, &previousComponents)
            swap(&componentRadius, &previousRadius)
            if componentRadius == r { return }
        } else {
            previousRadius = -1
        }
        componentVersion = version
        componentRadius = r
        if components.count != cellCount { components = [Int32](repeating: -1, count: cellCount) }
        var components: [Int32] = []
        swap(&components, &self.components)
        defer { swap(&components, &self.components) }
        let clearance = self.clearance, steps = Steps(self, radius: r)
        for c in 0..<cellCount { components[c] = -1 }
        var queue: [Int32] = []
        var label: Int32 = 0
        let neighbours = Self.neighbours
        for seed in 0..<cellCount where components[seed] < 0 && clearance[seed] >= r {
            components[seed] = label
            queue.removeAll(keepingCapacity: true)
            queue.append(Int32(seed))
            var head = 0
            while head < queue.count {
                let c = Int(queue[head])
                head += 1
                let j = c / columns, i = c - j * columns, room = clearance[c]
                for direction in 0..<8 {
                    let ni = i + neighbours[direction].0, nj = j + neighbours[direction].1
                    guard ni >= 0, ni < columns, nj >= 0, nj < rows else { continue }
                    let n = nj * columns + ni
                    guard components[n] < 0, clearance[n] >= r else { continue }
                    guard steps.areOpen(room, clearance[n], direction: direction) || edgeClear(c, n, r) else { continue }
                    components[n] = label
                    queue.append(Int32(n))
                }
            }
            work += queue.count
            label += 1
        }
        work += cellCount
    }

    public func reachable(from: SIMD2<Float>, to: SIMD2<Float>, radius: Float) -> Bool {
        guard from.x.isFinite, from.y.isFinite, to.x.isFinite, to.y.isFinite else { return false }
        let r = self.radius(radius)
        let a = clamp(from), b = clamp(to)
        guard b == to else { return false }
        if segmentClear(a, b, r, evaluate(a), evaluate(b)) { return true }
        guard let start = startCell(a, r) else { return false }
        let exits = visibleCells(b, r, evaluate(b))
        guard !exits.isEmpty else { return false }
        ensureComponents(r)
        return exits.contains { components[$0] == components[start] }
    }

    public func nearestFree(_ point: SIMD2<Float>, radius: Float) -> SIMD2<Float>? {
        guard point.x.isFinite, point.y.isFinite else { return nil }
        let r = self.radius(radius)
        let p = clamp(point)
        if evaluate(p) >= r { return p }
        return nearestWalkable(p, r).map { center($0) }
    }
}
