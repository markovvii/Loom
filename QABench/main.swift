import AppKit
import Darwin
import QuartzCore
import LoomBenchSupport
import LoomCompiler
import LoomCore
@_spi(LoomDiagnostics) import LoomUI

#if DEBUG || LOOM_BENCH
#error("Use the normal release build.")
#endif

private final class BadgeView: NSView {}
private final class Counts {
    var made = 0, updates = 0
}

private final class Badge: LoomNativeControl {
    let view: NSView = BadgeView(frame: .zero)
    let followsAncestorOpacity: Bool
    let followsAncestorMotion = false, followsAncestorTransforms = false
    let counts: Counts

    init(_ counts: Counts, follows: Bool) {
        self.counts = counts
        followsAncestorOpacity = follows
        counts.made += 1
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor.red.cgColor
    }

    func update(_ element: Element, theme: LoomTheme, animated: Bool) {
        counts.updates += 1
        view.alphaValue = element.style.opacity
    }
}

private enum Trace: String, CaseIterable {
    case scrollRect, scrollNative, scrollProduct, changeOwn, changeParentOne, changeParentAll

    var scrolls: Bool { rawValue.hasPrefix("scroll") }
    var source: String {
        let own = self == .changeOwn ? ".opacity(amount)" : self == .scrollProduct ? ".opacity(0.5)" : ""
        let parent: String
        switch self {
        case .scrollProduct: parent = ".opacity(0.5)"
        case .changeParentOne: parent = ".opacity(i == 7 ? amount : 1)"
        case .changeParentAll: parent = ".opacity(amount)"
        default: parent = ""
        }
        let item = self == .scrollRect ? ##"Rect().fill("#cc3311")"## : #"Media("peerStatus:\(i)")"#
        return """
        \(scrolls ? "" : "state amount = 1.0")
        ScrollView {
            List(spacing: 0) {
                for i in range(1200) key i {
                    ZStack {
                        \(item).frame(width: 64, height: 24)\(own)
                    }.frame(height: 40).fillWidth()\(parent)
                }.rowHeight(40)
            }
        }
        """
    }
}

private func measure(_ trace: Trace, _ label: String, _ pair: Int) throws {
    let counts = Counts(), bounds = CGRect(x: 0, y: 0, width: 400, height: 640)
    let factory: LoomNativeControlFactory = { _, _ in Badge(counts, follows: trace != .changeOwn) }
    let page = LoomView(document: try LoomCompiler.compile(trace.source), frame: bounds,
                        media: trace == .scrollRect ? nil : factory, trust: .app, rendersInitially: false)
    let window = NSWindow(contentRect: bounds, styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.animationBehavior = .none
    window.contentView = page
    window.setFrameOrigin(NSPoint(x: -32000, y: -32000))
    window.orderFrontRegardless()
    defer {
        window.contentView = nil
        window.close()
        CATransaction.flush()
    }

    page.updateNow()
    CATransaction.flush()
    guard let scroll = page.firstScroll() else { fatalError("Missing scroll element") }
    let scrolling = trace.scrolls
    func step(_ i: Int) {
        autoreleasepool {
            if scrolling {
                page.scrollByUser(scroll, by: 20)
            } else {
                page.publish("amount", .double(i.isMultiple(of: 2) ? 1 : 0.5))
                page.updateNow()
            }
            CATransaction.flush()
        }
    }

    // Read the mounted views only outside the timed interval. No snapshots, layout queries or page
    // observations during timing. At integer-row offsets exactly 16 badges fit in the viewport.
    func check(_ step: Int) -> [Float] {
        precondition(page.hostedPageRevision != nil && !page.runtime.lazyForEaches.isEmpty, "Not a live Rust list")
        precondition(page.runtime.lazyForEaches.allSatisfy { !($0.lazyRows?.contains { $0 != nil } ?? false) }, "Swift rows")
        precondition(scroll.scrollOffset.y == CGFloat(scrolling ? 20 * step : 0), "Incorrect list offset")
        var values: [Float] = []
        func visit(_ parent: NSView) {
            for child in parent.subviews {
                if child is BadgeView {
                    if !child.isHidden && page.bounds.intersects(page.convert(child.bounds, from: child)) {
                        values.append(child.layer!.opacity)
                    }
                } else { visit(child) }
            }
        }
        visit(page)
        precondition(values.count == (trace == .scrollRect ? 0 : 16), "\(trace) wrong visible badge count \(values)")
        return values.sorted()
    }

    let warmup = 64, frames = 240
    for i in 1...warmup { step(i) }
    let start = check(warmup)
    let made = counts.made, updated = counts.updates, revision = page.hostedPageRevision!
    let wall0 = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)
    let cpu0 = clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)
    for i in 1...frames { step(warmup + i) }
    let cpu = clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID) - cpu0
    let wall = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) - wall0
    let created = counts.made - made, updates = counts.updates - updated, revisions = page.hostedPageRevision! - revision
    precondition(check(warmup + frames) == start, "Changed visible output after full cycles")
    if scrolling && trace != .scrollRect { precondition(updates > 0, "No new media while scrolling") }
    var low = start
    if !scrolling {
        precondition(revisions >= frames, "\(trace) only \(revisions) revisions in \(frames) steps")
        step(1)
        low = check(1)
        step(2)
        precondition(check(2) == start, "Opacity was not restored")
    }
    let dim = low.filter { $0 < 1 }.count
    print("QA-TIME\t\(pair)\t\(label)\t\(trace.rawValue)\t\(frames)\t\(wall)\t\(cpu)\t\(created)\t\(updates)\t\(revisions)\t\(start.count)\t\(start.first ?? 0)\t\(dim)\t\(low.first ?? 0)")
    fflush(stdout)
}

_ = NSApplication.shared
LoomView.framesIgnoreOcclusion = true
let activity = LoomBenchCounters.holdFullSpeed()
let label = CommandLine.arguments[1], pair = Int(CommandLine.arguments[2])!
for i in Trace.allCases.indices {
    let trace = Trace.allCases[(pair + i) % Trace.allCases.count]
    try autoreleasepool { try measure(trace, label, pair) }
}
ProcessInfo.processInfo.endActivity(activity)
