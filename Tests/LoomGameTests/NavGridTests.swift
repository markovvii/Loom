import XCTest
import LoomGame

final class NavGridTests: XCTestCase {
    private struct Random {
        var state: UInt64
        mutating func unit() -> Float {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Float((state >> 33) % 1_000_000) / 1_000_000
        }
        mutating func range(_ low: Float, _ high: Float) -> Float { low + (high - low) * unit() }
    }

    private func box(_ x: Float, _ z: Float, _ w: Float, _ d: Float, _ degrees: Float = 0) -> LoomNavShape {
        LoomNavShape(boxX: x, z: z, width: w, depth: d, degrees: degrees)!
    }

    private func circle(_ x: Float, _ z: Float, _ r: Float) -> LoomNavShape {
        LoomNavShape(circleX: x, z: z, radius: r)!
    }

    private func grid(_ size: Float = 20, cell: Float = 0.5, blocked: [LoomNavShape] = [], open: [LoomNavShape] = []) -> LoomNavGrid {
        let g = LoomNavGrid(originX: -size / 2, originZ: -size / 2, sizeX: size, sizeZ: size, cell: cell)!
        g.update(blocked: blocked, open: open)
        return g
    }

    private func trueClearance(_ p: SIMD2<Float>, blocked: [LoomNavShape], open: [LoomNavShape] = []) -> Float {
        let b = blocked.map { $0.distance(x: p.x, z: p.y) }.min() ?? .infinity
        let o = open.map { -$0.distance(x: p.x, z: p.y) }.max() ?? -.infinity
        return max(b, o)
    }

    private func assertClear(_ points: [SIMD2<Float>], radius: Float, blocked: [LoomNavShape], open: [LoomNavShape] = [], tolerance: Float = 0.04, skipFirst: Bool = false, file: StaticString = #filePath, line: UInt = #line) {
        for k in (skipFirst ? 1 : 0)..<max(0, points.count - 1) {
            let a = points[k], b = points[k + 1]
            for step in 0...64 {
                let p = a + (b - a) * (Float(step) / 64)
                let c = trueClearance(p, blocked: blocked, open: open)
                XCTAssertGreaterThanOrEqual(c, radius - tolerance, "segment \(k) at \(p)", file: file, line: line)
            }
        }
    }

    private func length(_ points: [SIMD2<Float>]) -> Float {
        var total: Float = 0
        for k in 0..<max(0, points.count - 1) {
            let d = points[k + 1] - points[k]
            total += (d.x * d.x + d.y * d.y).squareRoot()
        }
        return total
    }

    func testOpenGridGivesAStraightLine() throws {
        let g = grid()
        let path = try XCTUnwrap(g.path(from: [-8, -7], to: [7, 6], radius: 0.3))
        XCTAssertEqual(path.points, [[-8, -7], [7, 6]])
        XCTAssertTrue(path.reached)
    }

    func testPathGoesAroundAWallThroughItsGapWithClearance() throws {
        let wall = [box(-5.5, 0, 9, 0.4), box(5.5, 0, 9, 0.4)]
        let g = grid(blocked: wall)
        let path = try XCTUnwrap(g.path(from: [-6, -6], to: [6, 6], radius: 0.4))
        XCTAssertTrue(path.reached)
        XCTAssertEqual(path.points.first, [-6, -6])
        XCTAssertEqual(path.points.last, [6, 6])
        XCTAssertLessThanOrEqual(path.points.count, 5)
        assertClear(path.points, radius: 0.4, blocked: wall)
        let crossing = zip(path.points, path.points.dropFirst()).first { $0.y < 0 && $1.y >= 0 || $0.y >= 0 && $1.y < 0 }
        let (a, b) = try XCTUnwrap(crossing)
        let x = a.x + (b.x - a.x) * (0 - a.y) / (b.y - a.y)
        XCTAssertLessThan(abs(x), 0.6)
        XCTAssertLessThan(length(path.points), 18.5)
    }

