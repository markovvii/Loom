@testable import LoomDesktop
import LoomCompiler
import LoomCore
import XCTest

final class ChartMotionTests: XCTestCase {
    private let size = CGSize(width: 400, height: 340)
    private var now = 0.0

    private func open(_ type: String = "line", chart: String = "", bound: Bool = true, names: [String] = ["Joined", "Left"]) throws -> Screen {
        let days = (0..<11).map { "\(1_704_067_200 + $0 * 86_400).0" }.joined(separator: ", ")
        let series = names.enumerated().map { i, name in
            let values = (0..<11).map { "\((i == 0 ? 100 : 10) * ($0 + 1)).0" }.joined(separator: ", ")
            return "[\"id\": \"y\(i)\", \"name\": \"\(name)\", \"color\": \"#34C759\", \"values\": [\(values)]]"
        }
        let screen = try Screen(document: LoomCompiler.compile("""
        state days = [\(days)]
        state series = [\(series.joined(separator: ", "))]
        state range = [0.0, 1.0]
        state visible = [\(names.indices.map { "\"y\($0)\"" }.joined(separator: ", "))]
        on narrow() { range = [0.0, 0.5] }
        on raise() { series[1].values = [90.0, 20.0, 30.0, 40.0, 50.0, 60.0, 70.0, 80.0, 90.0, 100.0, 110.0] }
        VStack(spacing: 0) {
            Chart(type: .\(type), series: series, x: days\(bound ? ", range: $range, visible: $visible" : "")\(chart)).height(250).fillWidth()
            ChartPreview(type: .\(type), series: series, x: days\(bound ? ", range: $range, visible: $visible" : "")).height(48).fillWidth()
            ChartLegend(series: series\(bound ? ", visible: $visible" : "")).fillWidth()
        }
        """), title: "", size: size, state: [:])
        now = 0
        screen.frame(size, scale: 2, time: 0)
        return screen
    }

    private func run(_ screen: Screen, frames: Int) {
        for _ in 0..<frames {
            now += 1.0 / 60
            screen.frame(size, scale: 2, time: now)
        }
    }

    private func find(_ screen: Screen, _ kind: NodeKind) throws -> Element {
        try XCTUnwrap(screen.runtime.root.first(kind))
    }

    private func chart(_ screen: Screen) throws -> ChartState { ChartState.of(try find(screen, .chart)) }

    private func plot(_ screen: Screen) throws -> ChartPlot { try chart(screen).plot(CGSize(width: 400, height: 250)) }

    private func tapChip(_ screen: Screen, _ index: Int) throws {
        let legend = try find(screen, .chartLegend), frame = ChartLegend.of(legend).frames(screen.type, width: 400)[index]
        let point = CGPoint(x: frame.midX, y: 298 + frame.midY)
        screen.down(point, button: 0, clicks: 1, modifiers: 0)
        screen.up(point, button: 0, clicks: 1, modifiers: 0)
    }

    func testAChangedRangeSlidesToItsNewEnd() throws {
        let screen = try open()
        _ = screen.runtime.handle("narrow", [])
        run(screen, frames: 1)
        XCTAssertEqual(try plot(screen).plane.range, 0...1)
        run(screen, frames: 3)
        let middle = try plot(screen).plane.range.upperBound
        XCTAssertGreaterThan(middle, 0.5)
        XCTAssertLessThan(middle, 1)
        XCTAssertEqual(try chart(screen).range, 0...0.5)
        run(screen, frames: 60)
        XCTAssertEqual(try plot(screen).plane.range, 0...0.5)
        XCTAssertFalse(try chart(screen).isMoving)
    }

    func testChangingOnlyTheRightAxisReplotsTheSecondSeries() throws {
        func screen(dual: Bool) throws -> Screen {
            let screen = try Screen(document: LoomCompiler.compile("""
            state dual = \(dual)
            state series = [
                ["id": "a", "name": "A", "color": "#34C759", "values": [0.0, 500.0, 1000.0]],
                ["id": "b", "name": "B", "color": "#FF3B30", "values": [0.0, 100.0, 50.0]]
            ]
            on flip() { dual = !dual }
            VStack { Chart(type: .line, series: series, x: [1.0, 2.0, 3.0], dualAxis: dual).height(250).fillWidth() }
            """), title: "", size: size, state: [:])
            screen.frame(size, scale: 2, time: 0)
            return screen
        }
        for dual in [false, true] {
            let current = try screen(dual: dual)
            let before = try plot(current), expected = try plot(screen(dual: !dual))
            XCTAssertEqual(before.plane.left, expected.plane.left)
            XCTAssertNotEqual(before.plane.right, expected.plane.right)
            XCTAssertNotEqual(before.shapes(hovered: nil).last?.path, expected.shapes(hovered: nil).last?.path)
            _ = current.runtime.handle("flip", [])
            run(current, frames: 1)
            let changed = try plot(current)
            XCTAssertEqual(changed.rightTicks, expected.rightTicks)
            XCTAssertEqual(changed.plane.right, expected.plane.right)
            XCTAssertEqual(changed.shapes(hovered: nil).map(\.path), expected.shapes(hovered: nil).map(\.path))
            XCTAssertFalse(try chart(current).isMoving)
        }
    }

