import AppKit
import Metal
import XCTest
@testable import LoomCompiler
@testable import LoomCore
@testable import LoomUI

final class MetalTabBarTests: XCTestCase {
    private var windows: [NSWindow] = []
    private var saved: (Bool, () -> Bool, CGColorSpace?, Bool) = (false, { false }, nil, false)

    override func setUpWithError() throws {
        saved = (LoomMetalGlass.enabled, LoomMetalGlass.reduceTransparency, LoomMetalGlass.workingSpace, LoomMetalGlass.stills)
        LoomMetalGlass.enabled = true
        LoomMetalGlass.reduceTransparency = { false }
        LoomMetalGlass.workingSpace = nil
        LoomMetalGlass.stills = true
        LoomTabGroup.install()
        LoomTabGroup.reduceMotion = { false }
        LoomTabGroup.lensEnabled = { true }
        guard LoomShaders.isAvailable, #available(macOS 10.14, *), LoomMetalGlassPipelines.shared != nil else { throw XCTSkip("Metal glass pipelines unavailable") }
    }

    override func tearDown() {
        windows.forEach { $0.contentView = nil; $0.close() }
        windows = []
        (LoomMetalGlass.enabled, LoomMetalGlass.reduceTransparency, LoomMetalGlass.workingSpace, LoomMetalGlass.stills) = saved
        LoomTabGroup.reduceMotion = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
        LoomTabGroup.lensEnabled = { !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency }
    }

    private static let bands = """
        VStack(spacing: 0) {
            for i in range(15) key i {
                Rect().fill(i % 3 == 0 ? "#C02040" : (i % 3 == 1 ? "#20A060" : "#3050D0")).frame(width: 400, height: 20)
            }
        }
    """

    private static let glass = "ZStack {}.frame(width: 200, height: 48).glass(radius: 24).offset(x: 100, y: 205).id(\"glass\")"

    private func view(_ body: String, state: String = "", height: CGFloat = 300) throws -> LoomView {
        let source = state + "\nZStack(alignment: .topLeading) {\n" + body + "\n}.frame(width: 400, height: \(Int(height)))"
        return LoomView(document: try Document(data: LoomCompiler.compile(source).encoded()), theme: LoomTheme.light,
                        frame: NSRect(x: 0, y: 0, width: 400, height: height))
    }

    private func show(_ view: LoomView) {
        let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        windows.append(window)
    }

