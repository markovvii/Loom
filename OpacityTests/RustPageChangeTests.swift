#if DEBUG && os(macOS)
import AppKit
@testable import LoomCompiler
@testable import LoomCore
@testable import LoomUI
import XCTest
import LoomCoreAnimationCA
import QuartzCore
func makeWindow(_ view: NSView? = nil, frame: NSRect? = nil, style: NSWindow.StyleMask = .borderless, deferred: Bool = false) -> NSWindow {
    NSWindow(view, frame: frame, style: style, deferred: deferred)
}

extension NSWindow {
    convenience init(_ view: NSView? = nil, frame: NSRect? = nil, style: NSWindow.StyleMask = .borderless, deferred: Bool = false) {
        self.init(contentRect: frame ?? view?.frame ?? .zero, styleMask: style, backing: .buffered, defer: deferred)
        isReleasedWhenClosed = false
        setFrameOrigin(NSPoint(x: -32000, y: -32000))
        if let view { contentView = view }
    }
}
func picture(of layer: CALayer, _ frame: CGRect, scale: CGFloat = 2, bytesPerRow: Int = 0) throws -> Data {
    let context = try XCTUnwrap(CGContext(data: nil, width: Int(frame.width * scale), height: Int(frame.height * scale), bitsPerComponent: 8, bytesPerRow: bytesPerRow,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.translateBy(x: -frame.minX * scale, y: frame.maxY * scale)
    context.scaleBy(x: scale, y: -scale)
    layer.render(in: context)
    return try XCTUnwrap(context.makeImage()?.dataProvider?.data as Data?)
}
class EmptyControl: LoomNativeControl {
    let view = NSView()
    let followsAncestorOpacity: Bool
    let followsAncestorMotion: Bool
    let followsAncestorTransforms: Bool

    init(layerBacked: Bool = false, followsOpacity: Bool = false, followsMotion: Bool = false, followsTransforms: Bool = false) {
        followsAncestorOpacity = followsOpacity
        followsAncestorMotion = followsMotion
        followsAncestorTransforms = followsTransforms
        if layerBacked { view.wantsLayer = true }
    }

    func update(_ element: Element, theme: LoomTheme, animated: Bool) {}
}
final class RustPageChangeTests: XCTestCase {
    override func invokeTest() { withRustUI { super.invokeTest() } }

    private var windows: [NSWindow] = []
    private func makeHostedView(_ source: String, state: [String: Value], size: CGSize, configure: (LoomView) -> Void = { _ in }, native: LoomUIContext? = nil, images: LoomImageSource? = nil, media: LoomNativeControlFactory? = nil, layers: LoomHostedLayerFactory? = nil) throws -> (LoomView, NSWindow) {
        let view = LoomView(document: try LoomCompiler.compile(source), theme: .light, initialState: state, frame: CGRect(origin: .zero, size: size), native: native, images: images, media: media, layers: layers, trust: .app, rendersInitially: false)
        configure(view); let window = makeWindow(view); window.orderFrontRegardless(); windows.append(window)
        view.updateNow(); flush(view); return (view, window)
    }
    private func flush(_ view: LoomView) { view.rustPage?.flushPendingSync(); view.layer?.sublayers?.forEach { $0.layoutIfNeeded() }; CATransaction.flush() }
    private func scrollAndFlush(_ view: LoomView, _ element: Element, to offset: CGFloat) { view.scroll(element, toOffset: offset, animated: false); flush(view) }
    private func realizedCount(in view: LoomView) -> Int { view.runtime.lazyForEaches.reduce(0) { $0 + ($1.lazyRows?.compactMap { $0 }.count ?? 0) } }
    private func withRustUI<T>(_ isOn: Bool = true, _ body: () throws -> T) rethrows -> T {
        let _ = loomRustControls, wasOn = LoomRustPage.isOn, oldUI = getenv("TG_RUST_UI").map { String(cString: $0) }
        setenv("TG_RUST_UI", isOn ? "1" : "0", 1); LoomRustPage.isOn = isOn
        defer { LoomRustPage.isOn = wasOn; if let oldUI { setenv("TG_RUST_UI", oldUI, 1) } else { unsetenv("TG_RUST_UI") } }
        defer { windows.reversed().forEach { $0.close() }; windows.removeAll() }
        return try body()
    }
    private func forEachDisplay(_ body: (Bool) throws -> Void) throws { try withRustUI { try body(true) } }
    func testConditionalMediaOnlyNeedsAHostWhenItsRustRowAppears() throws {
        let source = "state ready = false\nstate shown = false\nScrollView { List(spacing: 0) { for i in range(200) key i { ZStack { if shown && i == 5 { Media(ready ? \"test\" : \"next\").frame(width: 70, height: 30).id(\"slot\") } }.frame(height: 40).fillWidth() }.rowHeight(40) } }"
        var available = true, ready: Value?
        let (view, _) = try makeHostedView(source, state: [:], size: CGSize(width: 200, height: 120), media: { _, _ in available ? EmptyControl() : nil })
        view.onUpdate = { [weak view] _ in ready = view?.value(of: "ready") }
        view.set("ready", .bool(true)); view.updateNow(); flush(view)
        XCTAssertEqual(ready, .bool(true))
        let scroll = try XCTUnwrap(view.firstScroll()); scrollAndFlush(view, scroll, to: 200)
        XCTAssertTrue(view.rustDeferredLayout); XCTAssertEqual(realizedCount(in: view), 0)
        func show(_ value: Bool) { view.publish("shown", .bool(value)); view.updateNow(); flush(view) }
        show(true)
        XCTAssertEqual(view.natives.values.first?.view.frame.size, CGSize(width: 70, height: 30)); XCTAssertTrue(view.rustDeferredLayout); XCTAssertEqual(realizedCount(in: view), 0)
        let control = try XCTUnwrap(view.natives.values.first), slot = try XCTUnwrap(view.element(id: "slot"))
        view.publish("ready", .bool(false)); view.updateNow(); flush(view)
        XCTAssertTrue(view.natives.values.first === control); XCTAssertEqual(view.controlElements.values.first?.style.image, "next")
        XCTAssertTrue(view.nativeView(for: slot) === control.view)
        scrollAndFlush(view, scroll, to: 180)
        XCTAssertEqual(view.natives.values.first?.view.frame.minY, 25); XCTAssertEqual(realizedCount(in: view), 0)
        show(false); XCTAssertTrue(view.natives.isEmpty); XCTAssertNil(view.nativeView(for: slot))
        view.updateNow(); flush(view); XCTAssertTrue(view.rustDeferredLayout)
        available = false; show(true); XCTAssertTrue(view.natives.isEmpty)
        available = true; view.updateNow(); flush(view)
        XCTAssertEqual(view.natives.values.first?.view.frame.minY, 25)
    }
    func testAViewOfTheAppTakesItsOwnOpacityOnceAsInSwift() throws {
        final class Icon: EmptyControl { override func update(_ element: Element, theme: LoomTheme, animated: Bool) { view.alphaValue = element.style.opacity } }
        let source = "state volume = 1.0\nZStack { ZStack { Media(\"on\").opacity(volume > 0 ? 1 : 0)\nMedia(\"off\").opacity(volume > 0 ? 0 : 1) }.opacity(0.5) }.frame(width: 60, height: 60)"
        try withPageDisplay(trial: true) { rust in
            for follows in [false, true] {
                let icons = ["on", "off"].map { ($0, Icon(layerBacked: true, followsOpacity: follows)) }
                let (view, _) = try makeHostedView(source, state: [:], size: CGSize(width: 60, height: 60), media: { e, _ in icons.first { $0.0 == e.style.image }?.1 })
                for volume in [1.0, 0, 1] {
                    view.publish("volume", .double(volume)); view.updateNow(); flush(view); XCTAssertEqual(view.rustDeferredLayout, rust)
                    XCTAssertEqual(icons.map { $0.1.view.layer?.opacity }, [volume, 1 - volume].map { Float($0 * (follows ? 0.5 : 1)) }, "rust \(rust) \(follows) \(volume)")
                }
            }
        }
    }
    private func withPageDisplay(trial: Bool = false, _ body: (Bool) throws -> Void) throws {
        let wasIgnoring = LoomView.framesIgnoreOcclusion
        LoomView.framesIgnoreOcclusion = true
        let wasTrial = LoomSwiftTrial.enabled
        defer { LoomView.framesIgnoreOcclusion = wasIgnoring; LoomSwiftTrial.enabled = wasTrial }
        if trial { LoomSwiftTrial.enabled = true }
        try forEachDisplay(body)
    }
    func testQAListOpacityOwn() throws { try checkListMedia(follows: false, group: 1, levels: [1, 0.5, 0, 1]) }
    func testQAListOpacityIndependent() throws { try checkListMedia(follows: false, group: 0.5, levels: [1, 0.5]) }
    func testQAListOpacityParent() throws { try checkListMedia(follows: true, group: 0.5, levels: [1]) }
    func testQAListOpacityProduct() throws { try checkListMedia(follows: true, group: 0.5, levels: [0.5]) }

    private func checkListMedia(follows: Bool, group: Double, levels: [Double]) throws {
        final class Icon: EmptyControl {
            var received: CGFloat = -1
            override func update(_ element: Element, theme: LoomTheme, animated: Bool) {
                received = element.style.opacity
                view.layer?.backgroundColor = NSColor.red.cgColor
                view.alphaValue = received
            }
        }
        let icon = #"ZStack { Media("sample").frame(width: 64, height: 24).opacity(amount).id("slot") }.frame(width: 64, height: 24).opacity(groupAlpha)"#
        let row = "ZStack { if shown && i == 5 { \(icon) } }.frame(height: 40).fillWidth()"
        let size = CGSize(width: 192, height: 120)
        var plain: [Int] = []
        for rows in [false, true] {
            let body = rows ? "ScrollView { List(spacing: 0) { for i in range(200) key i { \(row) }.rowHeight(40) } }"
                            : "ZStack { if shown { \(icon) } }.fillWidth().fillHeight()"
            let source = "state shown = false\nstate amount = 1.0\nstate groupAlpha = 1.0\n" + body
            let (page, _) = try makeHostedView(source, state: ["amount": .double(levels[0]), "groupAlpha": .double(group)], size: size, media: { _, _ in
                Icon(layerBacked: true, followsOpacity: follows)
            })
            if rows { scrollAndFlush(page, try XCTUnwrap(page.firstScroll()), to: 200) }
            func change(_ key: String, _ value: Value) {
                page.publish(key, value)
                page.updateNow()
                flush(page)
            }
            change("shown", .bool(true))
            for (step, amount) in (levels + [0.5]).enumerated() {
                if step == levels.count {
                    change("shown", .bool(false))
                    XCTAssertTrue(page.natives.isEmpty)
                    change("amount", .double(amount))
                    change("shown", .bool(true))
                } else if step != 0 {
                    change("amount", .double(amount))
                }
                let expected = Float(amount * (follows ? group : 1))
                let tag = "rows=\(rows) follow=\(follows) group=\(group) step=\(step) own=\(amount)"
                XCTAssertTrue(page.rustPage?.isLive == true && page.rustDeferredLayout, tag)
                if rows { XCTAssertEqual(realizedCount(in: page), 0, tag) }
                let bytes = try LoomUITests.picture(of: XCTUnwrap(page.layer), page.bounds, scale: 1, bytesPerRow: Int(size.width) * 4)
                var red = 0, intensity = 0
                for i in stride(from: 0, to: bytes.count, by: 4) where bytes[i] > bytes[i + 1] {
                    red += 1
                    intensity += Int(bytes[i]) - Int(bytes[i + 1])
                }
                if !rows { plain.append(intensity) }
                let delta = intensity - plain[step]
                let live = page.natives.values.first as? Icon
                let layer = live?.view.layer?.opacity ?? -1
                let media = page.controlElements.values.first { $0.kind == .media }
                let field = media.flatMap { page.rustPage?.inputLayer($0) }
                print("QA-LIST \(tag) expected=\(expected) received=\(live?.received ?? -1) layer=\(layer) field=\(field?.opacity ?? -1) parent=\(media?.parent != nil) red=\(red) intensity=\(intensity) delta=\(delta)")
                XCTAssertEqual(intensity > 0, expected > 0, tag)
                XCTAssertEqual(delta, 0, tag)
                if amount == 0 && live == nil { continue }
                let item = try XCTUnwrap(live, tag)
                XCTAssertEqual(page.rustMediaSlots, !rows, tag)
                XCTAssertEqual(page.natives.count, 1, tag)
                XCTAssertNotNil(item.view.window, tag)
                XCTAssertEqual(item.view.frame.size, CGSize(width: 64, height: 24), tag)
                if !follows { XCTAssertEqual(item.received, CGFloat(amount), tag) }
                XCTAssertEqual(layer, expected, tag)
            }
        }
    }

}
#endif
#if DEBUG && os(macOS)
import Darwin

private final class PixelCanvas: NSView {
    override var isFlipped: Bool { true }
}

private final class PixelIcon: EmptyControl {
    private(set) var supplied: CGFloat?
    override func update(_ element: Element, theme: LoomTheme, animated: Bool) {
        supplied = element.style.opacity
        view.layer?.backgroundColor = NSColor.red.cgColor
        view.alphaValue = element.style.opacity
    }
}

private final class PixelLayer: LoomHostedLayer {
    let layer = CALayer()
    var supplied: [CGFloat] = []
    func update(_ element: Element, size: CGSize, scale: CGFloat, space: CGColorSpace, theme: LoomTheme) {
        supplied.append(element.style.opacity)
        layer.backgroundColor = NSColor.red.cgColor
    }
}

extension RustPageChangeTests {
    func testQAPixelsNewsReader() throws { try compareMedia("reader", follows: true) }
    func testQAPixelsIndependent() throws { try compareMedia("independent", follows: false) }
    func testQAPixelsHostedLayers() throws {
        try compareMedia("hosted", follows: false, layerName: "peerHeader:profilePattern")
        try compareMedia("prefixed", follows: false, layerName: "layer:photo")
    }

    private func compareMedia(_ name: String, follows: Bool, layerName: String? = nil) throws {
        let size = CGSize(width: 192, height: 120)
        let icon = follows ? CGSize(width: 16, height: 16) : CGSize(width: 64, height: 24)
        let source = layerName ?? (follows ? "peerStatus:42" : "sample")
        let root = PixelCanvas(frame: CGRect(origin: .zero, size: size))
        root.wantsLayer = true
        let box = NSView(frame: CGRect(x: (size.width - icon.width) / 2, y: (size.height - icon.height) / 2, width: icon.width, height: icon.height))
        box.wantsLayer = true
        root.addSubview(box)
        let referenceWindow = makeWindow(root)
        referenceWindow.orderFrontRegardless()
        defer { referenceWindow.close() }
        box.layer?.backgroundColor = NSColor.red.cgColor

        let state = """
        state amount = 1.0
        state shown = false
        state drag = nil
        on newsDrag(key, phase, progress, velocity, translation) {
            if phase == "began" || phase == "changed" {
                drag = ["key": key, "progress": min(0, progress)]
            }
        }
        """
        let slot = """
        ZStack {
            let dragged = drag != nil && drag.key == 9 ? drag.progress : 0
            let hiding = dragged < 0 ? min(1, -dragged / 0.2) : 0
            ZStack {
                Media("\(source)").frame(width: \(Int(icon.width)), height: \(Int(icon.height))).opacity(amount).id("badge")
            }.frame(width: \(Int(icon.width)), height: \(Int(icon.height))).opacity(max(0, 1 - hiding / 0.55))
        }.frame(height: 40).fillWidth()
        """
        let hosted = PixelLayer()
        func open(rows: Bool) throws -> LoomView {
            let body = rows
                ? "ScrollView { List(spacing: 0) { for i in range(200) key i { ZStack { if shown && i == 5 { \(slot) } }.frame(height: 40).fillWidth() }.rowHeight(40) } }"
                : "ZStack { if shown { \(slot) } }.fillWidth().fillHeight()"
            let (page, _) = try makeHostedView(state + "\n" + body, state: [:], size: size, configure: { $0.backgroundToken = "clear" }, media: { _, _ in
                PixelIcon(layerBacked: true, followsOpacity: follows)
            }, layers: { _ in layerName == nil ? nil : hosted })
            if rows { scrollAndFlush(page, try XCTUnwrap(page.firstScroll()), to: 160) }
            page.publish("shown", .bool(true))
            page.updateNow()
            flush(page)
            return page
        }
        let list = try open(rows: true)
        let ordinary = layerName == nil ? try open(rows: false) : nil
        let scroll = try XCTUnwrap(list.firstScroll())
        let pages = [ordinary, list].compactMap { $0 }
        let output = URL(fileURLWithPath: try XCTUnwrap(ProcessInfo.processInfo.environment["QA_PIXEL_DIR"]), isDirectory: true)

        func check(_ step: String, _ amount: Double, _ parent: Double, moved: Bool = false) throws {
            let expected = CGFloat(amount * (follows || layerName != nil ? parent : 1))
            box.alphaValue = expected
            box.setFrameOrigin(CGPoint(x: (size.width - icon.width) / 2, y: (size.height - icon.height) / 2 - (moved ? 20 : 0)))
            CATransaction.flush()
            let tag = "\(name)-\(step)"
            XCTAssertEqual(realizedCount(in: list), 0, tag)
            XCTAssertTrue(list.hostsPageMedia && !list.rustMediaSlots, tag)
            for page in pages where !moved || page === list {
                XCTAssertTrue(page.rustPage?.isLive == true && page.rustDeferredLayout, tag)
                if layerName != nil {
                    XCTAssertTrue(page.natives.isEmpty, tag)
                    XCTAssertNotNil(hosted.layer.superlayer, tag)
                    XCTAssertFalse(hosted.supplied.isEmpty, tag)
                    XCTAssertTrue(hosted.supplied.allSatisfy { $0 == 1 }, "\(tag) \(hosted.supplied)")
                } else if amount != 0 {
                    XCTAssertEqual(page.rustMediaSlots, page !== list, tag)
                    XCTAssertEqual(page.natives.count, 1, tag)
                    let control = try XCTUnwrap(page.natives.values.first as? PixelIcon, tag)
                    XCTAssertNotNil(control.view.window, tag)
                    XCTAssertEqual(control.view.frame, box.frame, tag)
                    XCTAssertEqual(control.supplied, CGFloat(amount), tag)
                    XCTAssertEqual(control.view.layer?.opacity, Float(expected), tag)
                }
            }
            for scale in [1, 2] {
                let w = Int(size.width) * scale, h = Int(size.height) * scale
                func capture(_ view: NSView, _ label: String) throws -> Data {
                    let bytes = try LoomUITests.picture(of: XCTUnwrap(view.layer), view.bounds, scale: CGFloat(scale), bytesPerRow: w * 4)
                    let provider = try XCTUnwrap(CGDataProvider(data: bytes as CFData))
                    let image = try XCTUnwrap(CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                        space: XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                        provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
                    let png = try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
                    try png.write(to: output.appendingPathComponent("\(tag)-\(scale)x-\(label).png"))
                    return bytes
                }
                let reference = try capture(root, "appkit")
                let red = stride(from: 0, to: reference.count, by: 4).filter { reference[$0] > reference[$0 + 1] }.count
                XCTAssertEqual(red, expected == 0 ? 0 : Int(icon.width * icon.height) * scale * scale, tag)
                for page in pages where !moved || page === list {
                    let label = page === list ? "list" : "ordinary"
                    let image = try capture(page, label)
                    var difference = 0
                    if reference != image {
                        for i in stride(from: 0, to: reference.count, by: 4) {
                            if reference[i] != image[i] || reference[i+1] != image[i+1] || reference[i+2] != image[i+2] || reference[i+3] != image[i+3] { difference += 1 }
                        }
                    }
                    print("QA-RGBA \(tag) scale=\(scale) path=\(label) own=\(amount) parent=\(parent) expected=\(expected) red=\(red) different=\(difference)")
                    fflush(stdout)
                    XCTAssertEqual(difference, 0, "\(tag) \(label) @\(scale)x")
                }
            }
        }
        func change(_ key: String, _ value: Value) {
            for page in pages { page.publish(key, value); page.updateNow(); flush(page) }
        }
        func swipe(_ progress: Double) {
            for page in pages {
                XCTAssertTrue(page.handle("newsDrag", [.int(9), .string("changed"), .double(progress), .int(0), .double(progress * 600)]))
                page.updateNow()
                flush(page)
            }
        }
        try check("opaque", 1, 1)
        swipe(-0.055)
        try check("swipe", 1, 0.5)
        change("amount", .double(0.5))
        try check("product", 0.5, 0.5)
        scrollAndFlush(list, scroll, to: 180)
        try check("scroll", 0.5, 0.5, moved: true)
        scrollAndFlush(list, scroll, to: 3200)
        scrollAndFlush(list, scroll, to: 160)
        try check("return", 0.5, 0.5)
        swipe(0)
        try check("own", 0.5, 1)
        change("shown", .bool(false))
        for page in pages { XCTAssertTrue(page.natives.isEmpty) }
        change("shown", .bool(true))
        try check("remount", 0.5, 1)
        if layerName == nil {
            change("amount", .double(0))
            try check("hidden", 0, 1)
        }
        change("amount", .double(1))
        try check("restored", 1, 1)
    }
}
#endif

#if DEBUG && os(macOS)
extension RustPageChangeTests {
    private func set(_ name: String, _ value: Value, in view: LoomView) { view.runtime.set(name, value); view.updateNow(); flush(view) }
    func testQAPixelsUpdatedControl() throws {
        let source = "state ready = false\nstate shown = false\nstate dimmed = true\nScrollView { List(spacing: 0) { for i in range(200) key i { ZStack { if shown && i == 5 { Media(ready ? \"test\" : \"next\").frame(width: 70, height: 30).opacity(ready ? 1 : 0.5).id(\"slot\") } }.opacity(ready || !dimmed ? 1 : 0.5).frame(height: 40).fillWidth() }.rowHeight(40) } }"
        var available = true, ready: Value?
        let (view, _) = try makeHostedView(source, state: [:], size: CGSize(width: 200, height: 120), media: { _, _ in available ? EmptyControl(layerBacked: true, followsOpacity: true) : nil })
        view.onUpdate = { [weak view] _ in ready = view?.value(of: "ready") }
        view.set("ready", .bool(true)); view.updateNow(); flush(view)
        XCTAssertEqual(ready, .bool(true))
        let scroll = try XCTUnwrap(view.firstScroll()); scrollAndFlush(view, scroll, to: 200)
        XCTAssertTrue(view.rustDeferredLayout); XCTAssertEqual(realizedCount(in: view), 0)
        set("shown", .bool(true), in: view)
        XCTAssertEqual(view.natives.values.first?.view.frame.size, CGSize(width: 70, height: 30)); XCTAssertTrue(view.rustDeferredLayout); XCTAssertEqual(realizedCount(in: view), 0)
        let control = try XCTUnwrap(view.natives.values.first), slot = try XCTUnwrap(view.element(id: "slot"))
        view.publish("ready", .bool(false)); view.updateNow(); flush(view)
        XCTAssertTrue(view.natives.values.first === control); XCTAssertEqual(view.controlElements.values.first?.style.image, "next")
        XCTAssertTrue(view.nativeView(for: slot) === control.view)
        XCTAssertEqual(control.view.layer?.opacity, 0.25)
        set("dimmed", .bool(false), in: view)
        XCTAssertTrue(view.natives.values.first === control)
        XCTAssertEqual(control.view.layer?.opacity, 0.5)
        scrollAndFlush(view, scroll, to: 180)
        XCTAssertEqual(view.natives.values.first?.view.frame.minY, 25); XCTAssertEqual(realizedCount(in: view), 0)
        set("shown", .bool(false), in: view); XCTAssertTrue(view.natives.isEmpty); XCTAssertNil(view.nativeView(for: slot))
        view.updateNow(); flush(view); XCTAssertTrue(view.rustDeferredLayout)
        available = false; set("shown", .bool(true), in: view); XCTAssertTrue(view.natives.isEmpty)
        available = true; view.updateNow(); flush(view)
        XCTAssertEqual(view.natives.values.first?.view.frame.minY, 25)
    }
}
#endif
#if DEBUG && os(macOS)
extension RustPageChangeTests {
    private enum OverlapMode: String { case follows, independent, hosted }

    func testQAOverlapFollows() throws { try checkOverlap(.follows) }
    func testQAOverlapIndependent() throws { try checkOverlap(.independent) }
    func testQAOverlapHosted() throws { try checkOverlap(.hosted) }

    private func checkOverlap(_ mode: OverlapMode) throws {
        let size = CGSize(width: 192, height: 120)
        let source = mode == .hosted ? "peerHeader:profilePattern" : "peerStatus:42"
        let state = """
        state shown = false
        state amount = 1.0
        state groupAlpha = 1.0
        """
        let slot = """
        ZStack {
            Rect().fill("#0000ff").frame(width: 80, height: 32)
            Media("\(source)").frame(width: 64, height: 24).opacity(amount).id("badge")
        }.frame(width: 80, height: 32).opacity(groupAlpha)
        """
        func open(rows: Bool) throws -> (view: LoomView, host: PixelLayer) {
            let item = "ZStack { if shown\(rows ? " && i == 5" : "") { \(slot) } }.frame(height: 40).fillWidth()"
            let body = rows
                ? "ScrollView { List(spacing: 0) { for i in range(200) key i { \(item) }.rowHeight(40) } }"
                : "ZStack { \(item) }.fillWidth().fillHeight()"
            let host = PixelLayer()
            let (page, _) = try makeHostedView(state + "\n" + body, state: [:], size: size, configure: { $0.backgroundToken = "clear" }, media: { _, _ in
                mode == .hosted ? nil : PixelIcon(layerBacked: true, followsOpacity: mode == .follows)
            }, layers: { _ in mode == .hosted ? host : nil })
            if rows { scrollAndFlush(page, try XCTUnwrap(page.firstScroll()), to: 160) }
            page.publish("shown", .bool(true))
            page.updateNow()
            flush(page)
            return (page, host)
        }
        let plain = try open(rows: false)
        let list = try open(rows: true)
        let root = PixelCanvas(frame: CGRect(origin: .zero, size: size))
        let group = PixelCanvas(frame: CGRect(x: 56, y: 44, width: 80, height: 32))
        let blue = NSView(frame: group.bounds)
        let red = NSView(frame: CGRect(x: 8, y: 4, width: 64, height: 24))
        for view in [root, group, blue, red] { view.wantsLayer = true }
        root.addSubview(group)
        group.addSubview(blue)
        group.addSubview(red)
        let window = makeWindow(root)
        window.orderFrontRegardless()
        defer { window.close() }
        group.layer?.allowsGroupOpacity = true
        blue.layer?.backgroundColor = CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1)
        red.layer?.backgroundColor = NSColor.red.cgColor
        let output = ProcessInfo.processInfo.environment["QA_OVERLAP_DIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        if let output { try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true) }

        func check(_ step: String, own: Double, parent: Double) throws {
            let tag = "\(mode.rawValue)-\(step)"
            XCTAssertTrue(list.view.hostsPageMedia && !list.view.rustMediaSlots, tag)
            XCTAssertEqual(realizedCount(in: list.view), 0, tag)
            for (page, host) in [plain, list] {
                XCTAssertTrue(page.rustPage?.isLive == true && page.rustDeferredLayout, tag)
                if mode == .hosted {
                    XCTAssertTrue(page.natives.isEmpty, tag)
                    XCTAssertNotNil(host.layer.superlayer, tag)
                    XCTAssertFalse(host.supplied.isEmpty, tag)
                    XCTAssertTrue(host.supplied.allSatisfy { $0 == 1 }, tag)
                } else {
                    XCTAssertEqual(page.rustMediaSlots, page === plain.view, tag)
                    XCTAssertEqual(page.natives.count, 1, tag)
                    let control = try XCTUnwrap(page.natives.values.first as? PixelIcon, tag)
                    XCTAssertEqual(control.supplied, CGFloat(own), tag)
                    XCTAssertEqual(control.view.layer?.opacity, Float(own * (mode == .follows ? parent : 1)), tag)
                    XCTAssertEqual(control.view.frame, CGRect(x: 64, y: 48, width: 64, height: 24), tag)
                }
            }
            group.alphaValue = CGFloat(parent)
            red.alphaValue = CGFloat(own)
            CATransaction.flush()
            for scale in [1, 2] {
                let w = Int(size.width) * scale, h = Int(size.height) * scale
                func capture(_ view: NSView, _ label: String) throws -> Data {
                    let bytes = try LoomUITests.picture(of: XCTUnwrap(view.layer), view.bounds, scale: CGFloat(scale), bytesPerRow: w * 4)
                    XCTAssertEqual(bytes.count, w * h * 4, tag)
                    if let output {
                        let image = try XCTUnwrap(CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                            space: XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                            provider: XCTUnwrap(CGDataProvider(data: bytes as CFData)), decode: nil, shouldInterpolate: false, intent: .defaultIntent))
                        let png = try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
                        try png.write(to: output.appendingPathComponent("overlap-\(tag)-\(scale)x-\(label).png"))
                    }
                    return bytes
                }
                func difference(_ a: Data, _ b: Data) -> Int {
                    if a == b { return 0 }
                    var count = 0
                    for i in stride(from: 0, to: a.count, by: 4) {
                        if a[i] != b[i] || a[i+1] != b[i+1] || a[i+2] != b[i+2] || a[i+3] != b[i+3] { count += 1 }
                    }
                    return count
                }
                let ordinary = try capture(plain.view, "ordinary")
                let rows = try capture(list.view, "list")
                let appkit = try capture(root, "appkit-group")
                let center = (60 * w + 96) * scale * 4, edge = (60 * w + 60) * scale * 4
                XCTAssertGreaterThan(ordinary[center], 0, tag)
                XCTAssertGreaterThan(ordinary[edge + 2], ordinary[edge], tag)
                let delta = difference(rows, ordinary)
                let label = "\(tag) scale=\(scale) own=\(own) parent=\(parent)"
                func rgba(_ bytes: Data) -> [UInt8] { Array(bytes[center..<(center + 4)]) }
                print("QA-OVERLAP \(label) ordinary=\(rgba(ordinary)) list=\(rgba(rows)) different=\(delta)")
                print("QA-OVERLAP-GROUP \(label) appkit=\(rgba(appkit)) ordinaryDiff=\(difference(ordinary, appkit)) listDiff=\(difference(rows, appkit))")
                fflush(stdout)
                XCTAssertEqual(delta, 0, label)
            }
        }
        func change(_ key: String, _ amount: Double) {
            for page in [plain.view, list.view] {
                page.publish(key, .double(amount))
                page.updateNow()
                flush(page)
            }
        }
        try check("opaque", own: 1, parent: 1)
        change("groupAlpha", 0.5)
        try check("parent", own: 1, parent: 0.5)
        change("amount", 0.5)
        try check("product", own: 0.5, parent: 0.5)
        let scroll = try XCTUnwrap(list.view.firstScroll())
        scrollAndFlush(list.view, scroll, to: 3200)
        scrollAndFlush(list.view, scroll, to: 160)
        try check("return", own: 0.5, parent: 0.5)
    }
}
#endif
#if DEBUG && os(macOS)
extension RustPageChangeTests {
    func testQA29ReciprocalMediaFade() throws {
        let state = """
        state shown = false
        state swapped = false
        """
        let slot = """
        ZStack {
            ZStack {
                Media("badge").frame(width: 64, height: 24).opacity(swapped ? 0.5 : 1)
                    .animation(duration: 1, curve: "linear").id("badge")
            }.frame(width: 64, height: 24).opacity(swapped ? 1 : 0.5)
                .animation(duration: 1, curve: "linear")
        }.frame(width: 64, height: 24).opacity(0.5)
        """
        for follows in [true, false] {
            let start = Date().timeIntervalSince1970
            var now = start
            func open(rows: Bool) throws -> (LoomView, PixelIcon) {
                let icon = PixelIcon(layerBacked: true, followsOpacity: follows)
                let item = "ZStack { if shown\(rows ? " && i == 5" : "") { \(slot) } }.frame(height: 40).fillWidth()"
                let body = rows
                    ? "ScrollView { List(spacing: 0) { for i in range(200) key i { \(item) }.rowHeight(40) } }"
                    : "ZStack { \(item) }.fillWidth().fillHeight()"
                let (view, _) = try makeHostedView(state + "\n" + body, state: [:], size: CGSize(width: 192, height: 120), media: { _, _ in icon })
                let page = try XCTUnwrap(view.rustPage)
                page.clock = { now }
                page.reducesMotion = false
                if rows { scrollAndFlush(view, try XCTUnwrap(view.firstScroll()), to: 160) }
                set("shown", .bool(true), in: view)
                return (view, icon)
            }
            let (plain, reference) = try open(rows: false)
            let (list, badge) = try open(rows: true)
            let pages = [plain, list]
            func tick(_ seconds: Double) {
                now = start + seconds
                for page in pages { page.rustPage?.showRoutesAgain(); page.rustPage?.sync(.motion); flush(page) }
            }
            func check(_ step: String) throws -> Float {
                let tag = "reciprocal follows=\(follows) step=\(step)"
                XCTAssertTrue(plain.rustMediaSlots && list.hostsPageMedia && !list.rustMediaSlots, tag)
                XCTAssertTrue(pages.allSatisfy { $0.rustDeferredLayout && $0.rustPage?.isLive == true }, tag)
                XCTAssertEqual(realizedCount(in: list), 0, tag)
                XCTAssertTrue(plain.natives.values.first === reference && list.natives.values.first === badge, tag)
                let a = try XCTUnwrap(reference.view.layer?.opacity, tag)
                let b = try XCTUnwrap(badge.view.layer?.opacity, tag)
                let own = try XCTUnwrap(reference.supplied, tag)
                let received = try XCTUnwrap(badge.supplied, tag)
                print("QA-29-FADE \(tag) ordinary=\(a) list=\(b) ordinaryOwn=\(own) listOwn=\(received)")
                XCTAssertEqual(b, a, accuracy: 0.0001, tag)
                XCTAssertEqual(received, own, accuracy: 0.0001, tag)
                return a
            }
            tick(2)
            XCTAssertEqual(try check("initial"), follows ? 0.25 : 1, accuracy: 0.0001)
            for page in pages { set("swapped", .bool(true), in: page) }
            var peak: Float = 0
            for time in [0.0, 0.25, 0.5, 0.75, 1.25] {
                tick(2 + time)
                peak = max(peak, try check("t=\(time)"))
            }
            if follows { XCTAssertGreaterThan(peak, 0.26, "Ordinary Media must show an intermediate value") }
            for page in pages { set("shown", .bool(false), in: page); XCTAssertTrue(page.natives.isEmpty) }
            for page in pages { set("shown", .bool(true), in: page) }
            tick(5)
            XCTAssertEqual(try check("reused"), follows ? 0.25 : 0.5, accuracy: 0.0001)
        }
    }
}
#endif

#if DEBUG && os(macOS)
extension RustPageChangeTests {
    func testQA29OwnMediaFade() throws {
        let state = """
        state shown = false
        state swapped = false
        """
        let slot = """
        ZStack {
            ZStack {
                Media("badge").frame(width: 64, height: 24).opacity(swapped ? 0.5 : 1)
                    .animation(duration: 1, curve: "linear").id("badge")
            }.frame(width: 64, height: 24).opacity(0.5)
                .animation(duration: 1, curve: "linear")
        }.frame(width: 64, height: 24).opacity(0.5)
        """
        for follows in [true, false] {
            let start = Date().timeIntervalSince1970
            var now = start
            func open(rows: Bool) throws -> (LoomView, PixelIcon) {
                let icon = PixelIcon(layerBacked: true, followsOpacity: follows)
                let item = "ZStack { if shown\(rows ? " && i == 5" : "") { \(slot) } }.frame(height: 40).fillWidth()"
                let body = rows
                    ? "ScrollView { List(spacing: 0) { for i in range(200) key i { \(item) }.rowHeight(40) } }"
                    : "ZStack { \(item) }.fillWidth().fillHeight()"
                let (view, _) = try makeHostedView(state + "\n" + body, state: [:], size: CGSize(width: 192, height: 120), media: { _, _ in icon })
                let page = try XCTUnwrap(view.rustPage)
                page.clock = { now }
                page.reducesMotion = false
                if rows { scrollAndFlush(view, try XCTUnwrap(view.firstScroll()), to: 160) }
                set("shown", .bool(true), in: view)
                return (view, icon)
            }
            let (plain, reference) = try open(rows: false)
            let (list, badge) = try open(rows: true)
            let pages = [plain, list]
            func tick(_ seconds: Double) {
                now = start + seconds
                for page in pages { page.rustPage?.showRoutesAgain(); page.rustPage?.sync(.motion); flush(page) }
            }
            func check(_ step: String) throws -> Float {
                let tag = "own follows=\(follows) step=\(step)"
                XCTAssertTrue(plain.rustMediaSlots && list.hostsPageMedia && !list.rustMediaSlots, tag)
                XCTAssertTrue(pages.allSatisfy { $0.rustDeferredLayout && $0.rustPage?.isLive == true }, tag)
                XCTAssertEqual(realizedCount(in: list), 0, tag)
                XCTAssertTrue(plain.natives.values.first === reference && list.natives.values.first === badge, tag)
                let a = try XCTUnwrap(reference.view.layer?.opacity, tag)
                let b = try XCTUnwrap(badge.view.layer?.opacity, tag)
                let own = try XCTUnwrap(reference.supplied, tag)
                let received = try XCTUnwrap(badge.supplied, tag)
                print("QA-29-FADE \(tag) ordinary=\(a) list=\(b) ordinaryOwn=\(own) listOwn=\(received)")
                XCTAssertEqual(b, a, accuracy: 0.0001, tag)
                XCTAssertEqual(received, own, accuracy: 0.0001, tag)
                return a
            }
            tick(2)
            XCTAssertEqual(try check("initial"), follows ? 0.25 : 1, accuracy: 0.0001)
            for page in pages { set("swapped", .bool(true), in: page) }
            var peak: Float = 0
            for time in [0.0, 0.25, 0.5, 0.75, 1.25] {
                tick(2 + time)
                peak = max(peak, try check("t=\(time)"))
            }
            
            for page in pages { set("shown", .bool(false), in: page); XCTAssertTrue(page.natives.isEmpty) }
            for page in pages { set("shown", .bool(true), in: page) }
            tick(5)
            XCTAssertEqual(try check("reused"), follows ? 0.125 : 0.5, accuracy: 0.0001)
        }
    }
}
#endif

#if DEBUG && os(macOS)
extension RustPageChangeTests {
    func testQA29ParentMediaFade() throws {
        let state = """
        state shown = false
        state swapped = false
        """
        let slot = """
        ZStack {
            ZStack {
                Media("badge").frame(width: 64, height: 24).opacity(1)
                    .animation(duration: 1, curve: "linear").id("badge")
            }.frame(width: 64, height: 24).opacity(swapped ? 1 : 0.5)
                .animation(duration: 1, curve: "linear")
        }.frame(width: 64, height: 24).opacity(0.5)
        """
        for follows in [true, false] {
            let start = Date().timeIntervalSince1970
            var now = start
            func open(rows: Bool) throws -> (LoomView, PixelIcon) {
                let icon = PixelIcon(layerBacked: true, followsOpacity: follows)
                let item = "ZStack { if shown\(rows ? " && i == 5" : "") { \(slot) } }.frame(height: 40).fillWidth()"
                let body = rows
                    ? "ScrollView { List(spacing: 0) { for i in range(200) key i { \(item) }.rowHeight(40) } }"
                    : "ZStack { \(item) }.fillWidth().fillHeight()"
                let (view, _) = try makeHostedView(state + "\n" + body, state: [:], size: CGSize(width: 192, height: 120), media: { _, _ in icon })
                let page = try XCTUnwrap(view.rustPage)
                page.clock = { now }
                page.reducesMotion = false
                if rows { scrollAndFlush(view, try XCTUnwrap(view.firstScroll()), to: 160) }
                set("shown", .bool(true), in: view)
                return (view, icon)
            }
            let (plain, reference) = try open(rows: false)
            let (list, badge) = try open(rows: true)
            let pages = [plain, list]
            func tick(_ seconds: Double) {
                now = start + seconds
                for page in pages { page.rustPage?.showRoutesAgain(); page.rustPage?.sync(.motion); flush(page) }
            }
            func check(_ step: String) throws -> Float {
                let tag = "parent follows=\(follows) step=\(step)"
                XCTAssertTrue(plain.rustMediaSlots && list.hostsPageMedia && !list.rustMediaSlots, tag)
                XCTAssertTrue(pages.allSatisfy { $0.rustDeferredLayout && $0.rustPage?.isLive == true }, tag)
                XCTAssertEqual(realizedCount(in: list), 0, tag)
                XCTAssertTrue(plain.natives.values.first === reference && list.natives.values.first === badge, tag)
                let a = try XCTUnwrap(reference.view.layer?.opacity, tag)
                let b = try XCTUnwrap(badge.view.layer?.opacity, tag)
                let own = try XCTUnwrap(reference.supplied, tag)
                let received = try XCTUnwrap(badge.supplied, tag)
                print("QA-29-FADE \(tag) ordinary=\(a) list=\(b) ordinaryOwn=\(own) listOwn=\(received)")
                XCTAssertEqual(b, a, accuracy: 0.0001, tag)
                XCTAssertEqual(received, own, accuracy: 0.0001, tag)
                return a
            }
            tick(2)
            XCTAssertEqual(try check("initial"), follows ? 0.25 : 1, accuracy: 0.0001)
            for page in pages { set("swapped", .bool(true), in: page) }
            var peak: Float = 0
            for time in [0.0, 0.25, 0.5, 0.75, 1.25] {
                tick(2 + time)
                peak = max(peak, try check("t=\(time)"))
            }
            if follows { XCTAssertGreaterThan(peak, 0.26, "Ordinary Media must show an intermediate value") }
            for page in pages { set("shown", .bool(false), in: page); XCTAssertTrue(page.natives.isEmpty) }
            for page in pages { set("shown", .bool(true), in: page) }
            tick(5)
            XCTAssertEqual(try check("reused"), follows ? 0.5 : 1, accuracy: 0.0001)
        }
    }
}
#endif

#if DEBUG && os(macOS)
extension RustPageChangeTests {
    func testQA29ActionMediaFade() throws {
        let state = """
        state shown = false
        state swapped = false\non change { withAnimation(1) { swapped = true } }
        """
        let slot = """
        ZStack {
            ZStack {
                Media("badge").frame(width: 64, height: 24).opacity(swapped ? 0.5 : 1)
                    .id("badge")
            }.frame(width: 64, height: 24).opacity(swapped ? 1 : 0.5)
                
        }.frame(width: 64, height: 24).opacity(0.5)
        """
        for follows in [true, false] {
            let start = Date().timeIntervalSince1970
            var now = start
            func open(rows: Bool) throws -> (LoomView, PixelIcon) {
                let icon = PixelIcon(layerBacked: true, followsOpacity: follows)
                let item = "ZStack { if shown\(rows ? " && i == 5" : "") { \(slot) } }.frame(height: 40).fillWidth()"
                let body = rows
                    ? "ScrollView { List(spacing: 0) { for i in range(200) key i { \(item) }.rowHeight(40) } }"
                    : "ZStack { \(item) }.fillWidth().fillHeight()"
                let (view, _) = try makeHostedView(state + "\n" + body, state: [:], size: CGSize(width: 192, height: 120), media: { _, _ in icon })
                let page = try XCTUnwrap(view.rustPage)
                page.clock = { now }
                page.reducesMotion = false
                if rows { scrollAndFlush(view, try XCTUnwrap(view.firstScroll()), to: 160) }
                set("shown", .bool(true), in: view)
                return (view, icon)
            }
            let (plain, reference) = try open(rows: false)
            let (list, badge) = try open(rows: true)
            let pages = [plain, list]
            func tick(_ seconds: Double) {
                now = start + seconds
                for page in pages { page.rustPage?.showRoutesAgain(); page.rustPage?.sync(.motion); flush(page) }
            }
            func check(_ step: String) throws -> Float {
                let tag = "action follows=\(follows) step=\(step)"
                XCTAssertTrue(plain.rustMediaSlots && list.hostsPageMedia && !list.rustMediaSlots, tag)
                XCTAssertTrue(pages.allSatisfy { $0.rustDeferredLayout && $0.rustPage?.isLive == true }, tag)
                XCTAssertEqual(realizedCount(in: list), 0, tag)
                XCTAssertTrue(plain.natives.values.first === reference && list.natives.values.first === badge, tag)
                let a = try XCTUnwrap(reference.view.layer?.opacity, tag)
                let b = try XCTUnwrap(badge.view.layer?.opacity, tag)
                let own = try XCTUnwrap(reference.supplied, tag)
                let received = try XCTUnwrap(badge.supplied, tag)
                print("QA-29-FADE \(tag) ordinary=\(a) list=\(b) ordinaryOwn=\(own) listOwn=\(received)")
                XCTAssertEqual(b, a, accuracy: 0.0001, tag)
                XCTAssertEqual(received, own, accuracy: 0.0001, tag)
                return a
            }
            tick(2)
            XCTAssertEqual(try check("initial"), follows ? 0.25 : 1, accuracy: 0.0001)
            for page in pages { XCTAssertTrue(page.handle("change", [])); page.updateNow(); flush(page) }
            var peak: Float = 0
            for time in [0.0, 0.25, 0.5, 0.75, 1.25] {
                tick(2 + time)
                peak = max(peak, try check("t=\(time)"))
            }
            if follows { XCTAssertGreaterThan(peak, 0.26, "Ordinary Media must show an intermediate value") }
            for page in pages { set("shown", .bool(false), in: page); XCTAssertTrue(page.natives.isEmpty) }
            for page in pages { set("shown", .bool(true), in: page) }
            tick(5)
            XCTAssertEqual(try check("reused"), follows ? 0.25 : 0.5, accuracy: 0.0001)
        }
    }
}
#endif
