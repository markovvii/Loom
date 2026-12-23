import Foundation
import LoomCore
@testable import LoomUI
import XCTest

final class LinearProgressTests: XCTestCase {
    private let bounds = CGRect(x: 0, y: 0, width: 210, height: 21)

    private func geometry(_ options: LoomRecord, height: CGFloat = 4) -> LoomLinearGeometry {
        var g = LoomLinearGeometry()
        g.options = LoomLinearOptions(.record(options))
        g.height = height
        g.insets = Insets(leading: 4, trailing: 6)
        return g
    }

    func testOptionsKeepDefaultsAndSkipMalformedRanges() {
        XCTAssertEqual(LoomLinearOptions(.string("x")), LoomLinearOptions(.null))
        let o = LoomLinearOptions(.record(["align": "center", "round": true, "radius": 3, "fetching": 0.5, "live": false,
                                           "ranges": .list([.list([0.1, 0.2]), .list([0.4, 0.3]), .list([0.5]), 7])]))
        XCTAssertEqual(o.align, .center)
        XCTAssertTrue(o.round)
        XCTAssertFalse(o.live)
        XCTAssertEqual(o.radius, 3)
        XCTAssertEqual(o.fetching, 0.5)
        XCTAssertEqual(o.ranges, [0.1..<0.2])
        XCTAssertNil(o.preview)
    }

    func testRangesWithoutEndsKeepFiniteFramesOnATrackWithoutWidth() {
        let g = geometry(["ranges": .list([.list(["-inf", "inf"]), .list(["nan", 1]), .list([0, .double(.nan)])])])
        XCTAssertEqual(g.options.ranges, [-1e7..<1e7])
        XCTAssertEqual(g.frame(of: g.options.ranges[0], in: CGRect(x: 0, y: 0, width: 0, height: 4), scale: 2), CGRect(x: 0, y: 0, width: 0, height: 4))
    }

    func testPlaybackNeedsADurationAndTruncatesTheSeek() {
        XCTAssertNil(LoomLinearOptions.playback(.record(["begin": 1])))
        let p = LoomLinearOptions.playback(.record(["duration": 10, "seek": 2.9]))
        XCTAssertEqual(p, LoomLinearOptions.Playback(duration: 10, begin: nil, offset: 0, speed: 1, seek: 2))
        XCTAssertNil(LoomLinearOptions.playback(.record(["duration": 10, "seek": .double(1e300)]))?.seek)
    }

    func testContainerFollowsAlignmentInsetsAndPixels() {
        XCTAssertEqual(geometry([:]).container(in: bounds, scale: 2), CGRect(x: 4, y: 17, width: 200, height: 4))
        XCTAssertEqual(geometry(["align": "top"]).container(in: bounds, scale: 2), CGRect(x: 4, y: 0, width: 200, height: 4))
        XCTAssertEqual(geometry(["align": "center"]).container(in: bounds, scale: 2).minY, 8.5)
        XCTAssertEqual(geometry(["align": "center"]).container(in: bounds, scale: 1).minY, 8)
    }

    func testPointerFractionsClampToTheTrackOrTheControl() {
        let track = geometry([:]), control = geometry(["scrubUsesControlWidth": true])
        XCTAssertEqual([-5, 4, 104, 204, 300].map { track.fraction(atX: $0, bounds: bounds, scale: 1) }, [0, 0, 0.5, 1, 1])
        XCTAssertEqual(track.scrubFraction(atX: 104, bounds: bounds, scale: 1), 0.5)
        XCTAssertEqual(control.scrubFraction(atX: 105, bounds: bounds, scale: 1), 0.5)
        XCTAssertEqual(track.fraction(atX: 5, bounds: CGRect(x: 0, y: 0, width: 10, height: 4), scale: 1), 0)
        XCTAssertEqual(control.scrubFraction(atX: 5, bounds: .zero, scale: 1), 0)
    }

    func testTrackFramesSnapToPixelsAndKeepTheMinimumWidth() {
        let g = geometry(["minimum": true, "round": true, "fetching": 0.333])
        let c = g.container(in: bounds, scale: 2)
        XCTAssertEqual(g.progress(at: 0, in: c, scale: 2).width, 4)
        XCTAssertEqual(g.progress(at: 0.333, in: c, scale: 2).width, 66.5)
        XCTAssertEqual(g.fetching(in: c, scale: 1).width, 66)
        XCTAssertEqual(g.radius, 2)
        XCTAssertEqual(g.progressRadius, 2)
        XCTAssertEqual(geometry(["radius": 1]).progressRadius, 1)
        XCTAssertEqual(geometry(["radius": 1]).radius, 0)
        XCTAssertEqual(geometry([:]).progress(at: 0, in: c, scale: 2).width, 0)
    }