    func testRadiusDecidesWhetherAGapIsPassable() throws {
        let wall = [box(-5.125, 0, 9.75, 0.4), box(5.375, 0, 9.25, 0.4)]
        let g = grid(blocked: wall)
        let thin = try XCTUnwrap(g.path(from: [0, -6], to: [0, 6], radius: 0.3))
        XCTAssertTrue(thin.reached)
        assertClear(thin.points, radius: 0.3, blocked: wall)
        let wide = try XCTUnwrap(g.path(from: [0, -6], to: [0, 6], radius: 0.6))
        XCTAssertFalse(wide.reached)
        let end = try XCTUnwrap(wide.points.last)
        XCTAssertLessThan(end.y, 0)
        XCTAssertGreaterThan(end.y, -1.5)
        XCTAssertEqual(g.reachable(from: [0, -6], to: [0, 6], radius: 0.3), true)
        XCTAssertEqual(g.reachable(from: [0, -6], to: [0, 6], radius: 0.6), false)
    }

    func testThinObstaclesDoNotLetSmallAgentsTunnel() throws {
        let fence = [box(0, 0, 20, 0.05, 0), box(0, 0, 0.05, 20, 0)]
        let g = grid(blocked: fence)
        for r: Float in [0, 0.05, 0.1] {
            let path = try XCTUnwrap(g.path(from: [-3, -3], to: [3, 3], radius: r))
            XCTAssertFalse(path.reached, "radius \(r)")
            XCTAssertFalse(g.reachable(from: [-3, -3], to: [3, 3], radius: r))
            assertClear(path.points, radius: r, blocked: fence, tolerance: 0.035)
        }
        let post = [circle(0.25, 0.25, 0.02)]
        let around = grid(blocked: post)
        let path = try XCTUnwrap(around.path(from: [-2, -2], to: [2.5, 2.5], radius: 0.3))
        assertClear(path.points, radius: 0.3, blocked: post)
    }

    func testUnreachableTargetEndsAtTheNearestReachablePoint() throws {
        let pen = [box(4, 2, 4.4, 0.4), box(4, 6, 4.4, 0.4), box(2, 4, 0.4, 4.4), box(6, 4, 0.4, 4.4)]
        let g = grid(blocked: pen)
        let path = try XCTUnwrap(g.path(from: [-6, -6], to: [4, 4], radius: 0.3))
        XCTAssertFalse(path.reached)
        let end = try XCTUnwrap(path.points.last)
        XCTAssertGreaterThanOrEqual(trueClearance(end, blocked: pen), 0.3 - 0.001)
        let d = end - SIMD2<Float>(4, 4)
        XCTAssertLessThan((d.x * d.x + d.y * d.y).squareRoot(), 3.2)
        assertClear(path.points, radius: 0.3, blocked: pen)
        XCTAssertFalse(g.reachable(from: [-6, -6], to: [4, 4], radius: 0.3))
        XCTAssertTrue(g.reachable(from: [-6, -6], to: [8, 8], radius: 0.3))
    }

    func testNearestFreeAcrossClippedSearchRings() throws {
        for (columns, rows) in [(1, 257), (9, 127), (127, 9), (33, 33)] {
            let g = try XCTUnwrap(LoomNavGrid(originX: 0, originZ: 0, sizeX: Float(columns), sizeZ: Float(rows), cell: 1))
            let center = SIMD2<Float>(Float(columns), Float(rows)) / 2
            let wall = box(center.x, center.y, Float(columns + 2), Float(rows + 2))
            g.update(blocked: [wall], open: [])
            XCTAssertNil(g.nearestFree(center, radius: 0.25))
            g.update(blocked: [wall], open: [circle(0.5, 0.5, 0.75), circle(Float(columns) - 0.5, Float(rows) - 0.5, 0.75)])
            let first = SIMD2<Float>(0.5, 0.5)
            let last = SIMD2<Float>(Float(columns) - 0.5, Float(rows) - 0.5)
            XCTAssertEqual(g.nearestFree(center, radius: 0.25), first)
            XCTAssertEqual(g.nearestFree(center + SIMD2(0, 1), radius: 0.25), last)
            XCTAssertEqual(g.nearestFree(first, radius: 0.25), first)
        }
    }

