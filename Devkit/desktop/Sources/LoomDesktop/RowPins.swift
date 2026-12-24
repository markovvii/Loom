import CLoomHost
import Foundation
import LoomCore

final class RowPins {
    private struct Move {
        let start: Double
        let duration: Double
        let curve: LoomTimingCurve
        let progress: [CGFloat]
        let values: [CGFloat]

        func value(at time: Double) -> CGFloat {
            let now = CGFloat(curve.value(at: (time - start) / duration))
            let next = max(1, progress.firstIndex { $0 > now } ?? progress.count - 1), last = next - 1
            return values[last] + (values[next] - values[last]) * (now - progress[last]) / (progress[next] - progress[last])
        }
    }

    private struct Placed {
        weak var element: Element?
        var shift: CGFloat
        var resting: LoomSpanPin
        var top: CGFloat
        var leader: String?
        var moves: [Move] = []
    }

    private struct View: Equatable {
        let offset: CGFloat
        let limit: CGFloat
        let height: CGFloat
        let rows: LoomPinRows

        init(_ scroll: Element, _ rows: LoomPinRows) {
            (offset, limit, height, self.rows) = (scroll.scrollOffset.y, scroll.maxScrollOffset, scroll.frame.height, rows)
        }
    }

    private static let parked: CGFloat = -100_000
    private static let rest = 0.2
    private static let hop = 0.35

    private weak var source: Screen?
    private var elements: [(element: Element, spec: LoomRowPinSpec, top: CGFloat)] = []
    private var placed: [ObjectIdentifier: Placed] = [:]
    private var keys: (list: ObjectIdentifier, generation: Int, indices: [Value: Int])?
    private var before: (pins: [ObjectIdentifier: Placed], rows: LoomPinRows?, offset: CGFloat, viewport: CGFloat)?
    private var release: (duration: Double, timing: LoomTiming)?
    private var window = LoomRowPinWindow()
    private var floating: [String: Bool] = [:]
    private var seen: View?
    private var scrolled: View?
    private(set) var moved = false
    private var moving = false
    private var cancelRest: () -> Void = {}

    var isFollowing: Bool { source != nil }
    var lags: Bool { source != nil && seen != list.map { View($0.scroll, $0.rows) } }

    func shift(of e: Element) -> CGFloat? {
        guard source != nil, e.style.rowPin != .null else { return nil }
        return placed[ObjectIdentifier(e)]?.shift ?? Self.parked
    }

    func pose(of e: Element, at time: Double) -> (shift: CGFloat, moves: Bool)? {
        guard let shift = shift(of: e) else { return nil }
        let moves = placed[ObjectIdentifier(e)]?.moves.filter { time < $0.start + $0.duration } ?? []
        return (moves.reduce(shift) { $0 + $1.value(at: time) }, !moves.isEmpty)
    }

    func follow(_ source: Screen?) {
        guard self.source !== source else { return }
        (self.source, placed, keys, scrolled) = (source, [:], nil, nil)
    }

    func hold() {
        release = nil
        guard before == nil else { return }
        let list = list
        before = (placed, list?.rows, list?.scroll.scrollOffset.y ?? 0, list?.scroll.frame.height ?? 0)
    }

    func letGo(duration: Double, timing: LoomTiming) {
        if before != nil { release = (duration, timing) }
    }

    func update(_ screen: Screen) {
        moved = false
        for pass in 0...4 {
            guard place(screen), pass < 4 else { return }
            screen.layOut()
        }
    }

    private func place(_ screen: Screen) -> Bool {
        collect(screen.runtime.root)
        let list = list
        seen = list.map { View($0.scroll, $0.rows) }
        guard let source, let (scroll, rows) = list else { return false }
        guard before == nil || release != nil else { return noteScroll(View(scroll, rows), screen) }
        let runtime = screen.runtime, time = screen.clock.advanced, offset = scroll.scrollOffset.y, viewport = scroll.frame.height
        let way = source.scrollActions.way(of: scroll, from: time), end = way.last ?? offset
        if runtime.hasHandler("rowPinRows"), let near = window.moved(over: rows, at: end, viewport: viewport) {
            return runtime.handle("rowPinRows", [.int(near.lowerBound), .int(near.upperBound)])
        }
        let origin = Self.top(of: scroll) + scroll.frame.minY, scale = CGFloat(screen.scale)
        let plan = LoomRowPinPlan(elements.map { ($0.spec, $0.element.frame.height) }, rows: rows, viewport: viewport)
        var now: [String: Bool] = [:]
        for (index, item) in plan.items.enumerated() {
            guard let item else { continue }
            let (element, spec, own) = elements[index], id = ObjectIdentifier(element), previous = placed[id]
            let placement = plan.placement(item, at: offset, scale: scale, glide: [])
            if let away = way.isEmpty ? placement.heldAway : plan.placement(item, at: end, scale: scale, glide: way.map { $0 - end }).heldAway { now[spec.id] = away }
            var pin = Placed(element: element, shift: placement.shift + origin - own - element.frame.minY, resting: item.pin.placed(at: offset),
                             top: placement.top - offset, leader: placement.leader.map { elements[$0].spec.id }, moves: previous?.moves.filter { time < $0.start + $0.duration } ?? [])
            if before == nil, !screen.reducesMotion, let previous, let old = previous.leader, let leader = pin.leader, old != leader, abs(previous.top - pin.top) > 0.25 {
                pin.moves.append(Move(start: time, duration: Self.hop, curve: LoomTimingCurve(LoomRevealMotion.far), progress: [0, 1], values: [previous.top - pin.top, 0]))
            }
            moved = moved || previous?.shift != pin.shift
            placed[id] = pin
        }
        if let before, let release {
            (self.before, self.release) = (nil, nil)
            if release.duration > 0, !screen.reducesMotion { move(from: before, release.duration, LoomTimingCurve(release.timing), at: time) }
        }
        let reported = report(now, runtime)
        return noteScroll(View(scroll, rows), screen) || reported
    }

