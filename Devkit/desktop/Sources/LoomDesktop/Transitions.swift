import Foundation
import LoomCore

final class Transitions {
    struct Pose {
        var opacity: Double
        var scale: Double
    }

    private struct Moving {
        let link: ElementLink
        var opacity = Track(1.0), scale = Track(1.0)
    }

    private struct Leaving {
        let element: Element
        let host: Element
        let followers: ArraySlice<ObjectIdentifier>
    }

    private struct Place {
        let link: ElementLink
        let host: ElementLink
        let order: [ObjectIdentifier]
        let index: Int
    }

    private let nodes: [Bool]
    private let paths: [Bool]
    private let swaps: [Bool]
    private var root: ElementLink?
    private var moving: [ObjectIdentifier: Moving] = [:]
    private var leaving: [Leaving] = []
    private var before: [ObjectIdentifier: [Element]] = [:]
    private var last: [ObjectIdentifier: [Element]] = [:]
    private var places: [ObjectIdentifier: Place] = [:]
    private var removals: [(root: Element, animation: Double)] = []
    private var animation = 0.0
    private var changed = false
    private var time = 0.0
    private var screen: (size: CGSize, scale: CGFloat)?

    init(_ document: Document) {
        let own = document.nodes.map { node in !node.kind.isTransparent && node.props.contains { $0.key == .transition } }
        nodes = own.contains(true) ? own : []
        paths = nodes.isEmpty ? [] : Self.paths(to: own, in: document)
        swaps = document.containerTransitionNodes
    }

    private static func paths(to nodes: [Bool], in document: Document) -> [Bool] {
        var found = nodes, grows = true
        while grows {
            grows = false
            for index in found.indices.reversed() where !found[index] && document.nodes[index].children.contains(where: { found[Int($0)] }) {
                (found[index], grows) = (true, true)
            }
        }
        return found
    }

    var isEmpty: Bool { moving.isEmpty }

    func flushed(_ result: UpdateResult, animation: Double) {
        guard !nodes.isEmpty else { return }
        changed = changed || result.needsLayout || !result.removed.isEmpty
        self.animation = max(self.animation, animation)
        removals += result.removed.map { (root: $0, animation: animation) }
    }

    func begin(_ root: Element, size: CGSize, scale: CGFloat, at time: Double, rests: Bool, order: (Element) -> [Element]) {
        guard !nodes.isEmpty else { return }
        let still = rests || self.root !== root.link || screen.map { $0.size != size || $0.scale != scale } ?? true
        (self.root, self.time) = (root.link, time)
        screen = (size, scale)
        if !still { for removal in removals { leave(removal.root, animation: removal.animation) } }
        if still || changed { scan(root, entering: !still, order: order) }
        (removals, changed, animation) = ([], false, 0)
        for (id, var motion) in moving {
            _ = motion.opacity.aim(motion.opacity.target, nil, at: time)
            _ = motion.scale.aim(motion.scale.target, nil, at: time)
            let gone = motion.opacity.target == 0
            moving[id] = motion.opacity.running || !gone && motion.scale.running ? motion : nil
        }
        leaving.removeAll { moving[ObjectIdentifier($0.element)] == nil }
        if !leaving.isEmpty || !before.isEmpty || !last.isEmpty { arrange(order) }
    }

    func pose(_ e: Element) -> Pose? {
        guard !moving.isEmpty, let motion = moving[ObjectIdentifier(e)], motion.link === e.link else { return nil }
        return Pose(opacity: max(0, min(1, motion.opacity.value(at: time))), scale: max(0, motion.scale.value(at: time)))
    }

    func leaving(before e: Element) -> [Element] { before.isEmpty ? [] : before[ObjectIdentifier(e)] ?? [] }

    func leaving(lastIn host: Element) -> [Element] { last.isEmpty ? [] : last[ObjectIdentifier(host)] ?? [] }

    private func arrange(_ order: (Element) -> [Element]) {
        (before, last) = ([:], [:])
        var shown: [ObjectIdentifier: Set<ObjectIdentifier>] = [:]
        for ghost in leaving.sorted(by: { $0.followers.startIndex < $1.followers.startIndex }) {
            let host = ObjectIdentifier(ghost.host)
            let present = shown[host] ?? Set(Self.drawn(in: ghost.host, order).map(ObjectIdentifier.init))
            shown[host] = present
            if let next = ghost.followers.first(where: present.contains) {
                before[next, default: []].append(ghost.element)
            } else {
                last[host, default: []].append(ghost.element)
            }
        }
    }

    private static func drawn(in host: Element, _ order: (Element) -> [Element]) -> [Element] {
        order(host).flatMap { $0.kind.isTransparent ? drawn(in: $0, order) : [$0] }
    }