    func testBlockedTargetAndBlockedStart() throws {
        let rock = [circle(3, 0, 1.5)]
        let g = grid(blocked: rock)
        let toRock = try XCTUnwrap(g.path(from: [-6, 0], to: [3, 0], radius: 0.3))
        XCTAssertFalse(toRock.reached)
        let end = try XCTUnwrap(toRock.points.last)
        XCTAssertGreaterThanOrEqual(trueClearance(end, blocked: rock), 0.3)
        let gap = end - SIMD2<Float>(3, 0)
        XCTAssertLessThan((gap.x * gap.x + gap.y * gap.y).squareRoot(), 2)
        let fromRock = try XCTUnwrap(g.path(from: [3, 0.2], to: [-6, 0], radius: 0.3))
        XCTAssertTrue(fromRock.reached)
        XCTAssertEqual(fromRock.points.first, [3, 0.2])
        assertClear(fromRock.points, radius: 0.3, blocked: rock, skipFirst: true)
        XCTAssertFalse(g.reachable(from: [-6, 0], to: [3, 0], radius: 0.3))
        let free = try XCTUnwrap(g.nearestFree([3, 0.5], radius: 0.3))
        XCTAssertGreaterThanOrEqual(trueClearance(free, blocked: rock), 0.3)
        XCTAssertEqual(g.nearestFree([-5, -5], radius: 0.3), [-5, -5])
        let walled = grid(blocked: [box(0, 0, 40, 40)])
        XCTAssertNil(walled.path(from: [0, 0], to: [1, 1], radius: 0.3))
        XCTAssertNil(walled.nearestFree([0, 0], radius: 0.3))
    }

    func testOpenShapesCutThroughBlockedOnes() throws {
        let pond = [box(0, 0, 20, 4)]
        let bridge = [box(2, 0, 1.6, 6)]
        let g = grid(blocked: pond, open: bridge)
        let path = try XCTUnwrap(g.path(from: [-6, -5], to: [-6, 5], radius: 0.3))
        XCTAssertTrue(path.reached)
        assertClear(path.points, radius: 0.3, blocked: pond, open: bridge)
        let crossing = zip(path.points, path.points.dropFirst()).first { $0.y < 0 && $1.y >= 0 }
        let (a, b) = try XCTUnwrap(crossing)
        XCTAssertEqual(a.x + (b.x - a.x) * (0 - a.y) / (b.y - a.y), 2, accuracy: 0.5)
        XCTAssertEqual(g.path(from: [-6, -5], to: [-6, 5], radius: 0.9)?.reached, false)
        let noBridge = grid(blocked: pond)
        XCTAssertFalse(try XCTUnwrap(noBridge.path(from: [-6, -5], to: [-6, 5], radius: 0.3)).reached)
    }

    func testTurnedBoxesFollowTheNodeRotation() {
        let turned = box(0, 0, 4, 1, 90)
        XCTAssertEqual(turned.distance(x: 0, z: 1.5), -0.5, accuracy: 1e-5)
        XCTAssertEqual(turned.distance(x: 1.5, z: 0), 1, accuracy: 1e-5)
        let thirty = box(0, 0, 4, 1, 30)
        let along = SIMD2<Float>(Float(cos(Double.pi / 6)), -Float(sin(Double.pi / 6))) * 1.9
        XCTAssertLessThan(thirty.distance(x: along.x, z: along.y), 0)
        XCTAssertGreaterThan(thirty.distance(x: -along.x, z: along.y), 0)
        XCTAssertEqual(box(0, 0, 4, 1, 450), turned)
        XCTAssertNil(LoomNavShape(boxX: 0, z: 0, width: -1, depth: 1))
        XCTAssertNil(LoomNavShape(circleX: .nan, z: 0, radius: 1))
    }

