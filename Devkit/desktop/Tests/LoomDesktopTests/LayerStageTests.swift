import LoomApp; @testable import LoomDesktop
@testable import LoomRenderer
import LoomCompiler
import LoomCore
import LoomCoreAnimation
@testable import LoomNavigation
@testable import LoomUI
import XCTest

final class LayerStageTests: LayerWindowTestCase {
    override func setUp() { super.setUp(); HeldClock.catchUp() }

    private func show(_ view: LoomHostView) throws {
        try openWindow("Layers", with: view)
        draw()
    }

    private func draw() { stageFrames(size, 2, step: 0.5) }

    func testALayerUnderTheViewsInsideIsDrawnUnderThem() throws {
        let host = LoomHostView(frame: CGRect(origin: .zero, size: size)), photo = ground(CGRect(x: 100, y: 50, width: 80, height: 60), .loomSRGB(red: 1, green: 0, blue: 0, alpha: 1))
        host.addSubview(photo)
        let ground = part(host.bounds, .loomSRGB(red: 0, green: 0, blue: 0, alpha: 0.9)), badge = part(CGRect(x: 110, y: 60, width: 10, height: 10), .loomSRGB(red: 0, green: 1, blue: 0, alpha: 1))
        host.layer?.insertSublayer(ground, at: 0)
        host.layer?.addSublayer(badge)
        try show(host)
        let widths = shown("width").compactMap { $0["width"]?.asDouble }.filter { [400, 80, 10].contains($0) }
        XCTAssertEqual(widths.suffix(3), [400, 80, 10])
    }

    private func hosted(_ layer: SimpleLayer, over background: LoomHostView? = nil) throws {
        let view = LoomLayerView(layer)
        view.frame = CGRect(x: 100, y: 50, width: layer.bounds.width, height: layer.bounds.height)
        background?.addSubview(view)
        try show(background ?? view)
    }

    private func page(_ source: String, frame: CGRect? = nil, layers: LoomHostedLayerFactory? = nil) throws -> LoomView {
        let page = LoomView(document: try LoomCompiler.compile(source), context: LoomUIContext(theme: .light, localize: { $0 }), frame: frame ?? CGRect(origin: .zero, size: size), trust: .app)
        if let layers { page.hostedLayers = layers }
        return page
    }

    private let red = LoomColor.loomSRGB(red: 1, green: 0, blue: 0, alpha: 1)
    private let blue = LoomColor.loomSRGB(red: 0, green: 0, blue: 1, alpha: 1)

    private func part(_ frame: CGRect, _ color: LoomColor) -> SimpleLayer {
        let part = SimpleLayer(frame: frame)
        part.backgroundColor = color
        return part
    }

    private func ground(_ frame: CGRect, _ color: LoomColor) -> LoomHostView {
        let view = LoomHostView(frame: frame)
        view.backgroundColor = color
        return view
    }

    func testArtworkImageDrawsOneNamedElementOnItsOwn() throws {
        let source = ##"VStack(spacing: 0) { VStack { Rect().fill("#ff0000").frame(width: 20, height: 10).id("hidden") }.opacity(0); Rect().fill("#ff0000").frame(width: 20, height: 10).offset(x: 6, y: 3).id("moved") }"##
        let view = try self.page(source, frame: CGRect(x: 0, y: 0, width: 40, height: 40))
        try show(view)
        for id in ["hidden", "moved"] {
            let image = try XCTUnwrap(view.artworkImage(source: id, scale: 2))
            XCTAssertEqual([image.width, image.height], [40, 20], id)
            for start in [0, image.pixels.count - 4] {
                XCTAssertEqual(Array(image.pixels[start ..< start + 4]), [0, 0, 255, 255], id)
            }
        }
        XCTAssertNil(view.artworkImage(source: "missing", scale: 2))
        XCTAssertNil(view.artworkImage(source: "hidden", scale: 0))
    }

    func testAGradientAndAShapeAreDrawnAsPictures() throws {
        let parent = SimpleLayer(frame: CGRect(x: 0, y: 0, width: 100, height: 100))
        let gradient = LoomEffects.gradientLayer(scale: 1), shape = LoomEffects.shapeLayer(scale: 1)
        gradient.frame = CGRect(x: 0, y: 0, width: 50, height: 20)
        gradient.colors = [red, .white]
        shape.frame = CGRect(x: 10, y: 30, width: 40, height: 40)
        shape.path = LoomEffects.ellipsesPath([CGRect(x: 0, y: 0, width: 40, height: 40)])
        [gradient, shape].forEach(parent.addSublayer)
        try hosted(parent)
        XCTAssertEqual(shown("picture").map { $0["pictureWidth"] }, [.double(50), .double(40)])
        XCTAssertEqual(shown("picture").map { $0["x"] }, [.double(100), .double(110)])
        shape.path = nil
        draw()
        XCTAssertEqual(shown("picture").count, 1)
    }

    func testAMaskedLayerIsDrawnAsOnePictureOfWhatTheMaskLeaves() throws {
        let layer = SimpleLayer(frame: CGRect(x: 0, y: 0, width: 80, height: 80)), mask = LoomEffects.shapeLayer(scale: 1)
        layer.addSublayer(part(CGRect(x: 0, y: 0, width: 80, height: 80), red))
        mask.path = LoomEffects.ellipsesPath([CGRect(x: 20, y: 30, width: 40, height: 20)])
        layer.mask = mask
        try hosted(layer)
        let drawn = shown("picture")
        XCTAssertEqual(drawn.count, 1)
        XCTAssertEqual(drawn.first?["x"], .double(120))
        XCTAssertEqual(drawn.first?["y"], .double(80))
        XCTAssertEqual(drawn.first?["pictureWidth"], .double(40))
        XCTAssertTrue(shown("fill").isEmpty)
    }

    func testABorderIsDrawnOverTheLayer() throws {
        let layer = part(CGRect(x: 0, y: 0, width: 60, height: 40), red)
        layer.borderWidth = 2
        layer.borderColor = .white
        try hosted(layer)
        XCTAssertEqual(shown("fill").count, 1)
        XCTAssertEqual(shown("picture").map { $0["pictureWidth"] }, [.double(60)])
        layer.borderWidth = 0
        draw()
        XCTAssertTrue(shown("picture").isEmpty)
    }

    func testAMenuPanelIsDrawnWithItsShadowAndItsRim() throws {
        hold(Desktop.drawsFrames, true) { Desktop.drawsFrames = $0 }
        func colors(rim: Bool, shadow: LoomMenuPanel.Shadow?) throws -> [[UInt8]] {
            let content = ground(CGRect(x: 0, y: 0, width: 200, height: 100), red)
            let panel = LoomMenuPanel(content: content, backdrop: .veil, dark: false, fill: .white, cornerRadius: 12, rim: rim, shadow: shadow)
            panel.frame.origin = CGPoint(x: 60, y: 60)
            try show(panel)
            let image = try XCTUnwrap(stage.screen.picture(of: try XCTUnwrap(stage.screen.runtime.root), scale: 1))
            return [(160, 110), (160, 60), (160, 164), (60, 60), (20, 20)].map { x, y in Array(image.pixels[(y * image.bytesPerRow + x * 4)...].prefix(4)) }
        }
        let clear: [UInt8] = [0, 0, 0, 0], fill: [UInt8] = [0, 0, 255, 255]
        XCTAssertEqual(try colors(rim: false, shadow: nil), [fill, fill, clear, clear, clear])
        let drawn = try colors(rim: true, shadow: .menu)
        XCTAssertEqual([drawn[0], drawn[4]], [fill, clear])
        XCTAssertGreaterThan(drawn[1][0], 90, "the rim lightens the edge")
        XCTAssertGreaterThan(drawn[2][3], 10, "the shadow lies below the panel")
        XCTAssertGreaterThan(drawn[3][3], 0, "the corner shows the shadow")
        XCTAssertEqual(drawn[3][2], 0, "the corner doesn't show the content")
    }

    func testAGrowingMenuPanelIsDrawnSmallerWithRounderCorners() throws {
        let content = ground(CGRect(x: 0, y: 0, width: 200, height: 100), red), clock = LoomHostMotion.now, start = LoomHostClock.now
        var time = 0.0
        LoomHostMotion.now = { start + time }
        defer { LoomHostMotion.now = clock }
        let panel = LoomMenuPanel(content: content, backdrop: .veil, dark: false, fill: .white, cornerRadius: 9)
        panel.frame.origin = CGPoint(x: 60, y: 60)
        try show(panel)
        panel.animateShow(anchor: .zero)
        for next in [0.03, 0.1, 0.2, 0.4] {
            time = next
            draw()
            let shape = LoomMenuBubble.pose(opened: start, closed: nil, at: start + time, still: false, restingRadius: 9, size: panel.bounds.size), scale = Double(shape?.scale ?? 1), radius = Double(shape?.radius ?? 9)
            let top = 160 - 100 * scale, fills = shown("fill").filter { $0["fill"] != nil }, pictures = shown("picture").filter { $0["picture"] != nil }
            let expected: [[String: Double]] = [["x": 60, "y": top, "clipWidth": 200 * scale, "clipHeight": 100 * scale, "scaleX": scale, "scaleY": scale, "radius": radius * scale, "opacity": panel.shownOpacity],
                                                ["x": 60 - 0.5 * scale, "y": top - 0.5 * scale, "pictureWidth": 201 * scale, "pictureHeight": 101 * scale]]
            for (record, numbers) in zip([fills.last, pictures.last], expected) {
                for (key, number) in numbers { XCTAssertEqual(try XCTUnwrap(record?[key]?.asDouble), number, accuracy: 1e-6, "\(key) at \(time)") }
            }
            XCTAssertEqual(pictures.count, 2, "the shadow is no picture")
        }
    }

    func testAMenuShadowLeavesItsPanelClearAndShrinksWithIt() throws {
        let screen = SimpleLayer.screenScale
        defer { SimpleLayer.screenScale = screen }
        for (scale, zoom) in [1, 1.5, 2].flatMap({ scale in [1, 0.9].map { (scale, $0) } }) as [(CGFloat, CGFloat)] {
            SimpleLayer.screenScale = scale
            let shadow = LoomMenuShadowLayer(radius: 8, opacity: 0.32, drop: 3), host = ground(CGRect(origin: .zero, size: size), .white), panel = CGRect(x: 90, y: 90, width: 220, height: 120)
            shadow.update(roundedRect: panel, cornerRadius: 12)
            shadow.setAffineTransform(LoomTransform(scaleX: zoom, y: zoom))
            host.layer?.addSublayer(shadow)
            try show(host)
            let card = try captured(at: Double(scale)), half = panel.height / 2 * zoom
            func shade(_ x: CGFloat, _ y: CGFloat) -> UInt8 { card.rgba[(Int(y * scale) * card.width + Int(x * scale)) * 4] }
            for y in [panel.midY, panel.midY - half + 2, panel.midY + half - 2] { XCTAssertEqual(shade(panel.midX, y), 255, "the panel at \(y), \(scale)x, \(zoom) of the size") }
            let above = shade(panel.midX, panel.midY - half - 2), below = shade(panel.midX, panel.midY + half + 2)
            XCTAssertLessThan(above, 250)
            XCTAssertLessThan(below, above, "the shadow drops")
        }
    }

