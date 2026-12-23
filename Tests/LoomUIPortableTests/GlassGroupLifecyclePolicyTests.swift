import XCTest
@testable import LoomCore
@testable import LoomUI

final class GlassGroupLifecyclePolicyTests: XCTestCase {
    private typealias Policy = GlassGroupLifecyclePolicy

    func testSpacingChangesAndLastBlendingGroup() {
        func update(_ old: CGFloat?, _ next: CGFloat, factory: Bool = true, host: Bool = true) -> Policy.Update {
            Policy.Update(existing: old, spacing: next, hasFactory: factory, hasHost: host)
        }
        XCTAssertFalse(update(nil, 4).recycle)
        XCTAssertFalse(update(4, 4).recycle)
        XCTAssertTrue(update(0, 4).hostChanged)
        XCTAssertTrue(update(4, 0).hostChanged)
        XCTAssertTrue(update(4, -1).hostChanged)
        XCTAssertFalse(update(0, 4, host: false).hostChanged)
        XCTAssertTrue(update(0, 4, host: false).recycle)
        XCTAssertFalse(update(4, 4, factory: false).enabled)
        var count = 1
        Policy.register(blends: true, count: &count)
        XCTAssertFalse(Policy.unregister(blends: true, count: &count))
        XCTAssertFalse(Policy.unregister(blends: false, count: &count))
        XCTAssertTrue(Policy.unregister(blends: true, count: &count))
    }

    func testStaleWalkAndRetirementOrder() {
        final class TestGroup: GlassLifecycleGroup {
            let blends = true
            var membershipDirty = false
            let membershipWalks = 2
        }
        final class TestMember: GlassLifecycleMember {
            var placed = CGRect.zero
            var size = CGSize.zero
            var generation = 1
            var placementPressScale: CGFloat = 2
        }
        final class Tier: GlassLifecycleTier {
            var owner: TestGroup? = TestGroup()
            var members = [TestMember]()
            var retiring = [TestMember]()
        }
        let tier = Tier(), a = TestMember(), b = TestMember(), c = TestMember()
        XCTAssertNil(tier.owner?.currentGroup(for: 1))
        Policy.observe(previous: tier.owner?.currentGroup(for: 2), current: tier.owner, structureChanged: false, needsWalk: false)
        XCTAssertEqual(tier.owner?.membershipDirty, false)
        tier.members = [a, b, c]
        tier.retire(b)
        XCTAssertEqual(tier.owner?.membershipDirty, true)
        tier.reorder([c, a]) { $0.elementsEqual([c, a, b], by: { $0 === $1 }) }
        XCTAssertTrue(tier.members.first === c)
        XCTAssertTrue(tier.finishRetirement(b))
        XCTAssertFalse(tier.finishRetirement(b))
    }

    func testExitStopsAtRootThenUsesOwnFadeOrDuration() {
        let root = Element(node: 0, kind: .zstack, scope: .empty)
        let child = Element(node: 1, kind: .rect, scope: .empty)
        child.parent = root
        let own = LoomCurve(kind: .timing("easeOut"), duration: 0.25, delay: 0)
        root.updateStyle { $0.transition = "fade|fade" }
        guard case let .transition(_, owner) = LoomExit(child, root: root, ownFade: own, animation: 1) else { return XCTFail() }
        XCTAssertTrue(owner === root)
        guard case .own = LoomExit(child, root: child, ownFade: own, animation: 1) else { return XCTFail() }
        guard case .timed(1) = LoomExit(child, root: child, ownFade: nil, animation: 1) else { return XCTFail() }
        XCTAssertNil(LoomExit(child, root: child, ownFade: nil, animation: 0))
    }
}