    func testRangesAppearOnlyAroundTheCurrentValue() {
        let g = geometry(["ranges": .list([.list([0, 0.5]), .list([0.25, 0.75])])])
        let c = g.container(in: bounds, scale: 1)
        XCTAssertEqual(g.visibleRanges(at: 0.1), [0..<0.5])
        XCTAssertEqual(g.visibleRanges(at: 0.3), [0..<0.5, 0.25..<0.75])
        XCTAssertEqual(g.visibleRanges(at: 0.9), [])
        XCTAssertEqual(g.frame(of: 0.25..<0.75, in: c, scale: 1), CGRect(x: 50, y: 0, width: 100, height: 4))
        XCTAssertTrue(g.keepsPlaybackLayout(from: 0.3, to: 0.4))
        XCTAssertFalse(g.keepsPlaybackLayout(from: 0.4, to: 0.6))
    }

    func testPreviewHidesOnceProgressReachesIt() throws {
        let g = geometry(["preview": 0.5])
        let c = g.container(in: bounds, scale: 1)
        let ahead = try XCTUnwrap(g.preview(at: 0.4, in: c, scale: 1))
        XCTAssertEqual(ahead.frame.width, 100)
        XCTAssertFalse(ahead.hidden)
        XCTAssertEqual(g.preview(at: 0.5, in: c, scale: 1)?.hidden, true)
        XCTAssertEqual(g.preview(at: .nan, in: c, scale: 1)?.hidden, false)
        XCTAssertFalse(g.keepsPlaybackLayout(from: 0.4, to: 0.5))
        XCTAssertNil(geometry([:]).preview(at: 0, in: c, scale: 1))
        XCTAssertEqual(geometry(["preview": .double(.nan)]).preview(at: 0, in: c, scale: 1)?.frame.width, 0)
    }

    func testScrubberIsCenteredOnProgressAndStaysInsideTheTrack() {
        let g = geometry([:])
        let c = g.container(in: bounds, scale: 1), size = CGSize(width: 10, height: 10)
        XCTAssertEqual([0, 100, 200].map { g.scrubber(size: size, progressWidth: $0, in: c, bounds: bounds, scale: 1).minX }, [0, 99, 194])
        XCTAssertEqual(g.scrubber(size: size, progressWidth: 0, in: c, bounds: bounds, scale: 2).minY, 5.5)
    }

    func testPlaybackRestartsOnlyForAVisibleChange() {
        var run = LoomLinearPlayback()
        let p = LoomLinearOptions.Playback(duration: 10, begin: 100, offset: 0, speed: 1, seek: nil)
        func apply(_ p: LoomLinearOptions.Playback, at t: Double, width: CGFloat = 200, attached: Bool = true) -> LoomLinearPlayback.Step {
            run.apply(p, at: t, width: width, scrubber: .zero, attached: attached)
        }
        XCTAssertEqual(apply(p, at: 100, attached: false), .start(p))
        XCTAssertEqual(apply(p, at: 101), .keep)
        var next = p
        next.begin = 102
        next.offset = 2.1
        XCTAssertEqual(apply(next, at: 102), .keep)
        next.offset = 2.5
        XCTAssertEqual(apply(next, at: 102), .start(next))
        next.seek = 1
        XCTAssertEqual(apply(next, at: 102), .start(next))
        next.duration = 11
        XCTAssertEqual(apply(next, at: 102, width: 190), .start(next))
        XCTAssertTrue(run.isRunning(at: 110))
        XCTAssertFalse(run.isRunning(at: 111))
        XCTAssertEqual(apply(next, at: 111, width: 190, attached: false), .finish)
        XCTAssertFalse(run.isPlaying)
        XCTAssertEqual(run.source, next)
    }

    func testDetachedPlaybackWithoutABeginResumesWhereItStarted() {
        var run = LoomLinearPlayback()
        let p = LoomLinearOptions.Playback(duration: 10, begin: nil, offset: 1, speed: 1, seek: nil)
        XCTAssertEqual(run.apply(p, at: 50, width: 200, scrubber: .zero, attached: false), .start(p))
        var resumed = p
        resumed.begin = 50
        XCTAssertEqual(run.apply(p, at: 53, width: 200, scrubber: .zero, attached: false), .start(resumed))
        var paused = p
        paused.speed = 0
        XCTAssertEqual(run.apply(paused, at: 54, width: 200, scrubber: .zero, attached: true), .start(paused))
        XCTAssertTrue(run.isRunning(at: 1000))
    }
}