    func testLayoutChangesRebuildOnlyNearbyCellsAndMatchAFreshGrid() throws {
        var random = Random(state: 7)
        var shapes: [LoomNavShape] = []
        for _ in 0..<60 {
            let x = random.range(-28, 28), z = random.range(-28, 28)
            shapes.append(random.unit() < 0.3 ? circle(x, z, random.range(0.2, 1)) : box(x, z, random.range(0.5, 3), random.range(0.5, 3), [0, 90, 180, 270][Int(random.unit() * 4) % 4]))
        }
        let g = grid(60, blocked: shapes)
        XCTAssertEqual(g.lastUpdatedCells, 120 * 120)
        let before = try XCTUnwrap(g.path(from: [-29, -29], to: [29, 29], radius: 0.3))
        var moved = shapes
        moved[10] = box(5, 5, 2, 2)
        moved.append(box(0, 0, 30, 0.5))
        let rebuilt = g.update(blocked: moved, open: [])
        XCTAssertGreaterThan(rebuilt, 0)
        XCTAssertLessThan(rebuilt, 120 * 120 / 3)
        XCTAssertEqual(g.update(blocked: moved, open: []), 0)
        let fresh = grid(60, blocked: moved)
        XCTAssertEqual(g.clearance, fresh.clearance)
        XCTAssertEqual(g.clearance(at: [5, 5]), -1)
        let after = try XCTUnwrap(g.path(from: [-29, -29], to: [29, 29], radius: 0.3))
        XCTAssertEqual(after, fresh.path(from: [-29, -29], to: [29, 29], radius: 0.3))
        XCTAssertNotEqual(after, before)
        assertClear(after.points, radius: 0.3, blocked: moved)
        g.update(blocked: shapes, open: [])
        XCTAssertEqual(g.path(from: [-29, -29], to: [29, 29], radius: 0.3), before)
    }

    func testMovedAndRepeatedShapesMatchFreshGrids() {
        let a = box(-5, 0, 2, 2), b = circle(0, 0, 1), c = box(5, 0, 2, 2, 45)
        let g = grid(blocked: [a, b, b, c], open: [a])
        for shapes in [[c, b, b, a], [c, a, b], [c, a, b, b, a], [c, a], [], [b]] {
            let cuts = Array(shapes.prefix(1))
            g.update(blocked: shapes, open: cuts)
            let fresh = grid(blocked: shapes, open: cuts)
            XCTAssertEqual(g.clearance, fresh.clearance)
            XCTAssertEqual(g.blocked, shapes)
            XCTAssertEqual(g.open, cuts)
        }
    }

    func testCapsBoundTheWork() throws {
        var maze: [LoomNavShape] = []
        for k in 0..<9 {
            let z: Float = k % 2 == 0 ? 1 : -1
            maze.append(box(Float(k * 2 - 8), z, 0.4, 18))
        }
        let g = grid(blocked: maze)
        let full = try XCTUnwrap(g.path(from: [-9.5, -9], to: [9.5, 9], radius: 0.2))
        XCTAssertTrue(full.reached)
        assertClear(full.points, radius: 0.2, blocked: maze)
        let capped = try XCTUnwrap(g.path(from: [-9.5, -9], to: [9.5, 9], radius: 0.2, maxExpanded: 50))
        XCTAssertFalse(capped.reached)
        XCTAssertEqual(g.lastExpanded, 50)
        assertClear(capped.points, radius: 0.2, blocked: maze)
        XCTAssertNil(LoomNavGrid(originX: 0, originZ: 0, sizeX: 300, sizeZ: 300, cell: 1, maxCells: 65_536))
        XCTAssertNotNil(LoomNavGrid(originX: 0, originZ: 0, sizeX: 256, sizeZ: 256, cell: 1, maxCells: 65_536))
        XCTAssertNil(LoomNavGrid(originX: 0, originZ: 0, sizeX: 10, sizeZ: 10, cell: 0))
        let budgeted = LoomNavGrid(originX: 0, originZ: 0, sizeX: 10, sizeZ: 10, cell: 1, shapeCellBudget: 170)!
        budgeted.update(blocked: [box(5, 5, 1, 1), box(5, 5, 10, 10), box(2, 2, 1, 1)], open: [])
        XCTAssertEqual(budgeted.blocked.count, 2)
        XCTAssertEqual(budgeted.ignoredShapes, 1)
        XCTAssertEqual(g.maxRadius, 2)
        XCTAssertEqual(g.path(from: [-9, 9], to: [9, -9], radius: 99), g.path(from: [-9, 9], to: [9, -9], radius: 2))
    }

