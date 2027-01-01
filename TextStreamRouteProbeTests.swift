import AppKit
import CLoomMacDisplay
import LoomApp
import LoomCompiler
import LoomCore
import QuartzCore
import XCTest
@_spi(LoomTools) @testable import LoomUI

final class TextStreamRouteProbeTests: XCTestCase {
    private func layers(_ root: CALayer) -> [CALayer] {
        [root] + (root.sublayers ?? []).flatMap(layers)
    }

    private func run(_ kind: String, path: Bool, numeric: Bool = false, reduced: Bool = false) throws {
        let saved = TextLayer.reducesMotion
        TextLayer.reducesMotion = { reduced }
        defer { TextLayer.reducesMotion = saved }
        let route = path ? ".frame(width: 240, height: 180).alongPath(rect: [16, 12, 208, 156], radius: 28, speed: 0)" : ""
        let document = try LoomCompiler.compile("""
            state heroStatus = ""
            ZStack(alignment: .topLeading) {
                Text(heroStatus).font(size: 12, weight: .medium).color("text@0.82").lineLimit(1)\(route).contentTransition("stream").id("hero-status-text")
            }.frame(width: 240, height: 180)
            """, trust: .app)
        let before = numeric ? "Downloading 42 MB, 1:03 left" : "Installing dependencies"
        let next = numeric ? "Downloading 43 MB, 1:02 left" : "Installing the agent"
        for direct in [true, false] {
            var context = LoomUIContext(theme: .light, localize: { $0 })
            context.platform.directPage = direct ? "names" : "off"
            let app = LoomApplicationPage(id: "names", document: document, context: context,
                initialState: ["heroStatus": .string(before)], frame: CGRect(x: 0, y: 0, width: 240, height: 180), trust: .app)
            let host = try XCTUnwrap(app.platformView)
            let window = makeWindow(host, deferred: true)
            defer { app.page?.close(); window.close() }
            XCTAssertEqual(host is LoomMacPageView, direct)
            XCTAssertEqual(app.view != nil, !direct)
            app.startSources()
            host.updateNow()
            try XCTUnwrap(app.page).update(.init(reducedMotion: reduced))
            host.updateNow()
            let root = try XCTUnwrap(host.layer)
            func pixels() throws -> Data {
                app.view?.waitForBackgroundWork()
                app.view?.rustPage?.prepareSnapshot()
                let image = try XCTUnwrap(LoomLayerSnapshot.image(of: root, native: (2, LoomRasterSpace.sRGB)))
                let data = try XCTUnwrap(image.dataProvider?.data as Data?)
                let first = try XCTUnwrap(data.first)
                XCTAssertTrue(data.contains { $0 != first })
                return data
            }
            let start = try pixels()
            let old = layers(root).compactMap { $0 as? TextLayer }.first
            if !direct && path { XCTAssertNotNil(old?.pathLetters) }
            XCTAssertEqual(app.value(of: "heroStatus"), .string(before))
            func change(_ text: String) {
                app.set(["heroStatus": .string(text)])
                host.updateNow()
                XCTAssertEqual(app.value(of: "heroStatus"), .string(text))
            }
            change(next)
            let shown = layers(root)
            let current = shown.compactMap { $0 as? TextLayer }.first
            let pathLetters = current?.pathLetters ?? shown.compactMap { LoomMacKeptPaint($0) as? TextPathLetters }.first
            let cover = shown.compactMap(\.mask).first { $0.name == "loom.stream.cover" }
            let grow = cover?.sublayers?.first?.animation(forKey: "loom.stream.grow") as? CABasicAnimation
            let suffix = shown.first { $0.name == "loom.stream.outgoing" }
            let fades = shown.compactMap { $0.animation(forKey: kCATransition) as? CATransition }.filter { $0.type == .fade }
            let same = old != nil && old === current
            let note = "STREAM-ROUTE \(kind) \(direct ? "direct" : "old")"
            print("\(note) textLayer=\(current != nil) reused=\(same) letters=\(pathLetters?.clusters.count ?? 0) grow=\(grow != nil) outgoing=\(suffix != nil) fades=\(fades.map(\.duration))")
            if path {
                XCTAssertGreaterThan(pathLetters?.clusters.count ?? 0, 0, note)
                if !direct { XCTAssertTrue(same, note) }
            }
            if path && !direct && !reduced && !numeric { XCTAssertNotNil(grow, note) }
            if reduced || numeric {
                XCTAssertNil(cover, note)
                XCTAssertNil(suffix, note)
                if reduced { XCTAssertTrue(fades.isEmpty, note) }
                for fade in fades { XCTAssertEqual(fade.duration, 0.14, accuracy: 0.001, note) }
            } else if cover != nil || suffix != nil {
                let animation = try XCTUnwrap(grow, note)
                let from = try XCTUnwrap(animation.fromValue as? CGFloat, note)
                XCTAssertGreaterThan(from, 0, note)
                if let suffix {
                    let mask = try XCTUnwrap(suffix.mask, note)
                    XCTAssertEqual(mask.frame.minX, try XCTUnwrap(cover).frame.minX + from, accuracy: 0.5, note)
                    XCTAssertEqual(suffix.animation(forKey: "loom.stream.leave")?.duration, 0.12, note)
                } else {
                    XCTAssertTrue(path && !direct, note)
                }
                XCTAssertNotNil(cover?.sublayers?.last?.animation(forKey: "loom.stream.show"), note)
            }
            if !reduced && !numeric { change("Installing plugins") }
            if cover != nil {
                let second = layers(root).compactMap(\.mask).first { $0.name == "loom.stream.cover" }
                XCTAssertNotNil(second, note)
                XCTAssertFalse(second === cover, note)
                XCTAssertNil(suffix?.superlayer, note)
                XCTAssertNil(second?.sublayers?.last?.animation(forKey: "loom.stream.show"), note)
            }
            let deadline = Date().addingTimeInterval(2)
            while layers(root).contains(where: { $0.mask?.name == "loom.stream.cover" }) && Date() < deadline {
                RunLoop.main.run(until: Date().addingTimeInterval(0.01))
            }
            XCTAssertFalse(layers(root).contains { $0.mask?.name == "loom.stream.cover" || $0.name == "loom.stream.outgoing" }, note)
            let end = try pixels()
            XCTAssertNotEqual(start, end, note)
            print("\(note) changedBytes=\(zip(start, end).filter { $0.0 != $0.1 }.count)")
        }
    }

    func testStatus() throws { try run("status", path: false) }
    func testOnPath() throws { try run("path", path: true) }
    func testNumber() throws { try run("number", path: false, numeric: true) }
    func testNumberOnPath() throws { try run("number-path", path: true, numeric: true) }
    func testReduceMotion() throws { try run("reduced", path: true, reduced: true) }
}