    func testAHiddenSeriesFadesWhileTheScaleMoves() throws {
        let screen = try open(), before = try plot(screen)
        try tapChip(screen, 0)
        run(screen, frames: 4)
        let middle = try plot(screen)
        XCTAssertGreaterThan(middle.plane.weights[0], 0)
        XCTAssertLessThan(middle.plane.weights[0], 1)
        XCTAssertEqual(middle.plane.weights[1], 1)
        XCTAssertLessThan(middle.plane.left.upperBound, before.plane.left.upperBound)
        XCTAssertNotEqual(middle.leftTicks, before.leftTicks)
        run(screen, frames: 90)
        let after = try plot(screen)
        XCTAssertEqual(after.plane.weights, [0, 1])
        XCTAssertLessThan(after.plane.left.upperBound, middle.plane.left.upperBound)
        XCTAssertLessThan(after.plane.left.upperBound, 200)
    }

    func testDraggingThePreviewFollowsThePointerAtOnce() throws {
        for bound in [true, false] {
            let screen = try open(bound: bound)
            screen.down(CGPoint(x: 384, y: 274), button: 0, clicks: 1, modifiers: 0)
            screen.move(CGPoint(x: 200, y: 274), held: true)
            run(screen, frames: 1)
            let dragged = try plot(screen)
            XCTAssertEqual(dragged.plane.range, 0...0.5)
            XCTAssertFalse(try chart(screen).isMoving)
            screen.up(CGPoint(x: 200, y: 274), button: 0, clicks: 1, modifiers: 0)
            run(screen, frames: 30)
            XCTAssertEqual(try plot(screen).plane.left, dragged.plane.left)
        }
    }

    func testAHoveredPieSliceMovesOutAndBack() throws {
        let screen = try open("pie")
        let state = try chart(screen), slice = try plot(screen).slices[0]
        XCTAssertEqual(state.motion.piePop, [0, 0])
        let angle = (slice.startAngle + slice.endAngle) / 2, area = try plot(screen).area
        let point = CGPoint(x: area.midX + cos(angle) * 30, y: area.midY + sin(angle) * 30)
        screen.move(point, held: false)
        run(screen, frames: 4)
        XCTAssertGreaterThan(state.motion.piePop[0], 0)
        XCTAssertLessThan(state.motion.piePop[0], 1)
        run(screen, frames: 60)
        XCTAssertEqual(state.motion.piePop, [1, 0])
        XCTAssertFalse(state.isMoving)
        screen.move(CGPoint(x: 2, y: 338), held: false)
        run(screen, frames: 4)
        XCTAssertGreaterThan(state.motion.piePop[0], 0)
        run(screen, frames: 60)
        XCTAssertEqual(state.motion.piePop, [0, 0])
    }

    func testTheLastVisibleSeriesShakesItsChip() throws {
        let screen = try open(), legend = ChartLegend.of(try find(screen, .chartLegend))
        try tapChip(screen, 0)
        run(screen, frames: 60)
        XCTAssertEqual(legend.shift(1, at: now), 0)
        try tapChip(screen, 1)
        XCTAssertEqual(legend.state.visibleMask, [false, true])
        run(screen, frames: 1)
        let start = now
        XCTAssertEqual(legend.shift(1, at: start), 0)
        XCTAssertEqual(legend.shift(1, at: start + 0.28 / 6), -5, accuracy: 1e-6)
        XCTAssertEqual(legend.shift(1, at: start + 0.28 / 4), 0, accuracy: 1e-6)
        XCTAssertEqual(legend.shift(1, at: start + 0.28 / 3), 5, accuracy: 1e-6)
        XCTAssertEqual(legend.shift(0, at: start + 0.28 / 3), 0)
        run(screen, frames: 20)
        XCTAssertFalse(legend.isShaking)
    }

    func testChartsJumpWithReducedMotionOrWithoutAnimation() throws {
        let known = LoomStandardLibrary.reduceMotionOverride
        defer { LoomStandardLibrary.reduceMotionOverride = known }
        for reduced in [true, false] {
            LoomStandardLibrary.reduceMotionOverride = reduced
            let screen = try open(chart: reduced ? "" : ", animated: false")
            _ = screen.runtime.handle("narrow", [])
            run(screen, frames: 1)
            XCTAssertEqual(try plot(screen).plane.range, 0...0.5)
            try tapChip(screen, 0)
            run(screen, frames: 1)
            XCTAssertEqual(try plot(screen).plane.weights, [0, 1])
            XCTAssertFalse(try self.chart(screen).isMoving)
        }
    }

    func testChangedValuesAreDrawnWithinTheSameScale() throws {
        let screen = try open(), before = try plot(screen).shapes(hovered: nil).map(\.path)
        _ = screen.runtime.handle("raise", [])
        run(screen, frames: 1)
        XCTAssertNotEqual(try plot(screen).shapes(hovered: nil).map(\.path), before)
        XCTAssertFalse(try chart(screen).isMoving)
    }

    func testALegendWithOneSeriesHasNoChips() throws {
        let screen = try open(names: ["Joined"])
        XCTAssertEqual(ChartLegend.of(try find(screen, .chartLegend)).frames(screen.type, width: 400), [])
    }

    func testAChartWithAnErrorKeepsTheHeightOfItsCard() throws {
        let screen = try Screen(document: LoomCompiler.compile("""
        VStack { Chart(type: .line, series: [], x: [], error: "No data").fillWidth() }
        """), title: "", size: size, state: [:])
        screen.frame(size, scale: 1, time: 0)
        XCTAssertEqual(try find(screen, .chart).frame.height, 338)
    }
}

private extension Element {
    func first(_ kind: NodeKind) -> Element? { self.kind == kind ? self : children.lazy.compactMap { $0.first(kind) }.first }
}