    func testResultsAreDeterministic() throws {
        var random = Random(state: 3)
        let shapes = (0..<40).map { _ in circle(random.range(-9, 9), random.range(-9, 9), random.range(0.2, 1.2)) }
        let a = grid(blocked: shapes), b = grid(blocked: shapes.reversed())
        for _ in 0..<40 {
            let from = SIMD2<Float>(random.range(-10, 10), random.range(-10, 10)), to = SIMD2<Float>(random.range(-10, 10), random.range(-10, 10))
            let p = a.path(from: from, to: to, radius: 0.25)
            XCTAssertEqual(p, a.path(from: from, to: to, radius: 0.25))
            XCTAssertEqual(p, b.path(from: from, to: to, radius: 0.25))
            if let p { assertClear(p.points, radius: 0.25, blocked: shapes, skipFirst: true) }
            XCTAssertEqual(a.reachable(from: from, to: to, radius: 0.25), b.reachable(from: from, to: to, radius: 0.25))
            if a.reachable(from: from, to: to, radius: 0.25) { XCTAssertEqual(p?.reached, true) }
        }
    }

    func testAlternatingAgentSizesAcrossDoorChanges() {
        let g = grid(blocked: [box(0, -5.5, 2, 9), box(0, 5.5, 2, 9)])
        func crosses(_ radius: Float) -> Bool {
            g.reachable(from: [-5, 0], to: [5, 0], radius: radius)
        }
        XCTAssertTrue(crosses(0.25))
        XCTAssertFalse(crosses(1.25))
        let work = g.work
        XCTAssertTrue(crosses(0.25))
        XCTAssertFalse(crosses(1.25))
        XCTAssertLessThan(g.work - work, g.cellCount)
        g.update(blocked: [], open: [])
        XCTAssertTrue(crosses(1.25))
        XCTAssertTrue(crosses(0.25))
        XCTAssertTrue(crosses(0.75))
        g.update(blocked: [box(0, 0, 2, 20)], open: [])
        XCTAssertFalse(crosses(0.25))
        XCTAssertFalse(crosses(0.75))
        XCTAssertFalse(crosses(1.25))
    }

    func testOverlappingDirtyRegionsAreRebuiltTogether() {
        let g = LoomNavGrid(originX: 0, originZ: 0, sizeX: 128, sizeZ: 128, cell: 1)!
        let shapes = (0..<16).map { i in box(16.5 + Float(i % 4) * 2, 16.5 + Float(i / 4) * 2, 1, 1) }
        let moved = shapes.map { box($0.x + 1, $0.z, 1, 1) }
        g.update(blocked: shapes, open: [])
        let original = g.clearance
        XCTAssertEqual(g.update(blocked: moved, open: []), 306)
        let fresh = LoomNavGrid(originX: 0, originZ: 0, sizeX: 128, sizeZ: 128, cell: 1)!
        fresh.update(blocked: moved, open: [])
        XCTAssertEqual(g.clearance, fresh.clearance)
        XCTAssertEqual(g.update(blocked: shapes, open: []), 306)
        XCTAssertEqual(g.clearance, original)

        let small = LoomNavGrid(originX: 0, originZ: 0, sizeX: 64, sizeZ: 64, cell: 1)!
        small.update(blocked: shapes, open: [])
        XCTAssertEqual(small.update(blocked: moved, open: []), 4096)

        let separated = [box(10.5, 10.5, 1, 1), box(100.5, 100.5, 1, 1)]
        let shifted = separated.map { box($0.x + 1, $0.z, 1, 1) }
        g.update(blocked: separated, open: [])
        XCTAssertEqual(g.update(blocked: shifted, open: []), 264)
        let reference = LoomNavGrid(originX: 0, originZ: 0, sizeX: 128, sizeZ: 128, cell: 1)!
        reference.update(blocked: shifted, open: [])
        XCTAssertEqual(g.clearance, reference.clearance)
    }