    func testTheBackdropOfAMenuHasTheLookOfTheMenu() throws {
        for (dark, shades) in [(false, 236...255), (true, 30...140)] as [(Bool, ClosedRange<UInt8>)] {
            let panel = LoomMenuPanel(content: LoomHostView(frame: CGRect(x: 0, y: 0, width: 200, height: 100)), backdrop: .blur, dark: dark, fill: .clear, cornerRadius: 12)
            panel.frame.origin = CGPoint(x: 60, y: 60)
            try show(panel)
            let card = try captured(at: 1), pixel = (110 * card.width + 160) * 4
            XCTAssertTrue(shades.contains(card.rgba[pixel]), "\(card.rgba[pixel]), dark \(dark)")
            XCTAssertEqual(card.rgba[pixel + 3], 255)
        }
    }

    func testHardEdgesLieWhereGpuiPutsTheEdgesOfOtherLayers() throws {
        let screen = SimpleLayer.screenScale
        defer { SimpleLayer.screenScale = screen }
        for scale in [1, 1.25, 1.5, 2, 3.75] as [CGFloat] {
            SimpleLayer.screenScale = scale
            let place = CGRect(x: 40.5 / scale, y: 30.5 / scale, width: 60 / scale, height: 50 / scale), host = LoomHostView(frame: CGRect(origin: .zero, size: size))
            let covered = SimpleLayer(frame: place), hard = SimpleLayer(frame: place)
            (host.backgroundColor, covered.backgroundColor, hard.backgroundColor, hard.edgeAntialiasingMask) = (.white, red, .white, [])
            for layer in [covered, hard] { host.layer?.addSublayer(layer) }
            try show(host)
            XCTAssertEqual(Set(try captured(at: Double(scale)).rgba), [255], "\(scale)x")
        }
    }

    func testAFlippedLayerPlacesItsSublayersFromTheBottom() throws {
        let layer = SimpleLayer(frame: CGRect(x: 0, y: 0, width: 60, height: 60)), child = part(CGRect(x: 0, y: 0, width: 60, height: 10), red)
        layer.addSublayer(child)
        try hosted(layer)
        XCTAssertEqual(shown("fill").last?["y"], .double(50))
        layer.isGeometryFlipped = true
        draw()
        XCTAssertEqual(shown("fill").last?["y"], .double(100))
    }

    func testAPressAndADragMoveAZoomedPicture() throws {
        let (zoom, content) = try picture()
        var released = 0
        zoom.onRelease = { _ in released += 1 }
        zoom.maxMagnify = 8
        zoom.add(magnify: 3, for: CGPoint(x: 100, y: 100))
        let before = content.frame.origin
        XCTAssertTrue(stage.takesMouse(1, CGPoint(x: 200, y: 150), button: 0))
        XCTAssertTrue(stage.takesMouse(0, CGPoint(x: 230, y: 140), button: 1))
        XCTAssertTrue(stage.takesMouse(2, CGPoint(x: 230, y: 140), button: 0))
        XCTAssertEqual(content.frame.minX, before.x + 30, accuracy: 1)
        XCTAssertEqual(content.frame.minY, before.y - 10, accuracy: 1)
        XCTAssertEqual(released, 1)
    }

    private func picture() throws -> (zoom: LoomMagnifyView, content: LoomHostView) {
        let content = LoomHostView(frame: .zero), zoom = LoomMagnifyView(content, contentSize: CGSize(width: 100, height: 100))
        zoom.frame = CGRect(x: 100, y: 50, width: 200, height: 200)
        try show(zoom)
        return (zoom, content)
    }

    func testTwoFingersMoveAZoomedPictureTheWayTheyMoveAPage() throws {
        let page = try self.page("ScrollView { Rect().frame(height: 900) }.fillWidth().fillHeight().id(\"page\")")
        try show(page)
        scroll(200, 150, 0, -20, true)
        XCTAssertEqual(page.element(id: "page")?.scrollOffset.y, 20)
        let (zoom, content) = try picture()
        zoom.add(magnify: 3, for: CGPoint(x: 100, y: 100))
        let before = content.frame.origin
        scroll(200, 150, 0, -20, true)
        XCTAssertEqual(content.frame.origin, CGPoint(x: before.x, y: before.y - 20))
        scroll(200, 150, 15, 30, true)
        XCTAssertEqual(content.frame.origin, CGPoint(x: before.x + 15, y: before.y + 10))
    }

    func testCtrlAndTheWheelZoomAPictureAroundThePointer() throws {
        let (zoom, content) = try picture(), notch = Float(Screen.wheelNotchLines * Screen.wheelLineHeight)
        for (parts, delta) in [(1, notch), (8, notch), (1, 800)] as [(Int, Float)] {
            for _ in 0..<parts { scroll(200, 150, 0, delta / Float(parts), false, modifiers: 18) }
            XCTAssertEqual(zoom.magnify, exp(0.15), accuracy: 1e-6, "\(parts) of \(delta)")
            scroll(200, 150, 0, -delta, false, modifiers: 18)
            XCTAssertEqual(zoom.magnify, 1, "\(parts) of \(delta)")
        }
        scroll(200, 150, 0, -10, true, modifiers: 18)
        XCTAssertEqual(zoom.magnify, exp(0.1), accuracy: 1e-6)
        zoom.add(magnify: 3, for: CGPoint(x: 100, y: 100))
        let before = content.frame
        scroll(240, 110, 0, notch, false, modifiers: 18)
        XCTAssertGreaterThan(content.frame.width, before.width)
        XCTAssertEqual((140 - content.frame.minX) / content.frame.width, (140 - before.minX) / before.width, accuracy: 0.01)
        XCTAssertEqual((60 - content.frame.minY) / content.frame.height, (60 - before.minY) / before.height, accuracy: 0.01)
    }

    func testTheWheelMovesOnlyAZoomedPicture() throws {
        let (zoom, content) = try picture(), rest = content.frame
        scroll(200, 150, 0, -20, false, modifiers: 0)
        XCTAssertEqual(content.frame, rest)
        zoom.add(magnify: 3, for: CGPoint(x: 100, y: 100))
        let before = content.frame.origin
        scroll(200, 150, 0, -20, false, modifiers: 0)
        XCTAssertEqual(content.frame.origin, CGPoint(x: before.x, y: before.y - 20))
        scroll(20, 20, 0, -20, false, modifiers: 0)
        XCTAssertEqual(content.frame.origin, CGPoint(x: before.x, y: before.y - 20))
    }

    func testAPictureInAPageTakesTheWheelOnlyWithCtrl() throws {
        let content = LoomHostView(frame: .zero), zoom = LoomMagnifyView(content, contentSize: CGSize(width: 100, height: 100))
        let source = "ScrollView { VStack(spacing: 0) { Media(\"picture\").fillWidth().frame(height: 200); Rect().frame(height: 900) } }.fillWidth().fillHeight().id(\"page\")"
        let view = try self.page(source)
        view.media = { _, _ in LoomViewSlot(zoom) }
        try show(view)
        let page = try XCTUnwrap(view.element(id: "page")), notch = Float(Screen.wheelNotchLines * Screen.wheelLineHeight)
        scroll(200, 100, 0, -notch, false, modifiers: 0)
        XCTAssertEqual(page.scrollOffset.y, 120)
        XCTAssertEqual(zoom.magnify, 1)
        scroll(200, 100, 0, notch, false, modifiers: 18)
        XCTAssertEqual(page.scrollOffset.y, 120)
        XCTAssertEqual(zoom.magnify, exp(0.15), accuracy: 1e-6)
    }

    func testAnOpenMenuKeepsTheWheelFromAPicture() throws {
        let (zoom, _) = try picture()
        let menu = try makeMenu([LoomMenuEntry(title: "One")])
        defer { menu.close() }
        menu.show(event: stage.pointerEvent(at: CGPoint(x: 10, y: 10), like: nil), from: zoom)
        XCTAssertFalse(menu.isClosed)
        for precise in [false, true] { scroll(200, 150, 0, 40, precise, modifiers: 18) }
        XCTAssertEqual(zoom.magnify, 1)
    }

    func testAMonitorHearsTheKeysHeldWithAStepAndANotch() throws {
        let view = try page("Rect()")
        try show(view)
        window.makeFirstResponder(view)
        var heard: [LoomModifierFlags] = [], inverted: [Bool] = []
        let monitor = LoomPortableInput.shared.monitor([.scroll]) {
            heard.append($0.eventModifiers)
            inverted.append($0.isDirectionInvertedFromDevice)
            return true
        }
        defer { monitor.cancel() }
        scroll(200, 150, 0, -40, false, modifiers: 5)
        scroll(200, 150, 0, -3, true, modifiers: 18)
        XCTAssertEqual(heard, [[.shift, .option], Screen.flags(18)])
        XCTAssertEqual(inverted, [false, true])
    }

    private func captured(at scale: Double = 1, frame: ((Double) -> Void)? = nil) throws -> TestPNG.Picture { try XCTUnwrap(TestPNG.decode(captureData(size, scale, frame: frame))) }

    private func colors(_ points: [(Int, Int)], at scale: Double = 1, frame: ((Double) -> Void)? = nil) throws -> [String] {
        let picture = try captured(at: scale, frame: frame)
        return points.map { x, y in
            let color = picture.rgb(Int(Double(x) * scale), Int(Double(y) * scale))
            return ["255 255 255": "clear", "255 0 0": "red", "0 255 0": "green", "0 0 255": "blue"]["\(color.r) \(color.g) \(color.b)"] ?? "\(color)"
        }
    }

    private let under = [0.2, 0.6, 0.8], over = [0.6, 0.4, 0.2]

    private var mixes: [String] { shown("blend").compactMap { $0["blend"]?.asString } }

    private func solid(_ channels: [Double]) -> LoomColor { LoomColor.loomSRGB(red: channels[0], green: channels[1], blue: channels[2], alpha: 1) }

    private func mixed(_ under: [Double], _ over: [Double], _ filter: String?, _ alpha: Double = 1) -> [Double] {
        zip(under, over).map { b, s in
            switch filter {
            case "overlayBlendMode": return b + ((b <= 0.5 ? 2 * b * s : 1 - 2 * (1 - b) * (1 - s)) - b) * alpha
            case "softLightBlendMode": return b + ((1 - 2 * s) * b * b + 2 * b * s - b) * alpha
            case "plusL": return min(1, b + alpha * s)
            default: return b + (s - b) * alpha
            }
        }
    }

