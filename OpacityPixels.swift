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