    private static func plays(_ side: LoomTransition.Side) -> Bool {
        ["fade", "opacity", "grow", "shrink"].contains(side.name) && side.curve != .spring && side.offset == nil && side.blurRadius == nil && !side.sinksBelowSiblings
    }

    private func scan(_ root: Element, entering: Bool, order: (Element) -> [Element]) {
        var known: [ObjectIdentifier: Place] = [:]
        func visit(_ host: Element) {
            var found: Set<ObjectIdentifier> = []
            func walk(_ e: Element) {
                for child in e.children where paths[Int(child.node)] && !child.style.hidden && !child.isLazy && e.hostsChosenAlternative(child) {
                    if child.kind.isTransparent {
                        walk(child)
                    } else {
                        if nodes[Int(child.node)] { found.insert(ObjectIdentifier(child)) }
                        visit(child)
                    }
                }
            }
            walk(host)
            guard !found.isEmpty else { return }
            let drawn = Self.drawn(in: host, order), ids = drawn.map(ObjectIdentifier.init)
            for (index, e) in drawn.enumerated() where found.contains(ids[index]) {
                known[ids[index]] = Place(link: e.link, host: host.link, order: ids, index: index)
                if leaving.contains(where: { $0.element === e }) {
                    leaving.removeAll { $0.element === e }
                    moving[ids[index]] = nil
                }
                if entering, places[ids[index]]?.link !== e.link { enter(e) }
            }
        }
        if !root.style.hidden, !root.isLazy, paths[Int(root.node)] { visit(root) }
        places = known
    }

    private func enter(_ e: Element) {
        let side = LoomTransition(e.style.transition).enter
        guard Self.plays(side), e.style.matchedGeometry.isEmpty else { return }
        let sideMotion = LoomSideMotion(side, animation: e.style.animation, curve: e.style.animationCurve)
        var motion = Moving(link: e.link)
        for track in LoomEntranceTrack.tracks(side, duration: sideMotion.duration, curve: e.style.animationCurve, animation: animation, outside: 0) {
            let curve: LoomCurve
            switch track.motion {
            case let .curve(own): curve = own
            case let .timed(seconds, easing):
                let timing: LoomTiming
                switch easing {
                case .plain: timing = .named("linear")
                case .out: timing = .named("easeOut")
                case .side: timing = sideMotion.timing
                }
                curve = LoomCurve.timed(timing, duration: seconds, delay: 0)
            case .spring: continue
            }
            var value = Track(Double(track.from))
            _ = value.aim(Double(track.to ?? 1), curve, at: time)
            if track.property == .scale { motion.scale = value } else { motion.opacity = value }
        }
        if motion.opacity.running || motion.scale.running { moving[ObjectIdentifier(e)] = motion }
    }

    private func leave(_ root: Element, animation: Double) {
        func visit(_ e: Element) {
            if e.kind.isTransparent { return e.children.forEach(visit) }
            let id = ObjectIdentifier(e)
            guard e.style.matchedGeometry.isEmpty, let place = places[id], place.link === e.link, let host = place.host.element, !swaps.contains(host.node),
                  let exit = departure(e, root: root, animation: animation) else { return }
            var motion = moving[id].flatMap { $0.link === e.link ? $0 : nil } ?? Moving(link: e.link)
            _ = motion.opacity.aim(0, exit.curve, at: time)
            if let scale = exit.scale { _ = motion.scale.aim(scale, exit.curve, at: time) }
            moving[id] = motion
            leaving.append(Leaving(element: e, host: host, followers: place.order[(place.index + 1)...]))
        }
        visit(root)
    }

    private func departure(_ e: Element, root: Element, animation: Double) -> (curve: LoomCurve, scale: Double?)? {
        switch LoomExit(e, root: root, ownFade: root.style.ownFade, animation: animation) {
        case let .transition(side, owner)?:
            guard Self.plays(side) else { return nil }
            let motion = LoomHostedMotion(leaving: side, of: owner, size: e.frame.size, flipped: false)
            guard let fade = motion.fade else { return nil }
            return (LoomCurve.timed(fade.timing, duration: fade.duration, delay: 0), motion.scale.map { Double($0.factor) })
        case let .own(curve)?:
            return (curve, nil)
        case let .timed(duration)?:
            guard Self.plays(LoomTransition(e.style.transition).enter) else { return nil }
            return (LoomCurve(kind: .timing("linear"), duration: duration, delay: 0), nil)
        case nil:
            return nil
        }
    }
}

private extension [Bool] {
    func contains(_ node: Int32) -> Bool { indices.contains(Int(node)) && self[Int(node)] }
}