    func testDirtyRegionMergingDoesNotAddUnchangedCells() {
        let g = LoomNavGrid(originX: 0, originZ: 0, sizeX: 128, sizeZ: 128, cell: 1)!
        let stationary = Array(repeating: box(0.5, 14.5, 1, 1), count: 32)
        let removed = [box(5.5, 5.5, 10, 10), box(9.5, 9.5, 10, 10)]
        g.update(blocked: [], open: stationary + removed)
        let work = g.work
        XCTAssertEqual(g.update(blocked: [], open: stationary), 242)
        XCTAssertEqual(g.work, work)
        let fresh = LoomNavGrid(originX: 0, originZ: 0, sizeX: 128, sizeZ: 128, cell: 1)!
        fresh.update(blocked: [], open: stationary)
        XCTAssertEqual(g.clearance, fresh.clearance)

        let shapes = (0..<16).map { i in box(8.5 + Float(i % 4) * 30, 8.5 + Float(i / 4) * 30, 1, 1) }
        let displaced = shapes.map { box($0.x + 14, $0.z + 14, 1, 1) }
        g.update(blocked: shapes, open: [])
        XCTAssertEqual(g.update(blocked: displaced, open: []), 3872)
        let reference = LoomNavGrid(originX: 0, originZ: 0, sizeX: 128, sizeZ: 128, cell: 1)!
        reference.update(blocked: displaced, open: [])
        XCTAssertEqual(g.clearance, reference.clearance)
    }

    func testMergedDirtyRegionsMatchMixedClippedUpdates() {
        let g = LoomNavGrid(originX: 0, originZ: 0, sizeX: 32, sizeZ: 32, cell: 1)!
        let oldBlocked = [box(1.5, 4.5, 1, 1), box(4.5, 4.5, 3, 1)]
        let newBlocked = [box(2.5, 4.5, 1, 1), box(5.5, 4.5, 3, 1)]
        let oldOpen = [box(2.5, 4.5, 5, 1)]
        let newOpen = [box(3.5, 4.5, 5, 1)]
        g.update(blocked: oldBlocked, open: oldOpen)
        _ = g.reachable(from: [0.5, 4.5], to: [10.5, 4.5], radius: 0.25)
        g.update(blocked: newBlocked, open: newOpen)
        let fresh = LoomNavGrid(originX: 0, originZ: 0, sizeX: 32, sizeZ: 32, cell: 1)!
        fresh.update(blocked: newBlocked, open: newOpen)
        XCTAssertEqual(g.clearance, fresh.clearance)
        for radius: Float in [0, 0.25, 0.5] {
            XCTAssertEqual(g.reachable(from: [0.5, 4.5], to: [10.5, 4.5], radius: radius),
                           fresh.reachable(from: [0.5, 4.5], to: [10.5, 4.5], radius: radius))
            XCTAssertEqual(g.path(from: [0.5, 4.5], to: [10.5, 4.5], radius: radius),
                           fresh.path(from: [0.5, 4.5], to: [10.5, 4.5], radius: radius))
        }
    }