    private func check(_ picture: TestPNG.Picture, _ point: (Int, Int), is expected: [Double], _ message: String, file: StaticString = #filePath, line: UInt = #line) {
        let color = picture.rgb(point.0, point.1)
        for (drawn, channel) in zip([color.r, color.g, color.b], expected) {
            XCTAssertEqual(Double(drawn), channel * 255, accuracy: 1.5, "\(message): \(color) for \(expected.map { Int(($0 * 255).rounded()) })", file: file, line: line)
        }
    }

    private func swatch(_ x: CGFloat, _ filter: String?, opacity: Float = 1) -> SimpleLayer {
        let layer = part(CGRect(x: x, y: 0, width: 20, height: 20), solid(over))
        layer.opacity = opacity
        layer.compositingFilter = filter
        return layer
    }

    func testAHostedLayerIsMixedByItsCompositingFilter() throws {
        let filters = ["overlayBlendMode", "softLightBlendMode", "plusL", nil, "nonsenseBlendMode", "overlay"]
        let root = SimpleLayer(frame: CGRect(x: 0, y: 0, width: 200, height: 60))
        let layers = filters.enumerated().map { swatch(CGFloat($0.offset) * 30, $0.element) }
        let faded = filters.enumerated().map { swatch(CGFloat($0.offset) * 30, $0.element, opacity: 0.5) }
        for layer in faded { layer.frame.origin.y = 30 }
        (layers + faded).forEach { root.addSublayer($0) }
        try hosted(root, over: ground(CGRect(origin: .zero, size: size), solid(under)))
        var picture = try captured()
        for (index, filter) in filters.enumerated() {
            let drawnAs = index < 3 ? filter : nil
            check(picture, (110 + index * 30, 60), is: mixed(under, over, drawnAs), filter ?? "no filter")
            check(picture, (110 + index * 30, 90), is: mixed(under, over, drawnAs, 0.5), "\(filter ?? "no filter") at half opacity")
        }
        XCTAssertEqual(mixes, ["overlayBlendMode", "softLightBlendMode", "plusL", "overlayBlendMode", "softLightBlendMode", "plusL"])
        layers.first?.compositingFilter = nil
        draw()
        picture = try captured()
        check(picture, (110, 60), is: over, "the filter is gone")
        XCTAssertEqual(mixes.count, 5)
    }

    func testAPatternInADocumentIsMixedWithWhatTheDocumentDrewUnderIt() throws {
        let black = try tile([0, 0, 0, 255])
        let film = LoomHostedArtwork(), pattern = SimpleLayer(frame: CGRect(x: 0, y: 0, width: 100, height: 80))
        for (index, filter) in ["overlayBlendMode", nil].enumerated() {
            let spot = SimpleLayer(frame: CGRect(x: 10 + index * 40, y: 20, width: 20, height: 20))
            spot.contents = black
            spot.contentsTint = LoomColor.loomSRGB(red: 0, green: 0, blue: 0, alpha: 1)
            spot.compositingFilter = filter
            spot.opacity = 0.6
            pattern.addSublayer(spot)
        }
        pattern.masksToBounds = false
        film.layer.addSublayer(pattern)
        try show(page(filmUnderASquare("#3399cc", square: false)) { _ in film })
        XCTAssertTrue(mixes.isEmpty, "the document draws its hosted layer itself")
        let ink = [0.0, 0, 0], picture = try captured()
        check(picture, (120, 80), is: mixed(under, ink, "overlayBlendMode", 0.6), "overlay")
        check(picture, (160, 80), is: mixed(under, ink, nil, 0.6), "no filter")
        check(picture, (135, 80), is: under, "between the spots")
    }

    func testAMixedLayerStaysInsideItsClipAndItsRoundedCorners() throws {
        let root = SimpleLayer(frame: CGRect(x: 0, y: 0, width: 200, height: 80))
        let clip = SimpleLayer(frame: CGRect(x: 0, y: 0, width: 60, height: 60))
        clip.masksToBounds = true
        let inside = part(CGRect(x: 0, y: 0, width: 80, height: 80), solid(over))
        inside.compositingFilter = "plusL"
        clip.addSublayer(inside)
        let round = swatch(100, "plusL")
        round.frame = CGRect(x: 100, y: 0, width: 60, height: 60)
        round.cornerRadius = 30
        let holder = SimpleLayer(frame: CGRect(x: 170, y: 0, width: 30, height: 30))
        (holder.masksToBounds, holder.cornerRadius) = (true, 15)
        holder.addSublayer(swatch(0, "plusL"))
        holder.sublayers?.first?.frame = CGRect(x: 0, y: 0, width: 30, height: 30)
        [clip, round, holder].forEach(root.addSublayer)
        try hosted(root, over: ground(CGRect(origin: .zero, size: size), solid(under)))
        let picture = try captured()
        check(picture, (130, 80), is: mixed(under, over, "plusL"), "inside the clip")
        check(picture, (170, 80), is: under, "beside the clip")
        check(picture, (130, 120), is: under, "below the clip")
        check(picture, (230, 80), is: mixed(under, over, "plusL"), "inside the corners")
        check(picture, (202, 52), is: under, "a rounded corner")
        check(picture, (285, 65), is: mixed(under, over, "plusL"), "inside a rounded parent")
        check(picture, (271, 51), is: under, "a corner of the parent")
    }

    func testALayerThatDrawsInPiecesIsMixedAsOnePicture() throws {
        let second = [0.2, 0.2, 0.6], root = SimpleLayer(frame: CGRect(x: 0, y: 0, width: 200, height: 40))
        let parent = swatch(0, "plusL"), child = part(CGRect(x: 0, y: 0, width: 10, height: 20), solid(second))
        parent.addSublayer(child)
        let framed = swatch(40, "plusL")
        (framed.borderWidth, framed.borderColor) = (4, solid(second))
        let painted = swatch(80, "plusL")
        painted.magnificationFilter = .nearest
        painted.contents = try XCTUnwrap(LoomPixelImage(width: 2, height: 1, bytesPerRow: 8, pixels: [153, 51, 51, 255, 0, 0, 0, 0]))
        let cut = swatch(120, "plusL"), mask = LoomEffects.shapeLayer(scale: 1)
        mask.path = LoomEffects.ellipsesPath([CGRect(x: 0, y: 0, width: 20, height: 20)])
        cut.mask = mask
        let revealed = swatch(160, "plusL"), window = SimpleLayer(frame: CGRect(x: 0, y: 0, width: 10, height: 20))
        (window.name, window.backgroundColor, window.cornerRadius) = (LoomKeyframeMirrorSampling.maskName, .black, 5)
        revealed.mask = window
        for layer in [parent, framed, painted, cut, revealed] { root.addSublayer(layer) }
        try hosted(root, over: ground(CGRect(origin: .zero, size: size), solid(under)))
        let picture = try captured()
        check(picture, (105, 60), is: mixed(under, second, "plusL"), "a sublayer")
        check(picture, (115, 60), is: mixed(under, over, "plusL"), "the layer beside its sublayer")
        check(picture, (142, 60), is: mixed(under, second, "plusL"), "a border")
        check(picture, (150, 60), is: mixed(under, over, "plusL"), "inside the border")
        check(picture, (184, 60), is: mixed(under, second, "plusL"), "a picture over a fill")
        check(picture, (196, 60), is: mixed(under, over, "plusL"), "the fill beside the picture")
        check(picture, (230, 60), is: mixed(under, over, "plusL"), "a masked layer")
        check(picture, (221, 51), is: under, "outside the mask")
        check(picture, (265, 60), is: mixed(under, over, "plusL"), "a revealed layer")
        check(picture, (260, 50), is: under, "outside the corner of the reveal")
        check(picture, (275, 60), is: under, "outside the reveal")
    }

    func testAHostedPatternUnderARoundedCardStillSeesWhatIsBelowTheCard() throws {
        let film = LoomHostedArtwork(), tile = SimpleLayer(frame: CGRect(x: 0, y: 0, width: 100, height: 80))
        (tile.backgroundColor, tile.compositingFilter) = (solid(over), "plusL")
        film.layer.addSublayer(tile)
        let source = """
        ZStack(alignment: .topLeading) {
            Rect().fill("#3399cc").frame(width: 400, height: 300)
            ZStack { Media("film").frame(width: 100, height: 80) }.cornerRadius(30).clip().margin(leading: 100, top: 50)
        }
        """
        try show(page(source) { _ in film })
        let picture = try captured()
        check(picture, (150, 90), is: mixed(under, over, "plusL"), "inside the card")
        check(picture, (102, 52), is: under, "a rounded corner of the card")
    }

    func testAMixedLayerOverNothingKeepsItsOwnColor() throws {
        hold(Desktop.drawsFrames, true) { Desktop.drawsFrames = $0 }
        let back = LoomHostView(frame: CGRect(x: 0, y: 0, width: 200, height: 100)), layer = swatch(0, "overlayBlendMode", opacity: 0.5)
        layer.frame = CGRect(x: 0, y: 0, width: 80, height: 40)
        back.addSubview(ground(CGRect(x: 100, y: 50, width: 40, height: 40), solid(under)))
        try hosted(layer, over: back)
        let image = try XCTUnwrap(stage.screen.picture(of: try XCTUnwrap(stage.screen.runtime.root), scale: 1))
        func check(_ x: Int, _ expected: [Double], _ alpha: Double, _ message: String) {
            let drawn = image.pixels[(70 * image.bytesPerRow + x * 4)...].prefix(4).map(Double.init)
            for (value, channel) in zip(drawn, [expected[2], expected[1], expected[0], 1]) {
                XCTAssertEqual(value, channel * alpha * 255, accuracy: 1.5, "\(message): \(drawn)")
            }
        }
        check(120, mixed(under, over, "overlayBlendMode", 0.5), 1, "over a color")
        check(160, over, 0.5, "over nothing")
    }

    private func playing(_ target: LoomHostView, _ frames: LoomKeyframes, _ check: (_ pass: (Double) -> Void) throws -> Void) throws {
        try staged { back, pass in
            back.addSubview(target)
            target.applyKeyframes(frames, LoomKeyframeMirrorOptions(maximumDuration: 60, maximumRepeats: 1), completion: nil)
            try check(pass)
            target.removeKeyframes()
        }
    }

    private func staged(_ check: (_ back: LoomHostView, _ pass: @escaping (Double) -> Void) throws -> Void) throws {
        let drew = Desktop.drawsFrames, clock = LoomHostMotion.now
        var now = max(clock(), LoomHostMotion.latest)
        LoomHostMotion.now = { now }
        Desktop.drawsFrames = true
        defer { (Desktop.drawsFrames, LoomHostMotion.now) = (drew, clock) }
        let back = ground(CGRect(origin: .zero, size: size), .white)
        try show(back)
        try check(back) { seconds in
            now += seconds
            self.draw()
        }
    }

    private func still(_ values: [String: Double], inverted: Bool = false) -> LoomKeyframes {
        var frames = LoomKeyframes(values: values.mapValues { [$0, $0] }, duration: 1, repeatCount: 0, autoreverse: false, delay: 0, timing: .named("linear"))
        frames.maskInverted = inverted
        return frames
    }