    private func collect(_ root: Element) {
        elements.removeAll(keepingCapacity: true)
        func note(_ e: Element) {
            if let spec = LoomRowPinSpec(e.style.rowPin) { elements.append((e, spec, Self.top(of: e))) }
        }
        note(root)
        root.forEachDescendant(note)
        placed = placed.filter { $0.value.element != nil }
    }

    private func move(from old: (pins: [ObjectIdentifier: Placed], rows: LoomPinRows?, offset: CGFloat, viewport: CGFloat), _ duration: Double, _ curve: LoomTimingCurve, at time: Double) {
        for (element, spec, _) in elements {
            let id = ObjectIdentifier(element), known = old.pins[id]
            guard let end = placed[id],
                  let start = known?.resting ?? old.rows.flatMap({ spec.pin(in: $0, height: end.resting.height, viewport: old.viewport) })?.placed(at: old.offset),
                  let motion = end.resting.release(from: start, previousTop: known?.top, to: end.top) else { continue }
            placed[id]?.moves.append(Move(start: time, duration: duration, curve: curve, progress: motion.progress, values: motion.values))
        }
    }

    private func report(_ now: [String: Bool], _ runtime: LoomRuntime) -> Bool {
        let old = floating
        guard old != now else { return false }
        floating = now
        guard runtime.hasHandler("rowPinHeld") else { return false }
        for id in old.keys.sorted() where now[id] == nil { runtime.handle("rowPinHeld", [.string(id), .bool(false), .bool(false)]) }
        for (id, away) in now.sorted(by: { $0.key < $1.key }) where old[id] != away { runtime.handle("rowPinHeld", [.string(id), .bool(true), .bool(away)]) }
        return true
    }

    private func noteScroll(_ now: View, _ screen: Screen) -> Bool {
        let old = scrolled
        scrolled = now
        guard let old, old.offset != now.offset, abs(old.limit - old.offset - now.limit + now.offset) > 0.01, screen.runtime.hasHandler("rowPinScroll"),
              old.rows == now.rows || !now.rows.keepsRow(of: old.rows, from: old.offset, to: old.offset + old.height, movedBy: now.offset - old.offset) else { return false }
        cancelRest()
        cancelRest = screen.clock.schedule(Self.rest) { [weak self, weak screen] in
            self?.moving = false
            screen?.runtime.handle("rowPinScroll", [.bool(false)])
        }
        guard !moving else { return false }
        moving = true
        return screen.runtime.handle("rowPinScroll", [.bool(true)])
    }

    private var list: (scroll: Element, rows: LoomPinRows)? {
        guard let runtime = source?.runtime, let scroll = Self.firstScroll(runtime.root) else { return nil }
        for list in runtime.lazyForEaches {
            guard let (owner, origin) = list.verticalListPlace, owner === scroll, list.offsetsLaidOut else { continue }
            let offsets = list.rowOffsets, heights = list.rowHeightList
            guard offsets.count == list.rowCount, heights.count == list.rowCount else { return nil }
            let id = ObjectIdentifier(list)
            if keys?.list != id || keys?.generation != runtime.childGeneration || keys?.indices.count != list.rowCount {
                keys = (id, runtime.childGeneration, Dictionary(runtime.rowKeys(list).enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first }))
            }
            return (scroll, LoomPinRows(offsets: offsets, heights: heights, origin: origin, indices: keys?.indices ?? [:]))
        }
        return nil
    }

    private static func firstScroll(_ e: Element) -> Element? {
        e.kind == .scroll ? e : e.children.lazy.filter(e.hostsChosenAlternative).compactMap(firstScroll).first
    }

    private static func top(of e: Element) -> CGFloat {
        sequence(first: e, next: \.parent).dropFirst().reduce(0) { $0 + $1.frame.minY }
    }
}

extension Screen {
    func pinRows(to source: Screen?) {
        painter.rowPins?.follow(source)
        loom_host_redraw()
    }

    func holdRowPins() { painter.rowPins?.hold() }

    func releaseRowPins(duration: Double = 0, timing: LoomTiming = .named("easeOut")) {
        painter.rowPins?.letGo(duration: duration, timing: timing)
        loom_host_redraw()
    }
}
