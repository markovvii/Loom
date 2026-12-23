import Foundation
import LoomCore

enum GlassGroupLifecyclePolicy {
    struct Update {
        let enabled: Bool
        let recycle: Bool
        let hostChanged: Bool

        init(existing: CGFloat?, spacing: CGFloat, hasFactory: Bool, hasHost: Bool) {
            enabled = spacing >= 0 && hasFactory && hasHost
            recycle = existing != nil && (!enabled || existing != spacing)
            hostChanged = recycle && ((existing ?? 0) > 0 || (enabled && spacing > 0))
        }
    }

    static func register(blends: Bool, count: inout Int) {
        if blends { count += 1 }
    }

    static func unregister(blends: Bool, count: inout Int) -> Bool {
        guard blends else { return false }
        count -= 1
        return count == 0
    }

    static func observe<Group: GlassLifecycleGroup>(previous: Group?, current: Group?, structureChanged: Bool,
                                                    needsWalk: @autoclosure () -> Bool) {
        if previous !== current { previous?.membershipDirty = true }
        guard let current, !current.membershipDirty else { return }
        if structureChanged || previous !== current || needsWalk() { current.membershipDirty = true }
    }

    static func reconcile<Tier: GlassLifecycleTier>(tier: () -> Tier?, ordered: [Tier.Member],
                                                    leave: (Tier.Member, Tier) -> Void, join: (Tier.Member) -> Void,
                                                    belongs: (Tier.Member, Tier) -> Bool, order: (Tier, [Tier.Member]) -> Void) {
        if let current = tier() {
            let reached = Set(ordered.map(ObjectIdentifier.init))
            for member in current.members where !reached.contains(ObjectIdentifier(member)) {
                leave(member, current)
            }
        }
        for member in ordered { join(member) }
        if let current = tier() { order(current, ordered.filter { belongs($0, current) }) }
    }
}

protocol GlassLifecycleGroup: AnyObject {
    var blends: Bool { get }
    var membershipDirty: Bool { get set }
    var membershipWalks: Int { get }
}

extension GlassLifecycleGroup {
    func currentGroup(for walk: Int) -> Self? { membershipWalks == walk ? self : nil }
}

protocol GlassLifecycleMember: AnyObject {
    var placed: CGRect { get set }
    var size: CGSize { get set }
    var generation: Int { get set }
    var placementPressScale: CGFloat { get set }
}

protocol GlassLifecycleTier: AnyObject {
    associatedtype Member: GlassLifecycleMember
    associatedtype Group: GlassLifecycleGroup
    var owner: Group? { get }
    var members: [Member] { get set }
    var retiring: [Member] { get set }
}

extension GlassLifecycleTier {
    func teardown(reattach: Bool, finish: (Member) -> Void, leave: (Member) -> Void,
                  attach: (Member) -> Void, unmount: () -> Void, poolCount: @autoclosure () -> Int) -> Bool {
        for member in retiring { finish(member) }
        for member in members {
            leave(member)
            if reattach { attach(member) }
        }
        unmount()
        return LoomGlassTierLayoutPlan.shouldPoolTier(poolCount: poolCount())
    }

    func leave(_ member: Member, cancelPlacement: () -> Void, pressKey: String,
               removePress: (String, String) -> Void, resetTransform: () -> Void, detach: () -> Void) {
        if owner?.blends == true { cancelPlacement() }
        removePress(pressKey + ".bounds", pressKey + ".position")
        member.placementPressScale = 1
        resetTransform()
        members.removeAll { $0 === member }
        detach()
        member.placed = .null
        member.size = .zero
        member.generation = -1
    }

    func reorder(_ ordered: [Member], setOrder: ([Member]) -> Bool) {
        guard !members.elementsEqual(ordered, by: { $0 === $1 }) else { return }
        if setOrder(ordered + retiring) {
            members = ordered
        } else {
            owner?.membershipDirty = true
        }
    }

    func replacing(_ old: Member, with member: Member) -> [Member] {
        members.map { $0 === old ? member : $0 }
    }

    func canRetire(placed: CGRect, fadesOut: @autoclosure () -> Bool) -> Bool {
        owner?.blends == true && !placed.isNull && fadesOut()
    }

    func retire(_ member: Member) {
        members.removeAll { $0 === member }
        retiring.append(member)
        owner?.membershipDirty = true
    }

    func finishRetirement(_ member: Member) -> Bool {
        guard let index = retiring.firstIndex(where: { $0 === member }) else { return false }
        retiring.remove(at: index)
        return true
    }
}