    private func page() throws -> LoomHostView {
        let page = ground(CGRect(x: 100, y: 50, width: 200, height: 160), red)
        page.addSubview(try self.page("meta background = \"clear\"\nRect().fill(\"#0000ff\").frame(width: 100, height: 160).id(\"half\")", frame: CGRect(x: 0, y: 0, width: 100, height: 160)))
        return page
    }

    func testAnAnimationEndsOnTimeInItsWindowWithoutFrames() throws {
        let own = Desktop.window, layer = SimpleLayer(frame: CGRect(x: 0, y: 0, width: 20, height: 20)), start = LoomHostClock.now
        try hosted(layer)
        var ended: (window: HostWindow, finished: Bool, after: Double)?
        let done = expectation(description: "ended")
        layer.apply(.named("linear", 0.1), keyPath: "opacity", from: 0, to: 1) {
            ended = (Desktop.window, $0, LoomHostClock.now - start)
            done.fulfill()
        }
        Desktop.window = HostWindow(id: 7)
        defer { Desktop.window = own }
        wait(for: [done], timeout: 10)
        XCTAssertTrue(ended?.window === own)
        XCTAssertEqual(ended?.finished, true)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(ended).after, 0.099)
    }

    func testAWindowPopsFromItsFirstFrameInItsStage() throws {
        let clock = LoomHostMotion.now, call = LoomPresentedWindow(size: size), content = ground(.zero, red)
        var now = max(clock(), LoomHostMotion.latest)
        LoomHostMotion.now = { now }
        defer { LoomHostMotion.now = clock }
        call.fill(with: content)
        (window, stage) = (call, try DesktopStage(call, title: "Call"))
        stage.show()
        func drawn(after seconds: Double) -> [Double]? {
            now += seconds
            frame(Float(size.width), Float(size.height), 1, LoomHostClock.now)
            return shown("fill").first.map { view in ["opacity", "width", "height", "left", "top"].compactMap { view[$0]?.asDouble } }
        }
        func assertDrawn(after seconds: Double, opacity: Double, scale: Double, line: UInt = #line) {
            let view = drawn(after: seconds) ?? []
            XCTAssertEqual(view.count, 5, line: line)
            for (value, expected) in zip(view, [opacity, 400 * scale, 300 * scale, 200 - 200 * scale, 150 - 150 * scale]) { XCTAssertEqual(value, expected, accuracy: 0.01, line: line) }
        }
        LoomWindowPop.show(call, content: content)
        XCTAssertNil(drawn(after: 5), "the first frame shows the start of the motion, however long the window took to open")
        assertDrawn(after: 0.1, opacity: 0.8024, scale: 1 + 0.04 * 0.76823)
        assertDrawn(after: 0.201, opacity: 1, scale: 1)
        LoomWindowPop.hide(call, content: content)
        assertDrawn(after: 0.15, opacity: 1 - 0.8024, scale: 1.02)
        XCTAssertNil(drawn(after: 0.151))
    }

    func testAHostedLayerLiesAtThePlaceOfItsElement() throws {
        let source = """
        state shift = 0
        ZStack(alignment: .topLeading) {
            Rect().fill("#ffffff").frame(width: 400, height: 300)
            ZStack(alignment: .topLeading) {
                Media("film").frame(width: 100, height: 80)
                Rect().fill("#00ff00").frame(width: 20, height: 20).margin(leading: 40, top: 30)
            }.cornerRadius(30).clip().margin(leading: 100 + shift, top: 50)
        }
        """
        let film = LoomHostedArtwork(part(.zero, blue)), page = try self.page(source) { $0.kind == .media ? film : nil }
        try show(page)
        XCTAssertEqual(try colors([(125, 65), (150, 90), (102, 52), (198, 128)]), ["blue", "green", "clear", "clear"])
        film.layer.backgroundColor = red
        XCTAssertEqual(try colors([(125, 65), (150, 90)]), ["red", "green"])
        page.runtime.set("shift", .int(150))
        page.updateNow()
        XCTAssertEqual(try colors([(125, 65), (275, 65), (300, 90)]), ["clear", "red", "green"])
        page.hostedLayers = nil
        XCTAssertEqual(try colors([(300, 90)]), ["green"])
    }

    private func press(_ x: Float, _ y: Float, button: UInt32 = 0) {
        mouse(1, x, y, button, 1, 0)
        mouse(2, x, y, button, 1, 0)
    }

    func testAPictureTheAppPutsOnAnElementLeavesTheGroundAndThePressToThePage() throws {
        let handlers = ".onTap { taps += 1 }.onMenu { menus += 1 }", state = "state taps = 0\nstate menus = 0\n"
        let source = state + "ZStack(alignment: .topLeading) { Rect().fill(\"#ff0000\").frame(width: 400, height: 300); Media(\"film\").frame(width: 100, height: 80).margin(leading: 100, top: 50)\(handlers); Media(\"card\").frame(width: 60, height: 40).margin(leading: 300, top: 200) }.onTap { taps += 10 }"
        let film = LoomHostedArtwork()
        film.layer.addSublayer(part(CGRect(x: 0, y: 0, width: 20, height: 20), blue))
        let page = try page(source) { $0.style.image == "film" ? film : nil }
        let card = try self.page(state + "Rect().fill(\"#0000ff\")" + handlers) { _ in nil }
        card.passesThroughNonInteractive = true
        page.media = { element, _ in element.style.image == "card" ? LoomViewSlot(card) : nil }
        try show(page)
        XCTAssertEqual(try colors([(110, 60), (190, 120)]), ["blue", "red"])
        press(190, 120)
        press(50, 250)
        press(330, 220)
        press(190, 120, button: 1)
        press(330, 220, button: 1)
        XCTAssertEqual([page, card].flatMap { view in ["taps", "menus"].map { (view.surface as? Screen)?.runtime.value(of: $0)?.asDouble } }, [11, 1, 1, 1])
    }

    func testADocumentInALayerOfTheAppStaysInItsPlaceAndLeavesTheDragToTheElement() throws {
        let source = "state heard = \"\"\nZStack(alignment: .topLeading) { Media(\"canvas\").frame(width: 200, height: 100).margin(leading: 100, top: 50).onPress { heard += pressed ? \"down \" : \"up \" }.onDrag { if !ended { heard += \"drag \" } }.dragThreshold(0) }.fillWidth().fillHeight()"
        for inset in [0, 40] as [CGFloat] {
            let stage = LoomHostedArtwork(), photo = LoomLayerHost(document: try LoomCompiler.compile("Rect().fill(\"#0000ff\")"), size: CGSize(width: 200 - 2 * inset, height: 100), trust: .app)
            stage.layer.addSublayer(photo.layer)
            photo.layer.position.x = inset
            let page = try page(source) { _ in stage }
            try show(page)
            XCTAssertEqual(try colors([(102, 60), (150, 90), (250, 90), (298, 60)]), inset == 0 ? ["blue", "blue", "blue", "blue"] : ["clear", "blue", "blue", "clear"])
            mouse(1, 150, 90, 0, 1, 0)
            mouse(0, 170, 95, 1, 1, 0)
            mouse(2, 170, 95, 0, 1, 0)
            XCTAssertEqual(page.runtime.value(of: "heard")?.asString, "down drag up ", "\(inset)")
        }
    }

    private func filmUnderASquare(_ ground: String = "#ffffff", square: Bool = true) -> String {
        let overlay = ##"Rect().fill("#00ff00").frame(width: 20, height: 20).margin(leading: 140, top: 80)"##
        return """
        ZStack(alignment: .topLeading) {
            Rect().fill("\(ground)").frame(width: 400, height: 300)
            Media("film").frame(width: 100, height: 80).margin(leading: 100, top: 50)
            \(square ? overlay : "")
        }
        """
    }

    func testAFilmLiesUnderThePageAndIsCutByTheCornersOfItsPlayer() throws {
        let film = LoomHostedArtwork(), page = try self.page(filmUnderASquare()) { $0.kind == .media ? film : nil }
        let bounds = CGRect(x: 0, y: 0, width: 100, height: 80)
        let player = SimpleLayer(frame: bounds), badge = part(CGRect(x: 20, y: 10, width: 60, height: 40), red)
        [part(bounds, blue), badge].forEach(player.addSublayer)
        film.layer.addSublayer(player)
        try show(page)
        let corners = [(102, 52), (197, 52), (102, 127), (197, 127)], inside = [(150, 90), (110, 90), (125, 65)]
        XCTAssertEqual(try colors(corners + inside), ["blue", "blue", "blue", "blue", "green", "blue", "red"])
        let mask = LoomEffects.shapeLayer(scale: 1)
        mask.frame = bounds
        mask.path = LoomImageOptions(topLeft: 30, topRight: 0, bottomLeft: 12, bottomRight: 30).cornerPath(in: bounds)
        player.mask = mask
        XCTAssertEqual(try colors(corners + inside), ["clear", "blue", "clear", "clear", "green", "blue", "red"])
        XCTAssertEqual(try colors([(106, 56), (108, 121)]), ["clear", "blue"])
        (player.mask, player.cornerRadius, player.masksToBounds) = (nil, 30, true)
        XCTAssertEqual(try colors(corners + inside), ["clear", "clear", "clear", "clear", "green", "blue", "red"])
        player.masksToBounds = false
        XCTAssertEqual(try colors(corners), ["blue", "blue", "blue", "blue"])
    }

    func testAPartThatSticksOutOfAFilmOrHasAMaskIsDrawnOverThePage() throws {
        let film = LoomHostedArtwork(), page = try self.page(filmUnderASquare()) { $0.kind == .media ? film : nil }
        let badge = part(CGRect(x: 41, y: 10, width: 60, height: 40), red)
        [part(CGRect(x: 0, y: 0, width: 100, height: 80), blue), badge].forEach(film.layer.addSublayer)
        try show(page)
        XCTAssertEqual(try colors([(110, 65), (150, 90), (200, 65)]), ["blue", "red", "red"])
        badge.frame.origin.x = 0
        XCTAssertEqual(try colors([(110, 65), (150, 90), (205, 65)]), ["red", "green", "clear"])
        badge.cut(by: try XCTUnwrap(LoomShapePath(data: "M0 0L60 0L0 40Z")), size: badge.bounds.size)
        XCTAssertEqual(try colors([(110, 65), (150, 90), (155, 95)]), ["red", "blue", "blue"])
    }

    func testAFilmInAScaledCardLiesUnderThePage() throws {
        for keys in ["", ".keyframes(scale: [1, 1], times: [0, 1], duration: 0.8)"] {
            let film = LoomHostedArtwork()
            let badge = part(CGRect(x: 100.0 / 38 * 21, y: 0, width: 100.0 / 38 * 17, height: 80), red)
            let card = "ZStack(alignment: .topLeading) { Media(\"film\").frame(width: 100, height: 80); Rect().fill(\"#00ff00\").frame(width: 20, height: 20).margin(leading: 40, top: 30) }"
            let page = try page("ZStack(alignment: .topLeading) { ZStack { \(card)\(keys) }.frame(width: 100, height: 80).scale(0.5).margin(leading: 100, top: 50) }") { $0.kind == .media ? film : nil }
            [part(CGRect(x: 0, y: 0, width: 100, height: 80), blue), badge].forEach(film.layer.addSublayer)
            try show(page)
            XCTAssertEqual(try colors([(150, 90), (130, 75), (170, 105), (110, 60), (190, 120)]), ["green", "blue", "red", "clear", "clear"], keys)
            badge.frame.origin.x = 80
            XCTAssertEqual(try colors([(150, 90), (170, 90), (182, 90), (188, 90)]), ["blue", "red", "red", "clear"], keys)
        }
    }

    func testAPartComesAndGoesInAFilmUnderThePage() throws {
        for isDocument in [false, true] {
            let film = LoomHostedArtwork(), page = try self.page(filmUnderASquare()) { $0.kind == .media ? film : nil }
            let badge = part(CGRect(x: 0, y: 0, width: 45, height: 80), red)
            let photo = LoomLayerHost(document: try LoomCompiler.compile("Rect().fill(\"#0000ff\")"), size: CGSize(width: 100, height: 80), trust: .app)
            film.layer.addSublayer(isDocument ? photo.layer : part(CGRect(x: 0, y: 0, width: 100, height: 80), blue))
            try show(page)
            for isThere in [true, false, true, false] {
                if isThere { film.layer.addSublayer(badge) } else { badge.removeFromSuperlayer() }
                XCTAssertEqual(try colors([(125, 65), (150, 90), (175, 65)]), [isThere ? "red" : "blue", "green", "blue"], "\(isDocument)")
            }
        }
    }

    func testAPartOfAFilmFadesInWithoutThePage() throws {
        try staged { back, pass in
            let film = LoomHostedArtwork(), page = try self.page(filmUnderASquare("#ff0000")) { $0.kind == .media ? film : nil }
            let badge = part(CGRect(x: 0, y: 0, width: 45, height: 80), .white)
            [self.part(CGRect(x: 0, y: 0, width: 100, height: 80), self.blue), badge].forEach(film.layer.addSublayer)
            back.addSubview(page)
            pass(0)
            badge.apply(.named("linear", 1), keyPath: "opacity", from: 0, to: 1) { _ in }
            for step in 0 ... 4 {
                XCTAssertEqual(try colors([(20, 20), (190, 60), (150, 90)]), ["red", "blue", "green"], "\(step)")
                XCTAssertEqual(Double(try captured().rgb(105, 55).r), 255 * Double(step) / 4, accuracy: 2)
                pass(0.25)
            }
        }
    }

    private func wrong(_ center: (x: Int, y: Int)) throws -> [String] {
        let picture = try captured()
        return stride(from: 2, to: Int(size.width), by: 4).flatMap { x in
            stride(from: 2, to: Int(size.height), by: 4).compactMap { y in
                let distance = hypot(Double(x - center.x) + 0.5, Double(y - center.y) + 0.5), color = picture.rgb(x, y), drawn = color.g < 128
                return abs(distance - 50) < 2 || drawn == (distance < 50) ? nil : "\(x),\(y)"
            }
        }
    }

    private let edges = [(-20, 150), (15, 150), (40, 150), (420, 150), (385, 150), (360, 150), (200, -20), (200, 15), (200, 40), (200, 320), (200, 285), (200, 260), (20, 20), (385, 285)]

    private func stays(_ view: LoomHostView, _ name: String, isPicture: Bool = false, move: (CGPoint) -> Void) throws {
        move(CGPoint(x: 150, y: 100))
        try show(view)
        XCTAssertEqual(try wrong((200, 150)), [], name)
        for (x, y) in edges {
            move(CGPoint(x: x - 50, y: y - 50))
            if isPicture { try show(view) } else { draw() }
            XCTAssertEqual(try wrong((x, y)), [], "\(name) at \(x),\(y)")
        }
    }

    func testOnlyANewVisiblePictureAsksForAFrame() throws {
        let parent = SimpleLayer(), host = LoomLayerView(parent), layer = SimpleLayer(), image = try tile()
        parent.shownIn = host; parent.addSublayer(layer)
        var asks = 0, visits = 0
        func read(_ clip: CGRect = .zero) -> [Int] { host.parts(in: clip) { visits += 1; $0.append(visits) } }
        hold(LoomHostMotion.onNeedsFrame, { asks += 1 }) { LoomHostMotion.onNeedsFrame = $0 }
        for _ in 0...100 { (host.alphaValue, layer.backgroundColor, layer.borderColor, layer.contentsTint, layer.contents) = (1, nil, .black, nil, image) }
        for _ in 0..<100 { XCTAssertEqual(read(), [1]) }
        XCTAssertEqual(asks, 1)
        (parent.isHidden, layer.contents) = (true, try tile([0, 0, 255, 255]))
        XCTAssertEqual(read(), [2])
        XCTAssertEqual(read(.infinite), [3])
        XCTAssertEqual(asks, 2)
        (parent.isHidden, layer.contents) = (false, nil)
        XCTAssertEqual(asks, 4)
        host.alphaValue = 0.5
        XCTAssertEqual(asks, 5)
    }

    private func tile(_ color: [UInt8] = [255, 0, 0, 255]) throws -> LoomPixelImage {
        try XCTUnwrap(LoomPixelImage(width: 2, height: 2, bytesPerRow: 8, pixels: (0..<4).flatMap { _ in color }))
    }

    func testACircleOfLayersStaysRoundAtTheEdgeOfTheWindow() throws {
        for (masks, isPicture) in [(true, false), (false, false), (true, true)] {
            let root = SimpleLayer(frame: CGRect(origin: .zero, size: size)), circle = SimpleLayer(frame: CGRect(x: 0, y: 0, width: 100, height: 100)), picture = SimpleLayer(frame: circle.bounds)
            (circle.cornerRadius, circle.masksToBounds) = (50, masks)
            if isPicture { picture.contents = try tile() } else { (masks ? picture : circle).backgroundColor = red }
            circle.addSublayer(picture)
            root.addSublayer(circle)
            try stays(LoomLayerView(root), isPicture ? "picture" : masks ? "clip" : "fill", isPicture: isPicture) { circle.frame.origin = $0 }
        }
    }

    func testACircleOfViewsStaysRoundAtTheEdgeOfTheWindow() throws {
        for masks in [true, false] {
            let page = LoomHostView(frame: CGRect(origin: .zero, size: size)), circle = LoomHostView(frame: CGRect(x: 0, y: 0, width: 100, height: 100)), child = LoomHostView(frame: circle.bounds)
            (circle.cornerRadius, circle.masksToBounds) = (50, masks)
            (masks ? child : circle).backgroundColor = red
            circle.addSubview(child)
            page.addSubview(circle)
            try stays(page, masks ? "clip" : "fill") { circle.frame.origin = $0 }
        }
    }

    func testAFilmInADocumentStaysRoundAtTheEdgeOfTheWindow() throws {
        for (clip, name, isPicture) in [(".cornerRadius(50).clip()", "clip of the document", false), ("", "clip of the player", false), (".cornerRadius(50).clip()", "picture in the document", true), ("", "picture in the player", true)] {
            let source = """
            state x = 150
            state y = 100
            on move(left, top) { x = left y = top }
            ZStack(alignment: .topLeading) { ZStack { Media("film").frame(width: 100, height: 100) }.frame(width: 100, height: 100)\(clip).offset(x: x, y: y) }.frame(width: 400, height: 300, alignment: .topLeading)
            """
            let film = LoomHostedArtwork(), page = try self.page(source) { $0.kind == .media ? film : nil }
            let player = SimpleLayer(frame: CGRect(x: 0, y: 0, width: 100, height: 100)), picture = SimpleLayer(frame: player.bounds)
            if isPicture { picture.contents = try tile() } else { picture.backgroundColor = red }
            player.addSublayer(picture)
            if clip.isEmpty { (player.cornerRadius, player.masksToBounds) = (50, true) }
            film.layer.addSublayer(player)
            try stays(page, name, isPicture: isPicture) { page.handle("move", [.double(Double($0.x)), .double(Double($0.y))]) }
        }
    }

    private final class Sized: LoomLayerProvider {
        let layer = SimpleLayer()
        var sizes: [CGSize] = []
        var nativeContent: LoomHostLayer { layer }
        init() { layer.backgroundColor = LoomColor.loomSRGB(red: 0, green: 0, blue: 1, alpha: 1) }
        func update(_ element: Element, size: CGSize, scale: CGFloat, space: LoomColorSpace, theme: LoomTheme) { sizes.append(size) }
    }

    func testAHostedLayerIsFoundByTheElementItStandsFor() throws {
        let films = ["a": Sized(), "b": Sized()]
        let page = try page("""
        state shows = true
        HStack(spacing: 0) { if shows { Media("a").frame(width: 40, height: 20).id("a") } Media("b").frame(width: 40, height: 20).id("b") }
        """) { films[$0.style.image] }
        try show(page)
        draw()
        let first = try XCTUnwrap(page.element(id: "a")), second = try XCTUnwrap(page.element(id: "b"))
        XCTAssertNotNil(page.layer(of: first))
        XCTAssertTrue(page.layer(of: first) === films["a"]?.layer.superlayer)
        XCTAssertTrue(page.layer(of: second) === films["b"]?.layer.superlayer)
        page.set("shows", .bool(false))
        page.updateNow()
        draw()
        XCTAssertNil(page.layer(of: first))
        XCTAssertNotNil(page.layer(of: second))
    }

    func testAHostedViewFadesWithItsPageWhereverTheFadeStands() throws {
        let fade = ".opacity(shown).animation(duration: 0.4, curve: \"linear\")"
        for count in [3, 5, 12] {
            let views = ["own": ground(.zero, .black), "outer": ground(.zero, .black)]
            let page = LoomView(document: try LoomCompiler.compile("""
            meta background = "#ffffff"
            state shown = 1
            ZStack(alignment: .topLeading) {
                Media("own").frame(width: 60, height: 60)\(fade)
                ZStack { Media("outer").frame(width: 60, height: 60) }\(fade).margin(leading: 100)
                Rect().fill("#000000").frame(width: 60, height: 60)\(fade).margin(leading: 200)
            }.fillWidth().fillHeight()
            """), frame: CGRect(origin: .zero, size: size), media: { element, _ in views[element.style.image].map { LoomHostedControl($0, opacity: true) } }, trust: .app)
            try show(page)
            page.set("shown", .double(0))
            page.updateNow()
            let shown = try captured { _ in stageFrames(self.size, count, step: 0.05) }, levels = [30, 130, 230].map { Int(shown.rgb($0, 30).r) }
            XCTAssertEqual(levels[0], levels[2], accuracy: 2, "\(count): \(levels)")
            XCTAssertEqual(levels[1], levels[2], accuracy: 2, "\(count): \(levels)")
            XCTAssertEqual(levels[2] > 0 && levels[2] < 255, count < 12, "\(count): \(levels)")
        }
    }

    func testAPageShowsEveryNewPictureOfALayerThatComesAndGoes() throws {
        hold(RustHostedPage.isOn, true) { RustHostedPage.isOn = $0 }
        let (red, blue) = try (tile([0, 0, 255, 255]), tile())
        let turn = { (page: LoomView, _: SimpleLayer) in _ = page.handle("turn", []) }
        let steps: [(name: String, color: String, act: (LoomView, SimpleLayer) -> Void)] = [
            ("before it comes", "green", { _, _ in }), ("it comes", "red", turn), ("a new picture", "blue", { $1.contents = blue }),
            ("the first again", "red", { $1.contents = red }), ("it goes", "green", turn), ("it comes back", "red", turn),
        ]
        for media in ["Media(\"film\")", "Tinted(name: \"film\")"] { for end in steps.indices {
            let film = LoomHostedArtwork(), source = """
            state on = false
            on turn { on = !on }
            ZStack(alignment: .topLeading) {
                Rect().fill("#00ff00").frame(width: 400, height: 300)
                if on { \(media).frame(width: 100, height: 80).margin(leading: 100, top: 50) }
            }.fillWidth().fillHeight()
            """
            let page = LoomView(document: try LoomCompiler.compile(source, prelude: "component Tinted(name) { Media(name) }"), context: LoomUIContext(theme: .light, localize: { $0 }), frame: CGRect(origin: .zero, size: size), trust: .app)
            film.layer.contents = red
            page.hostedLayers = { $0.kind == .media ? film : nil }
            try show(page)
            var left = steps[...end]
            let shown = try colors([(150, 90), (50, 90)]) { _ in
                while let step = left.popFirst() {
                    step.act(page, film.layer)
                    self.draw()
                }
                self.draw()
            }
            XCTAssertEqual(shown, [steps[end].color, "green"], "\(media), \(steps[end].name)")
        } }
    }

    func testAHostedLayerTakesTheTransformsAroundItOnce() throws {
        let points = [(200, 150), (152, 150), (174, 150), (178, 150), (222, 150), (228, 150), (200, 112), (200, 128), (200, 132), (200, 168), (200, 172)]
        let halved = [true, false, false, true, true, false, false, false, true, true, false]
        let cases: [(own: String, outer: String, shown: [Bool])] = [
            ("", "", points.map { _ in true }),
            (".scale(0.5)", "", halved),
            ("", ".scale(0.5)", halved),
            (".rotation(90)", "", [true, false] + points.dropFirst(2).map { _ in true }),
            (".scale(x: 0.5, y: 1)", ".scale(x: 1, y: 0.5)", halved),
        ]
        for (own, outer, shown) in cases { for isBelow in [false, true] {
            let film = Sized(), source = """
            ZStack(alignment: .topLeading) {
                ZStack { Media("film").frame(width: 100, height: 80)\(own) }.frame(width: 100, height: 80)\(outer).margin(leading: 150, top: 110)
            }.fillWidth().fillHeight()
            """
            let page = try page(source) { _ in film }
            page.updateNow()
            let place = try XCTUnwrap(film.layer.superlayer)
            if isBelow { place.zPosition = -1 }
            try show(page)
            XCTAssertEqual(try colors(points).map { $0 == "blue" }, shown, "\(own)\(outer) \(isBelow)")
            XCTAssertEqual(Set(film.sizes.map { "\($0.width) \($0.height)" }), ["100.0 80.0"], own + outer)
        } }
    }

    func testAScaledHostedLayerIsDrawnWholeAtTheEdgeOfTheWindow() throws {
        let film = Sized(), source = """
        ZStack(alignment: .topLeading) { Media("film").frame(width: 1000, height: 80).scale(0.3).anchor(.topLeading) }.fillWidth().fillHeight()
        """
        try show(page(source) { _ in film })
        XCTAssertEqual(try colors([(10, 10), (290, 10), (290, 20), (310, 10), (10, 30)]).map { $0 == "blue" }, [true, true, true, false, false])
    }

    func testARustPageDrawsAPictureLayerOfTheAppAsSwift() throws {
        let was = RustHostedPage.isOn
        defer { RustHostedPage.isOn = was }
        for (second, isRound, inRust) in [("film:b", false, true), ("film:b", true, false), ("film:a:tint", false, false)] {
            let source = "component Tinted(name) { Media(name).color(\"text\") }\nZStack(alignment: .topLeading) { Tinted(\"film:a:tint\").frame(width: 48, height: 48).margin(leading: 30, top: 20); Tinted(\"\(second)\").frame(width: 60, height: 40).margin(leading: 120, top: 70); Rect().fill(\"#00ff00\").frame(width: 20, height: 20).margin(leading: 40, top: 30) }.fillWidth().fillHeight()"
            let shown = try [true, false].map { rust in
                RustHostedPage.isOn = rust
                let films = [LoomHostedArtwork(), LoomHostedArtwork()], page = try page(source) { films[$0.frame.width == 48 ? 0 : 1] }
                for film in films {
                    film.layer.contents = try XCTUnwrap(LoomPixelImage(width: 1, height: 1, bytesPerRow: 4, pixels: [255, 255, 0, 255]))
                    if isRound { (film.layer.cornerRadius, film.layer.masksToBounds) = (12, true) }
                }
                try show(page)
                let red = try tile()
                return try captureData(size, 1) { step in
                    XCTAssertEqual((page.surface as? Screen)?.drawsRustPage, rust && inRust, "\(second) \(isRound) \(step)")
                    if step == 1 { films.forEach { $0.layer.contents = red } }
                    return step < 3
                }
            }
            XCTAssertEqual(shown[0], shown[1], "\(second) \(isRound)")
            let picture = try XCTUnwrap(TestPNG.decode(shown[1]))
            XCTAssertEqual([(32, 22), (50, 40), (76, 66), (122, 72), (178, 108), (90, 40)].map { picture.rgb($0, $1).g == 0 }, [!isRound, false, !isRound, !isRound, !isRound, false])
        }
    }

    func testAPointerRestingOverARustPageAsksForNoFurtherFrame() throws {
        hold(RustHostedPage.isOn, true) { RustHostedPage.isOn = $0 }
        let source = ##"Rect().fill("#00ff00").onHover { }.fillWidth().fillHeight()"##
        let view = try page(source) { _ in nil }
        try show(view)
        let screen = try XCTUnwrap(view.surface as? Screen)
        screen.hover(CGPoint(x: 100, y: 100))
        draw()
        XCTAssertTrue(screen.drawsRustPage)
        XCTAssertFalse(screen.awaitsFrame)
    }

    func testAMirroredRevealClipsAViewAndItsDocument() throws {
        let frames = LoomKeyframes(values: ["maskWidth": [40, 200], "maskHeight": [40, 160], "maskRadius": [20, 0]], duration: 1, repeatCount: 0, autoreverse: false, delay: 0, timing: .named("linear"))
        let points = [(190, 130), (210, 130), (181, 111), (150, 130), (145, 85), (105, 55)]
        let page = try page()
        try playing(page, frames) { pass in
            pass(0)
            XCTAssertEqual(try colors(points), ["blue", "red", "clear", "clear", "clear", "clear"])
            pass(0.5)
            XCTAssertEqual(try colors(points), ["blue", "red", "blue", "blue", "blue", "clear"])
            XCTAssertEqual(try colors([(141, 81), (258, 178)]), ["clear", "clear"], "the corners are round")
            pass(1)
            XCTAssertEqual(try colors(points), ["blue", "red", "blue", "blue", "blue", "blue"])
            page.removeKeyframes()
            pass(0)
            XCTAssertEqual(try colors([(101, 51), (299, 209)]), ["blue", "red"])
            XCTAssertTrue(shown("members").allSatisfy { $0["members"] == nil })
        }
    }

    func testAMirroredMaskShowsTheCurveOfItsCorners() throws {
        func mask(_ e: Element) -> LoomKeyframes? {
            if let frames = e.style.keyframes, frames.values["maskRadius"] != nil { return frames }
            return e.children.lazy.compactMap(mask).first
        }
        for isContinuous in [false, true] {
            var frames = still(["maskWidth": 120, "maskHeight": 120, "maskRadius": 40])
            (frames.maskContinuous, frames.maskCircular) = (isContinuous, !isContinuous)
            try playing(page(), frames) { pass in
                pass(0)
                XCTAssertEqual(mask(stage.screen.runtime.root).map { [$0.maskContinuous, $0.maskCircular] }, [isContinuous, !isContinuous])
            }
        }
    }

    func testAPopoverGrowsOrIsUncoveredFromItsSource() throws {
        let points = [(50, 200), (72, 206), (84, 200), (110, 120), (290, 60)]
        for (motion, start) in [(LoomPopoverSurface.Motion.classic, "clear"), (.reveal, "red")] {
            try staged { back, pass in
                let page = try page(), surface = LoomPopoverSurface(page, in: back, frame: page.frame, corner: 0, background: red)
                surface.appear(motion, from: CGRect(x: 20, y: 180, width: 60, height: 40), of: back) { _ in }
                pass(0)
                XCTAssertEqual(try colors(points), [start, start, "clear", "clear", "clear"])
                pass(0.08)
                XCTAssertNotEqual(try colors([(75, 175)]), ["clear"], "between the source and the end")
                pass(1)
                XCTAssertEqual(Array(try colors(points).suffix(2)), ["blue", "red"])
                XCTAssertEqual(try colors([(50, 200), (75, 175)]), ["clear", "clear"])
                surface.remove()
                pass(0)
                XCTAssertEqual(try colors(points), Array(repeating: "clear", count: 5))
            }
        }
    }

    func testAPopoverIsUncoveredFromItsCornerWithRoundCorners() throws {
        try staged { back, pass in
            let page = try page(), surface = LoomPopoverSurface(page, in: back, frame: page.frame, corner: 24, background: red)
            surface.appear(.bottomRight, from: page.bounds, of: page) { _ in }
            pass(0)
            pass(0.07)
            let part = page.shownFrame, middle = Int(part.midY)
            XCTAssertTrue(part.minX > 105 && part.minX < 195 && part.minY > 60 && part.minY < 150, "\(part)")
            let edge = [(Int(part.minX) + 3, middle), (195, middle), (205, middle), (295, middle), (250, Int(part.minY) + 3)], outside = [(Int(part.minX) + 2, Int(part.minY) + 2), (297, Int(part.minY) + 2), (297, 207)]
            XCTAssertEqual(try colors(edge), ["blue", "blue", "red", "red", "red"])
            for color in try colors(outside) { XCTAssertFalse(["blue", "red"].contains(color), "\(color)") }
            pass(1)
            XCTAssertEqual(try colors([(103, middle), (195, 60), (205, 60)]), ["blue", "blue", "red"])
            surface.remove()
        }
    }

    private func playBounds(of layer: SimpleLayer) {
        let part = LoomLayerPart(showing: layer.bounds.offsetBy(dx: 0, dy: -4), of: layer.bounds, anchor: layer.anchorPoint), curve = LoomCurve(kind: .timing("linear"), duration: 1, delay: 0)
        layer.apply(curve, keyPath: "position", from: part.position, to: part.position, additive: true)
        layer.apply(curve, keyPath: "bounds", from: part.bounds, to: part.bounds, additive: true)
    }

    func testWhatLiesInACutViewOrLayerIsCutByItsRoundCorners() throws {
        for isLayer in [false, true] {
            try staged { back, pass in
                let card = LoomHostView(frame: CGRect(x: 100, y: 50, width: 200, height: 160))
                var target = try XCTUnwrap(card.layer)
                back.addSubview(card)
                if isLayer {
                    let outer = target
                    card.masksToBounds = false
                    target = SimpleLayer(frame: card.bounds)
                    outer.addSublayer(target)
                    target.addSublayer(part(card.bounds, blue))
                } else {
                    card.addSubview(ground(card.bounds, blue))
                }
                (target.backgroundColor, target.cornerRadius, target.masksToBounds) = (red, 24, true)
                playBounds(of: target)
                pass(0.5)
                XCTAssertEqual(try colors([(101, 51), (299, 51), (200, 47), (200, 60), (200, 208), (101, 204)]), ["clear", "clear", "red", "blue", "clear", "clear"], "\(isLayer)")
                pass(1)
                XCTAssertEqual(try colors([(101, 51), (200, 47), (200, 60), (200, 208)]), ["clear", "clear", "blue", "blue"], "\(isLayer)")
            }
        }
    }

    func testANarrowPartAtARoundCornerIsCutByTheWholeCorner() throws {
        let parts = [CGRect(x: 0, y: 0, width: 94, height: 100), CGRect(x: 94, y: 0, width: 6, height: 100)]
        let picture = try tile()
        for (isLayer, isPicture) in [(false, false), (true, false), (true, true)] {
            let back = ground(CGRect(origin: .zero, size: size), .white), card = LoomHostView(frame: CGRect(x: 100, y: 50, width: 100, height: 100)), target = try XCTUnwrap(card.layer)
            back.addSubview(card)
            (target.cornerRadius, target.masksToBounds) = (30, true)
            for frame in parts {
                if isLayer {
                    let part = SimpleLayer(frame: frame)
                    if isPicture { part.contents = picture } else { part.backgroundColor = blue }
                    target.addSublayer(part)
                } else {
                    card.addSubview(ground(frame, blue))
                }
            }
            try show(back)
            XCTAssertEqual(try colors([(190, 55), (190, 62), (197, 62), (197, 72), (197, 128), (197, 138), (110, 55), (110, 62)]), ["clear", "blue", "clear", "blue", "blue", "clear", "clear", "blue"], "\(isLayer) \(isPicture)")
        }
    }

    func testAFaintViewKeepsItsColoursWhileItsBoundsPlay() throws {
        try staged { back, pass in
            let card = try self.page("meta background = \"clear\"\nZStack(alignment: .topLeading) { Rect().fill(\"#0000ff\").frame(width: 100, height: 160) }.frame(width: 200, height: 160, alignment: .topLeading)", frame: CGRect(x: 100, y: 50, width: 200, height: 160))
            back.addSubview(card)
            (card.backgroundColor, card.alphaValue, card.masksToBounds) = (red, 0.5, true)
            pass(0)
            let points = [(150, 130), (250, 130), (150, 47)], rest = try colors(points)
            XCTAssertEqual(rest[2], "clear")
            let halves = [127, 128].map { ["(r: \($0), g: \($0), b: 255)", "(r: 255, g: \($0), b: \($0))"] }
            XCTAssertTrue(halves.contains(Array(rest.dropLast())), "\(rest): the content lies on the background before both fade")
            try playBounds(of: XCTUnwrap(card.layer))
            pass(0.5)
            XCTAssertNotNil(card.shownContent)
            XCTAssertEqual(try colors(points), [rest[0], rest[1], rest[1]])
        }
    }

    func testACutInsideACutKeepsItsRoundCornersOnFineScreens() throws {
        try staged { back, pass in
            let outer = LoomHostView(frame: CGRect(x: 100, y: 50, width: 200, height: 160)), inner = LoomHostView(frame: CGRect(x: 40, y: 40, width: 120, height: 80))
            back.addSubview(outer)
            outer.addSubview(inner)
            inner.addSubview(ground(inner.bounds, blue))
            for (view, color) in [(outer, red), (inner, LoomColor.loomSRGB(red: 0, green: 1, blue: 0, alpha: 1))] {
                (view.backgroundColor, view.cornerRadius, view.masksToBounds) = (color, 24, true)
                try playBounds(of: XCTUnwrap(view.layer))
            }
            pass(0.5)
            for scale in [1, 1.25, 1.5] {
                XCTAssertEqual(try colors([(102, 48), (200, 47), (142, 88), (200, 87), (200, 100), (142, 163), (200, 168), (102, 204)], at: scale),
                               ["clear", "red", "red", "green", "blue", "red", "red", "clear"], "\(scale)")
            }
        }
    }

    func testAHostedLayerStaysAtItsPlaceWhileItsBoundsPlay() throws {
        try staged { back, pass in
            let film = LoomHostedArtwork(), page = try self.page(filmUnderASquare()) { $0.kind == .media ? film : nil }
            film.layer.addSublayer(part(CGRect(x: 0, y: 0, width: 100, height: 80), blue))
            (film.layer.cornerRadius, film.layer.masksToBounds, film.layer.backgroundColor) = (24, true, red)
            back.addSubview(page)
            pass(0)
            let points = [(102, 52), (198, 52), (150, 47), (110, 90), (150, 90), (150, 128)]
            XCTAssertEqual(try colors(points), ["clear", "clear", "clear", "blue", "green", "blue"])
            playBounds(of: film.layer)
            pass(0.5)
            XCTAssertNotNil(film.layer.shownContent)
            XCTAssertEqual(try colors(points), ["clear", "clear", "red", "blue", "green", "clear"])
            pass(1)
            XCTAssertEqual(try colors(points), ["clear", "clear", "clear", "blue", "green", "blue"])
        }
    }

    func testAPressReachesWhatAnOpeningPopoverShows() throws {
        try staged { back, pass in
            let code = "meta background = \"clear\"\nstate taps = 0\nstate at = -1\nVStack(spacing: 0) { for i in range(4) { Rect().fill(\"#0000ff\").frame(width: 200, height: 40).onTap { taps += 1; at = i } } }"
            let below = try page(code, frame: CGRect(x: 100, y: 50, width: 200, height: 160))
            let card = try page(code, frame: .zero)
            back.addSubview(below)
            let surface = LoomPopoverSurface(card, in: back, frame: below.frame, corner: 0, background: red)
            func state(_ view: LoomView) -> [Double?] { ["taps", "at"].map { (view.surface as? Screen)?.runtime.value(of: $0)?.asDouble } }
            surface.appear(.bottomRight, from: below.bounds, of: below) { _ in }
            pass(0)
            pass(0.02)
            XCTAssertTrue(card.shownFrame.contains(CGPoint(x: 280, y: 190)) && !card.shownFrame.contains(CGPoint(x: 110, y: 60)))
            press(280, 190)
            XCTAssertEqual([state(card), state(below)], [[1, 3], [0, -1]])
            press(110, 60)
            XCTAssertEqual([state(card), state(below)], [[1, 3], [1, 0]])
            pass(1)
            press(110, 60)
            XCTAssertEqual([state(card), state(below)], [[2, 0], [1, 0]])
            surface.fade {}
            pass(0.05)
            press(110, 60)
            XCTAssertEqual([state(card), state(below)], [[2, 0], [2, 0]], "a closing popover acts no second time")
            surface.remove()
        }
    }

    func testTheTranslucentGroundOfAPopoverIsDrawnOnce() throws {
        try staged { back, pass in
            let page = try page()
            page.backgroundColor = .clear
            let surface = LoomPopoverSurface(page, in: back, frame: page.frame, corner: 0, background: LoomColor.loomSRGB(red: 1, green: 0, blue: 0, alpha: 0.5))
            surface.appear(.reveal, from: page.bounds, of: page) { _ in }
            pass(0.05)
            let opening = try colors([(290, 60)])
            pass(1)
            XCTAssertEqual(try colors([(290, 60)]), opening)
            surface.remove()
        }
    }

    func testAPopoverIsDrawnWithItsShadowOverAViewAndADocument() throws {
        for (source, empty) in [("", "clear"), ("Rect().fill(\"#00ff00\").fillWidth().fillHeight()", "green"), ("Media(\"film\").frame(width: 400, height: 300)", "green")] {
            try staged { back, pass in
                if !source.isEmpty {
                    let film = LoomHostedArtwork(part(.zero, .loomSRGB(red: 0, green: 1, blue: 0, alpha: 1)))
                    back.addSubview(try page(source, frame: back.bounds) { $0.kind == .media ? film : nil })
                }
                let page = try page(), surface = LoomPopoverSurface(page, in: back.subviews.first ?? back, frame: page.frame, corner: 0, background: red)
                surface.appear(.reveal, from: CGRect(x: 20, y: 180, width: 60, height: 40), of: back) { _ in }
                pass(0)
                XCTAssertEqual(try colors([(50, 200), (110, 120)]), ["red", empty])
                pass(1)
                let drawn = try colors([(110, 120), (290, 60), (60, 130), (98, 130), (301, 130), (200, 212)])
                XCTAssertEqual(Array(drawn[..<3]), ["blue", "red", empty])
                XCTAssertFalse(drawn[3...].contains(empty), "\(drawn)")
                surface.remove()
            }
        }
    }

    func testAnInvertedMaskAndAMaskInsideIt() throws {
        var frames = LoomKeyframes(values: ["maskWidth": [0, 80], "maskHeight": [0, 80], "maskRadius": [0, 40]], duration: 1, repeatCount: 0, autoreverse: false, delay: 0, timing: .named("linear"))
        frames.maskInverted = true
        let page = try page(), inner = ground(CGRect(x: 140, y: 0, width: 60, height: 60), LoomColor.loomSRGB(red: 0, green: 1, blue: 0, alpha: 1))
        page.addSubview(inner)
        inner.applyKeyframes(still(["maskWidth": 20]), LoomKeyframeMirrorOptions(maximumDuration: 60, maximumRepeats: 1), completion: nil)
        let points = [(195, 130), (205, 130), (175, 130), (225, 130), (270, 80), (245, 80), (101, 51)]
        try playing(page, frames) { pass in
            pass(0)
            XCTAssertEqual(try colors(points), ["blue", "red", "blue", "red", "green", "red", "blue"])
            pass(0.5)
            XCTAssertEqual(try colors(points), ["clear", "clear", "blue", "red", "green", "red", "blue"])
            pass(1)
            XCTAssertEqual(try colors(points), ["clear", "clear", "clear", "clear", "green", "red", "blue"])
        }
    }

    func testAShapeCutsAPage() throws {
        let page = try page()
        page.layer?.cut(by: try XCTUnwrap(LoomShapePath(data: "M0 0L200 0L0 160Z")), size: page.bounds.size)
        try show(page)
        let drawn = try colors([(110, 60), (220, 60), (110, 200), (195, 200), (290, 200), (350, 250)])
        XCTAssertEqual(Array(drawn[..<3]), ["blue", "red", "blue"])
        XCTAssertEqual(Array(drawn[3...]), Array(repeating: drawn[5], count: 3))
    }

    func testAMirroredRevealClipsALayer() throws {
        let layer = part(CGRect(x: 0, y: 0, width: 200, height: 160), red)
        layer.addSublayer(part(CGRect(x: 0, y: 0, width: 100, height: 160), blue))
        let view = LoomLayerView(layer)
        view.frame = CGRect(x: 100, y: 50, width: 200, height: 160)
        let frames = LoomKeyframes(values: ["maskWidth": [40, 200], "maskHeight": [160, 160], "maskX": [40, 0], "scale": [0.5, 1]], duration: 1, repeatCount: 0, autoreverse: false, delay: 0, timing: .named("linear"))
        try playing(view, frames) { pass in
            pass(0)
            XCTAssertEqual(try colors([(205, 130), (215, 130), (225, 130), (235, 130), (195, 130)]), ["clear", "red", "red", "clear", "clear"])
            pass(1)
            XCTAssertEqual(try colors([(101, 51), (299, 209)]), ["blue", "red"])
        }
    }

    func testTheCornersOfAScaledViewAreScaled() throws {
        let page = try page()
        page.cornerRadius = 80
        page.subviews.forEach { $0.removeFromSuperview() }
        try playing(page, still(["scale": 0.5])) { pass in
            pass(0)
            XCTAssertEqual(try colors([(145, 85), (152, 92), (165, 105), (200, 130)]), ["clear", "clear", "red", "red"])
            pass(2)
            XCTAssertEqual(try colors([(110, 60), (115, 65), (130, 80)]), ["clear", "clear", "red"])
        }
    }

    func testAPointOverScaledViewsIsMovedToWhereTheyAreDrawn() throws {
        let page = try page(), inner = LoomHostView(frame: CGRect(x: 140, y: 0, width: 60, height: 60))
        page.addSubview(inner)
        try playing(page, still(["scaleX": 1.5, "scaleY": 1.25])) { pass in
            inner.applyKeyframes(still(["scale": 0.5]), LoomKeyframeMirrorOptions(maximumDuration: 60, maximumRepeats: 1), completion: nil)
            pass(0)
            XCTAssertEqual([CGPoint(x: 110, y: 60), CGPoint(x: 250, y: 60)].map { stage.drawn($0, held: false) }, [CGPoint(x: 65, y: 42.5), CGPoint(x: 290, y: 55)])
            for point in [CGPoint(x: 65, y: 42.5), CGPoint(x: 140, y: 155)] { XCTAssertNotNil(stage.screen.child(point), "the document takes the pointer where it is drawn: \(point)") }
            Desktop.screen = nil
            XCTAssertEqual(stage.drawn(CGPoint(x: 110, y: 60), held: false), CGPoint(x: 110, y: 60), "something else covers the page")
        }
        let turned = try self.page()
        turned.frameCenterRotation = 90
        try playing(turned, still(["scale": 0.5])) { pass in
            pass(0)
            XCTAssertEqual(stage.drawn(CGPoint(x: 170, y: 40), held: false), CGPoint(x: 185, y: 85), "a turned view")
        }
    }

    func testAPressKeepsThePointOfItsDocumentOverScaledViews() throws {
        let document = try self.page("Rect().frame(width: 100, height: 100).onTap { emit(\"tap\") }", frame: CGRect(x: 0, y: 0, width: 100, height: 100))
        let page = LoomHostView(frame: CGRect(x: 100, y: 50, width: 200, height: 100)), host = LoomPresentationHost(frame: CGRect(x: 100, y: 0, width: 20, height: 20))
        var taps = 0, views: [LoomHostView] = []
        document.onEmit = { _, _ in taps += 1 }
        page.addSubview(document)
        page.addSubview(host)
        for (parent, x) in [(document, 0), (page, 20), (host, 0)] as [(LoomHostView, CGFloat)] {
            let view = LoomHostView(frame: CGRect(x: x, y: 0, width: 20, height: 20))
            parent.addSubview(view)
            views.append(view)
        }
        try playing(page, still(["opacity": 1])) { pass in
            for view in views { view.applyKeyframes(still(["scale": 3]), LoomKeyframeMirrorOptions(maximumDuration: 60, maximumRepeats: 1), completion: nil) }
            pass(0)
            let painter = try XCTUnwrap(document.surface as? Screen).painter
            mouse(1, 119, 55, 0, 1, 0)
            XCTAssertNotNil(painter.pressed, "a view in the document doesn't move the press")
            mouse(0, 121, 55, 1, 0, 0)
            XCTAssertNil(painter.leftPress, "a view above the document doesn't move a held pointer")
            mouse(2, 121, 55, 0, 1, 0)
            pass(0)
            XCTAssertEqual(taps, 1)
            XCTAssertEqual(stage.drawn(CGPoint(x: 205, y: 55), held: false), CGPoint(x: 205, y: 55), "a view in a presented element doesn't move its point")
        }
    }

    func testAFourthMaskInsideOthersHidesAsARectangle() throws {
        for inverted in [false, true] {
            let views = (0 ..< 4).map { _ in ground(CGRect(x: 0, y: 0, width: 200, height: 160), red) }
            views[0].frame.origin = CGPoint(x: 100, y: 50)
            views[3].backgroundColor = LoomColor.loomSRGB(red: 0, green: 1, blue: 0, alpha: 1)
            for (outer, inner) in zip(views, views.dropFirst()) { outer.addSubview(inner) }
            for (view, width) in zip(views.dropFirst(), [120.0, 100, 40]) {
                view.applyKeyframes(still(["maskWidth": width], inverted: inverted && width == 40), LoomKeyframeMirrorOptions(maximumDuration: 60, maximumRepeats: 1), completion: nil)
            }
            try playing(views[0], still(["maskWidth": 160])) { pass in
                pass(0)
                XCTAssertEqual(try colors([(110, 130), (290, 130), (125, 130), (200, 130)]), ["clear", "clear", "red", inverted ? "red" : "green"])
            }
        }
    }

    func testATurnedViewIsTurnedWithItsMask() throws {
        for (degrees, blue, red) in [(CGFloat(90), (200, 105), (200, 155)), (180, (225, 130), (175, 130)), (-90, (200, 155), (200, 105))] {
            let page = try page()
            page.frameCenterRotation = degrees
            try playing(page, still(["maskWidth": 120, "maskHeight": 20])) { pass in
                pass(0)
                let along = degrees == 180 ? [(145, 130), (255, 130), (200, 115), (200, 145)] : [(200, 75), (200, 185), (185, 130), (215, 130)]
                XCTAssertEqual(try colors([blue, red]), ["blue", "red"], "\(degrees)")
                XCTAssertEqual(try colors(along).map { $0 == "clear" }, [false, false, true, true], "\(degrees)")
            }
        }
        let page = try page()
        page.frameCenterRotation = 90
        try playing(page, still(["maskWidth": 40, "maskHeight": 40, "maskX": 60])) { pass in
            pass(0)
            XCTAssertEqual(try colors([(200, 190), (200, 165), (200, 130), (200, 70)]), ["red", "clear", "clear", "clear"])
        }
    }

    func testAMaskInAMirroredContainerIsMirrored() throws {
        for (turn, inside, outside) in [(CGFloat(0), (260, 130), (140, 130)), (90, (200, 70), (200, 190))] {
            let container = LoomNativeContainerView(frame: CGRect(x: 100, y: 50, width: 200, height: 160)), page = ground(container.bounds, red)
            page.frameCenterRotation = turn
            container.addSubview(page)
            container.mirror = CGPoint(x: -1, y: 1)
            page.applyKeyframes(still(["maskWidth": 40, "maskHeight": 40, "maskX": -60]), LoomKeyframeMirrorOptions(maximumDuration: 60, maximumRepeats: 1), completion: nil)
            try playing(container, still(["opacity": 1])) { pass in
                pass(0)
                XCTAssertEqual(try colors([inside, outside]), ["red", "clear"], "\(turn)")
            }
        }
    }

    func testAPressGoesOnWhileAMaskStartsAndEnds() throws {
        let view = try self.page("state taps = 0\nRect().fill(\"#0000ff\").frame(width: 200, height: 200).onTap { taps += 1 }", frame: CGRect(x: 0, y: 0, width: 200, height: 200))
        try show(view)
        func press(_ x: Float, _ change: () -> Void) -> Double? {
            mouse(1, x, 100, 0, 1, 0)
            change()
            draw()
            mouse(2, x, 100, 0, 1, 0)
            draw()
            return (view.surface as? Screen)?.runtime.value(of: "taps")?.asDouble
        }
        XCTAssertEqual(press(100) { view.applyKeyframes(still(["maskWidth": 100]), LoomKeyframeMirrorOptions(maximumDuration: 60, maximumRepeats: 1), completion: nil) }, 1)
        XCTAssertEqual(press(10) {}, 2, "a mask doesn't change what a press hits")
        XCTAssertEqual(press(100) { view.removeKeyframes() }, 3)
    }

    func testHostedLayersReturnAfterScrollingPastThem() throws {
        hold(RustHostedPage.isOn, true) { RustHostedPage.isOn = $0 }
        let source = """
        ScrollView {
            List(spacing: 0) {
                for i in range(40) key i {
                    if i < 2 { Media("film:\\(i)").frame(width: 40, height: 80) } else { Rect().fill("#cccccc").frame(width: 40, height: 80) }
                }
            }
        }.fillWidth().fillHeight().id("list")
        """
        let red = try tile()
        let page = try page(source) { _ in
            let film = LoomHostedArtwork()
            film.layer.contents = red
            return film
        }
        try show(page)
        XCTAssertTrue((page.surface as? Screen)?.drawsRustPage == true)
        XCTAssertEqual(page.mountedLayers.count, 2)
        for _ in 0 ..< 20 { scroll(200, 150, 0, -100, true) }
        draw()
        XCTAssertEqual(page.mountedLayers.count, 0)
        for _ in 0 ..< 20 { scroll(200, 150, 0, 100, true) }
        draw()
        XCTAssertEqual(page.mountedLayers.count, 2)
    }
}