    func testFarmTimings() {
        var random = Random(state: 11)
        var shapes: [LoomNavShape] = []
        for _ in 0..<60 {
            let x = random.range(-27, 27), z = random.range(-27, 27)
            shapes.append(random.unit() < 0.3 ? circle(x, z, random.range(0.2, 0.8)) : box(x, z, random.range(0.5, 2.5), random.range(0.5, 2.5), [0, 90, 180, 270][Int(random.unit() * 4) % 4]))
        }
        shapes.append(box(-12, 10, 10, 6))
        shapes.append(box(8, -10, 6, 8))
        var pairs: [(SIMD2<Float>, SIMD2<Float>)] = []
        for _ in 0..<200 { pairs.append(([random.range(-29, 29), random.range(-29, 29)], [random.range(-29, 29), random.range(-29, 29)])) }
        func ms(_ block: () -> Void) -> Double {
            let start = DispatchTime.now().uptimeNanoseconds
            block()
            return Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
        }
        func text(_ v: Double) -> String { String(format: "%.3f ms", v) }
        for cell: Float in [1, 0.5] {
            var g = LoomNavGrid(originX: -30, originZ: -30, sizeX: 60, sizeZ: 60, cell: cell)!
            let build = ms {
                g = LoomNavGrid(originX: -30, originZ: -30, sizeX: 60, sizeZ: 60, cell: cell)!
                g.update(blocked: shapes, open: [])
            }
            var moved = shapes
            var updated = 0
            let move = ms {
                for k in 0..<20 {
                    moved[k] = box(moved[k].x + 1, moved[k].z, 1, 1)
                    updated += g.update(blocked: moved, open: [])
                }
            }
            var expanded = 0, worst = 0.0, reached = 0
            let paths = ms {
                for (a, b) in pairs {
                    var result: LoomNavPath?
                    worst = max(worst, ms { result = g.path(from: a, to: b, radius: 0.3) })
                    expanded += g.lastExpanded
                    if result?.reached == true { reached += 1 }
                }
            }
            var reachable = 0
            let firstReach = ms { _ = g.reachable(from: pairs[0].0, to: pairs[0].1, radius: 0.3) }
            let reach = ms {
                for (a, b) in pairs where g.reachable(from: a, to: b, radius: 0.3) { reachable += 1 }
            }
            XCTAssertEqual(reached, reachable)
            print("NavGrid \(g.columns)x\(g.rows) cells, \(shapes.count) shapes: build \(text(build)), move one item \(text(move / 20)) (\(updated / 20) cells), path mean \(text(paths / Double(pairs.count))) worst \(text(worst)) (\(expanded / pairs.count) cells expanded), reachable first \(text(firstReach)) then \(text(reach / Double(pairs.count))) (\(reachable)/\(pairs.count))")
        }
    }

    func testStepsFarFromTheOriginKeepTheirDistance() throws {
        var random = Random(state: 41)
        for origin in [0, 5_000, 900_000] as [Float] {
            var paths = 0
            for _ in 0..<12 {
                let blocked = (0..<14).map { _ in box(origin + random.range(0, 20), origin + random.range(0, 20), random.range(0.5, 5), random.range(0.5, 2), random.range(0, 90)) }
                let g = try XCTUnwrap(LoomNavGrid(originX: origin, originZ: origin, sizeX: 20, sizeZ: 20, cell: 0.5))
                g.update(blocked: blocked, open: [])
                guard let path = g.path(from: SIMD2(origin + 0.5, origin + 0.5), to: SIMD2(origin + 19.5, origin + 19.5), radius: 0.4) else { continue }
                paths += 1
                for (a, b) in zip(path.points.dropFirst(), path.points.dropFirst(2)) {
                    for step in 0...40 {
                        let p = a + (b - a) * (Float(step) / 40)
                        XCTAssertGreaterThan(trueClearance(p, blocked: blocked), 0.4 - 0.001 - 2 * origin.ulp)
                    }
                }
            }
            XCTAssertGreaterThan(paths, 6)
        }
    }

    func testAnOpeningLetsAStepThroughAWallOnlyWhereItIs() {
        let wall = box(0, 0, 1, 20)
        let g = grid(blocked: [wall], open: [box(0, 4, 3, 2)])
        let a = SIMD2<Float>(-3, 4), b = SIMD2<Float>(3, 4)
        XCTAssertEqual(g.path(from: a, to: b, radius: 0.3)?.points, [a, b])
        XCTAssertTrue(g.reachable(from: SIMD2(-3, -8), to: SIMD2(3, -8), radius: 0.3))
        XCTAssertFalse(g.reachable(from: SIMD2(-3, -8), to: SIMD2(3, -8), radius: 1.2))
        g.update(blocked: [wall], open: [])
        XCTAssertFalse(g.reachable(from: a, to: b, radius: 0.3))
    }
}