    private func spin() { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2)) }

    private func element(_ view: LoomView, id: String) -> Element? {
        var found: Element?
        view.runtime.root.forEachDescendant { if found == nil, $0.style.id == id { found = $0 } }
        return found
    }

    private func bytes(_ contents: Any?) throws -> (width: Int, height: Int, data: [UInt8]) {
        let object = try XCTUnwrap(contents as AnyObject?)
        let image: CGImage
        if let surface = contents as? IOSurface {
            let picture = CIImage(ioSurface: surface)
            image = try XCTUnwrap(CIContext(options: [.workingColorSpace: NSNull()]).createCGImage(picture, from: picture.extent))
        } else {
            XCTAssertEqual(CFGetTypeID(object), CGImage.typeID)
            image = object as! CGImage
        }
        var data = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let context = try XCTUnwrap(CGContext(data: &data, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                                              space: LoomRasterSpace.sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return (image.width, image.height, data)
    }

    private func glassBytes(_ view: LoomView) throws -> (width: Int, height: Int, data: [UInt8]) {
        let layer = try XCTUnwrap(element(view, id: "glass")?.renderObject as? LoomLayer)
        return try bytes(XCTUnwrap(layer.surface?.metalGlass?.group).output.contents)
    }

    func testGlassInANestedViewSeesTheViewBehindIt() throws {
        LoomMetalGlass.stills = false
        let single = try view(MetalTabBarTests.bands + "\n" + MetalTabBarTests.glass)
        show(single)
        single.updateNow()
        spin()
        let outer = try view(MetalTabBarTests.bands), inner = try view(MetalTabBarTests.glass)
        show(outer)
        inner.backgroundToken = ""
        outer.addSubview(inner)
        outer.updateNow()
        inner.updateNow()
        spin()
        let alone = try view(MetalTabBarTests.glass)
        show(alone)
        alone.updateNow()
        spin()
        for view in [single, inner, alone] {
            view.renderer.drawMetalGlass(still: false)
            spin()
        }
        let expected = try glassBytes(single), nested = try glassBytes(inner), blank = try glassBytes(alone)
        XCTAssertEqual(nested.width, expected.width)
        XCTAssertEqual(nested.height, expected.height)
        XCTAssertEqual(nested.data, expected.data)
        XCTAssertNotEqual(blank.data, expected.data)
    }

    func testGlassWorksInTheDisplaysSpaceWhateverTheWindowIsTagged() throws {
        let view = try view(MetalTabBarTests.glass)
        show(view)
        let window = try XCTUnwrap(view.window), screen = try XCTUnwrap(window.screen?.colorSpace?.cgColorSpace)
        let expected = LoomMetalGlassSpace.of(screen)
        for tag in [NSColorSpace.sRGB, NSColorSpace.displayP3] {
            window.colorSpace = tag
            XCTAssertEqual(LoomMetalGlassSpace.shown(window.shownColorSpace).name, expected.name)
            XCTAssertEqual(LoomMetalGlassSpace.shown(under: try XCTUnwrap(element(view, id: "glass")?.renderObject as? CALayer)).name, expected.name)
        }
        XCTAssertEqual(LoomMetalGlassSpace.shown(nil).name, LoomMetalGlassSpace.sRGB.name)
    }

    func testGlassThatMatchesThePageStaysSolid() throws {
        defer { LoomGlassSetup.baseTint = nil }
        LoomGlassSetup.baseTint = { _, _ in CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1) }
        LoomMetalGlass.stills = false
        let view = try view("Rect().fill(\"#FFFFFF\").frame(width: 400, height: 300)\n" + MetalTabBarTests.glass)
        show(view)
        view.updateNow()
        spin()
        view.renderer.drawMetalGlass(still: false)
        spin()
        let layer = try XCTUnwrap(element(view, id: "glass")?.renderObject as? LoomLayer)
        let output = try XCTUnwrap(layer.surface?.metalGlass?.group).output, picture = try bytes(output.contents)
        func alpha(_ x: CGFloat, _ y: CGFloat) -> UInt8 {
            let p = output.convert(CGPoint(x: x, y: y), from: layer), scale = output.contentsScale
            return picture.data[(Int(p.y * scale) * picture.width + Int(p.x * scale)) * 4 + 3]
        }
        for point in [(100, 24), (4, 24), (196, 24), (100, 3), (100, 45), (12, 12)] { XCTAssertEqual(alpha(CGFloat(point.0), CGFloat(point.1)), 255, "\(point)") }
        XCTAssertEqual(picture.data[3], 0)
    }

    func testAPressedBarRedrawsItsGlassAsItGrows() throws {
        LoomMetalGlass.stills = false
        let tabs = """
        ZStack(alignment: .topLeading) {
            ZStack(alignment: .topLeading) {
                for i in range(3) key i {
                    ZStack {}.frame(width: 100, height: 40).margin(leading: 4 + i * 100, top: 4).background("#00000000").id("tabs.item." + str(i))
                        .accessibility(str(i), role: "radioButton", value: i == 0)
                }
            }.id("tabs.items").frame(width: 308, height: 48).background("#00000000")
        }.id("tabs").frame(width: 308, height: 48).glass(radius: 24).margin(leading: 46, top: 100).accessibility("Tabs", role: "tabGroup")
        """
        let view = try view(tabs, state: "meta tabGroup = \"tabs\"\nmeta tabGroupState = \"group\"\nmeta tabGroupElasticSelection = true\nstate group = [\"selected\": 0, \"reorder\": true, \"hidden\": false]", height: 200)
        show(view)
        view.updateNow()
        spin()
        let output = try XCTUnwrap((element(view, id: "tabs")?.renderObject as? LoomLayer)?.surface?.metalGlass?.group).output
        let resting = try bytes(output.contents).width
        func mouse(_ type: NSEvent.EventType) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: view.convert(NSPoint(x: 100, y: 124), to: nil), modifierFlags: [], timestamp: 0,
                                             windowNumber: view.window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        }
        view.mouseDown(with: try mouse(.leftMouseDown))
        spin()
        XCTAssertGreaterThan(try bytes(output.contents).width, resting)
        let glass = try XCTUnwrap((element(view, id: "tabs")?.renderObject as? LoomLayer)?.surface?.metalGlass)
        let glow = try XCTUnwrap(glass.pressState), expected = LoomGlassTouchPlan.barGlow(height: 48)
        XCTAssertEqual(glow.bigGlowOpacity, expected.bigGlowLevel, accuracy: 0.05)
        XCTAssertEqual(glow.glowOpacity, expected.glowLevel, accuracy: 0.02)
        XCTAssertEqual(glow.scale, 1)
        view.mouseUp(with: try mouse(.leftMouseUp))
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 1.5))
        XCTAssertNil(glass.pressState)
        XCTAssertFalse(glass.glowsOnly)
    }

    func testSegmentLabelsStandUpright() throws {
        let place = try XCTUnwrap(LoomGlassLabelPlacement("T", advance: LoomGlassSegmentedText.advance("T"), origin: CGPoint(x: 10, y: 20), scale: 2, light: false))
        let context = try XCTUnwrap(LoomGlassLabelRaster().draw("T", at: place, scale: 2, light: false))
        let coverage = try XCTUnwrap(context.loomCoverage)
        let rows = (0..<place.height).map { y in coverage[(y * place.width)..<((y + 1) * place.width)].filter { $0 > 127 }.count }
        let inked = rows.filter { $0 > 0 }
        XCTAssertGreaterThan(try XCTUnwrap(inked.first), 2 * (try XCTUnwrap(inked.last)))
    }

    func testUntintedGlassTakesTheHostsBaseTint() throws {
        defer { LoomGlassSetup.baseTint = nil }
        LoomGlassSetup.baseTint = { _, appearance in CGColor(srgbRed: appearance == "dark" ? 0 : 1, green: 0, blue: 0, alpha: 1) }
        func tint(_ options: String) throws -> [Double]? {
            let view = try view("ZStack {}.frame(width: 200, height: 48).glass(radius: 24\(options)).id(\"glass\")")
            show(view)
            view.updateNow()
            return try XCTUnwrap((element(view, id: "glass")?.renderObject as? LoomLayer)?.surface?.metalGlass).look.tint
        }
        XCTAssertEqual(try tint(""), [1, 0, 0, 0.3])
        XCTAssertEqual(try tint(", tintAlpha: 0.15"), [1, 0, 0, 0.15])
        XCTAssertEqual(try tint(", appearance: \"dark\""), [0, 0, 0, 0.3])
        XCTAssertEqual(try tint(", tint: \"#0000ff\"")?.prefix(3), [0, 0, 1])
        LoomGlassSetup.baseTint = nil
        XCTAssertNil(try tint(""))
    }

    func testTheLiftedLensDrawsTheTabsInsideItAboveThem() throws {
        let tabs = """
        ZStack(alignment: .topLeading) {
            ZStack(alignment: .topLeading) {
                for i in range(4) key i {
                    ZStack(alignment: .topLeading) {
                        Rect().fill("#ff0000").frame(width: 20, height: 20).offset(x: 39, y: 10)
                    }.frame(width: 98, height: 40).margin(leading: 4 + i * 98, top: 4).background("#00000000").id("tabs.item." + str(i))
                        .accessibility(str(i), role: "radioButton", value: i == 0)
                }
            }.id("tabs.items").frame(width: 400, height: 48).background("#00000000")
        }.id("tabs").frame(width: 400, height: 48).background("#00000000").margin(leading: 0, top: 100).accessibility("Tabs", role: "tabGroup")
        """
        let view = try view(tabs, state: "meta tabGroup = \"tabs\"\nmeta tabGroupState = \"group\"\nstate group = [\"selected\": 0, \"reorder\": false, \"hidden\": false]", height: 200)
        show(view)
        view.updateNow()
        spin()
        let items = try XCTUnwrap(element(view, id: "tabs.items")?.renderObject as? CALayer)
        func raised() -> LoomMetalGlassLayer? {
            let layers = items.superlayer?.sublayers ?? []
            guard let index = layers.firstIndex(of: items), index + 1 < layers.count else { return nil }
            return layers[index + 1] as? LoomMetalGlassLayer
        }
        XCTAssertNil(raised()?.contents)
        let point = view.convert(NSPoint(x: 53, y: 124), to: nil)
        func mouse(_ type: NSEvent.EventType) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0, windowNumber: view.window?.windowNumber ?? 0, context: nil,
                                             eventNumber: 0, clickCount: 1, pressure: 1))
        }
        view.mouseDown(with: try mouse(.leftMouseDown))
        spin()
        let overlay = try XCTUnwrap(raised()), picture = try bytes(overlay.contents)
        func pixel(_ x: CGFloat, _ y: CGFloat) -> [UInt8] {
            let p = overlay.convert(CGPoint(x: x, y: y), from: items), scale = overlay.contentsScale
            let i = (Int(p.y * scale) * picture.width + Int(p.x * scale)) * 4
            return Array(picture.data[i..<i + 4])
        }
        let inside = pixel(53, 24), grown = pixel(43 - 0.5, 24)
        XCTAssertEqual(inside[3], 255)
        XCTAssertGreaterThan(Int(inside[0]) - Int(inside[1]), 120)
        XCTAssertGreaterThan(Int(grown[0]) - Int(grown[1]), 60)
        XCTAssertEqual(pixel(15, 24)[3], 255)
        view.mouseUp(with: try mouse(.leftMouseUp))
        spin()
        XCTAssertNil(raised()?.contents)
    }

    func testAnElasticBarRecolorsTheIconsUnderTheLensAndMovesInWholePoints() throws {
        let tabs = """
        ZStack(alignment: .topLeading) {
            ZStack(alignment: .topLeading) {
                for i in range(4) key i {
                    ZStack(alignment: .topLeading) {
                        ZStack { Rect().fill("#808080").frame(width: 20, height: 20) }.margin(leading: 39, top: 10).background("#00000000").id("tabs.icon." + str(i))
                    }.frame(width: 98, height: 40).margin(leading: 4 + i * 98, top: 4).background("#00000000").id("tabs.item." + str(i))
                        .accessibility(str(i), role: "radioButton", value: i == 0)
                }
            }.id("tabs.items").frame(width: 400, height: 48).background("#00000000")
        }.id("tabs").frame(width: 400, height: 48).glass(radius: 24).margin(leading: 0, top: 100).accessibility("Tabs", role: "tabGroup")
        """
        let view = try view(tabs, state: """
        meta tabGroup = "tabs"
        meta tabGroupState = "group"
        meta tabGroupElasticSelection = true
        meta tabGroupInk = "text"
        meta tabGroupSelectedInk = "accent"
        state group = ["selected": 0, "reorder": false, "hidden": false]
        """, height: 200)
        show(view)
        view.updateNow()
        spin()
        let plugin = try XCTUnwrap(view.plugin(LoomTabGroupPlugin.self)), items = try XCTUnwrap(element(view, id: "tabs.items")?.renderObject as? CALayer)
        let overlay = try XCTUnwrap(items.superlayer?.sublayers?.drop { $0 !== items }.dropFirst().first as? LoomMetalGlassLayer)
        XCTAssertNil(overlay.contents)
        let metal = try XCTUnwrap(plugin.lens?.metal)
        XCTAssertEqual(metal.ink?.icons.count, 4)
        plugin.beginSelection(at: CGPoint(x: 53, y: 24), timestamp: 1)
        plugin.updateSelection(at: CGPoint(x: 60, y: 24), timestamp: 100)
        let held = plugin.selectionFrame
        plugin.updateSelection(at: CGPoint(x: 60.4, y: 24), timestamp: 100)
        XCTAssertEqual(plugin.selectionFrame, held)
        plugin.updateSelection(at: CGPoint(x: 61, y: 24), timestamp: 100)
        XCTAssertNotEqual(plugin.selectionFrame, held)
        plugin.updateSelection(at: CGPoint(x: 53, y: 24), timestamp: 100)
        spin()
        let picture = try bytes(overlay.contents)
        func pixel(_ x: CGFloat) -> [Int] {
            let p = overlay.convert(CGPoint(x: x, y: 24), from: items), scale = overlay.contentsScale
            let i = (Int(p.y * scale) * picture.width + Int(p.x * scale)) * 4
            return picture.data[i..<i + 4].map(Int.init)
        }
        let inside = pixel(53), outside = pixel(249)
        XCTAssertNotEqual(metal.ink?.selected, metal.ink?.neutral)
        XCTAssertGreaterThan(inside[2] - inside[0], 120)
        XCTAssertLessThan(outside.prefix(3).max() ?? 255, 60)
        XCTAssertEqual(outside[3], 255)
        plugin.endSelection(at: CGPoint(x: 53, y: 24))
        spin()
        XCTAssertNil(overlay.contents)
    }
}
