@testable import LoomDesktop
import LoomCompiler
import LoomCore
import XCTest

final class AnimationTests: XCTestCase {
    private final class Stage {
        let painter: Painter
        let session: LoomLayoutSession
        var size = CGSize(width: 200, height: 200)

        init(_ source: String) throws {
            let document = try LoomCompiler.compile(source)
            let palette = try Palette(file: nil, name: "Day"), images = try Images(icons: nil, media: nil)
            let type = Typesetter(palette: palette, images: images)
            painter = Painter(type: type, images: images, document: document)
            session = LoomLayoutSession(document: document, measurer: type, visibleRowsOnly: true)
            painter.follow(session)
        }

        func find(_ id: String) -> Element? {
            func find(_ e: Element) -> Element? { e.style.id == id ? e : e.children.lazy.compactMap(find).first }
            return find(session.runtime.root)
        }

        @discardableResult
        func draw(_ time: Double, _ changes: [String: Value] = [:]) -> Double? {
            for (name, value) in changes { session.runtime.set(name, value) }
            let root = session.layout(in: size)
            painter.time = time
            return painter.paint(root, size: size, background: Ink(1, 1, 1))
        }

        @discardableResult
        func run(_ action: String, _ time: Double) throws -> (look: Shown, wake: Double?) {
            XCTAssertTrue(session.runtime.handle(action, []))
            return try paint(time)
        }

        @discardableResult
        func paint(_ time: Double, _ changes: [String: Value] = [:]) throws -> (look: Shown, wake: Double?) {
            let wake = draw(time, changes)
            return (painter.shown(try XCTUnwrap(find("box"))).look, wake)
        }
    }

    private func box(_ modifiers: String, state: String = "state on = false") throws -> Stage {
        try Stage("\(state)\nZStack(alignment: .topLeading) { Rect().fill(\"#ff0000\").frame(width: 40, height: 40)\(modifiers).id(\"box\") }.fillWidth().fillHeight()")
    }

    func testAnElementAtRestStillMovesAndIsForgottenOnceItIsGone() throws {
        let stage = try box(".offset(x: on ? 100 : 0).animation(\"linear\", duration: 1).hidden(gone)", state: "state on = false\nstate gone = false")
        for time in 0..<4 { XCTAssertNil(stage.draw(Double(time))) }
        XCTAssertNotNil(stage.draw(4, ["on": true]))
        XCTAssertEqual(try stage.paint(4.5).look.turn.x, 50, accuracy: 0.01)
        for time in 6..<9 { XCTAssertNil(stage.draw(Double(time))) }
        XCTAssertEqual(try stage.paint(9).look.turn.x, 100, accuracy: 0.01)
        stage.draw(10, ["gone": true])
        stage.draw(11, ["on": false])
        XCTAssertNil(stage.draw(12, ["gone": false]))
        XCTAssertEqual(try stage.paint(12).look.turn.x, 0, accuracy: 0.01)
    }

    func testPlayedKeyframesRestUntilTheyRestart() throws {
        let stage = try box(".keyframes(opacity: [1, 0, 1], duration: 1, restart: n)", state: "state n = 0")
        XCTAssertNotNil(stage.draw(0))
        XCTAssertEqual(try stage.paint(0.5).look.opacity, 0, accuracy: 0.01)
        for time in 2..<5 { XCTAssertNil(stage.draw(Double(time))) }
        XCTAssertNotNil(stage.draw(5, ["n": 1]))
        XCTAssertEqual(try stage.paint(5.5).look.opacity, 0, accuracy: 0.01)
        XCTAssertNil(stage.draw(7))
    }

    #if !os(Android)
    func testEffectKeyframesClampAndRespectReducedMotion() throws {
        let stage = try box(#".shadow(radius: 3).keyframes(blur: [-10, 300], shadowOpacity: [0, 3], width: [40, -60], duration: 1, curve: "linear").scrub(by: 0.5)"#)
        let sample = try stage.paint(2)
        XCTAssertEqual(sample.look.blur, 100)
        XCTAssertEqual(sample.look.shadowOpacity, 1)
        XCTAssertEqual(sample.look.frame.width, 0)
        XCTAssertNil(sample.wake)
        stage.painter.reducesMotion = true
        let reduced = try stage.paint(3)
        XCTAssertNil(reduced.look.blur)
        XCTAssertNil(reduced.look.shadowOpacity)
        XCTAssertEqual(reduced.look.frame.width, 40)
        XCTAssertNil(try box(".keyframes(shadowOpacity: [0, 1], duration: 1)").paint(2).wake)
    }

    func testMaskKeyframesFollowSizeShiftsAndInversion() throws {
        let stage = try box(#".keyframes(maskWidth: [-10, 40], maskHeight: [10, 30], maskX: [-8, 4], maskY: [2, 10], maskRadius: [1, 23], maskInvert: true, duration: 1, curve: "linear")"#)
        XCTAssertNotNil(try stage.paint(2).wake)
        let mask = try XCTUnwrap(stage.paint(2.5).look.revealMask)
        XCTAssertEqual(mask.rect, CGRect(x: 8, y: 16, width: 20, height: 20))
        XCTAssertEqual(mask.radius, 10)
        XCTAssertTrue(mask.inverted)
        let ended = try stage.paint(3.1)
        let held = try XCTUnwrap(ended.look.revealMask)
        XCTAssertEqual(held.rect, CGRect(x: 4, y: 15, width: 40, height: 30))
        XCTAssertEqual(held.radius, 15)
        XCTAssertTrue(held.inverted)
        XCTAssertNil(ended.wake)
        let toggled = try Stage("""
            state on = true
            ZStack {
                if on {
                    Rect().fill("#ee3333").frame(width: 100, height: 100).keyframes(maskWidth: [100, 40], maskHeight: [100, 40], duration: 0.4, curve: "linear").id("box")
                } else {
                    Rect().fill("#ee3333").frame(width: 100, height: 100).id("box")
                }
            }.fillWidth().fillHeight()
            """)
        _ = try toggled.paint(2)
        XCTAssertEqual(try toggled.paint(2.6).look.revealMask?.rect, CGRect(x: 30, y: 30, width: 40, height: 40))
        XCTAssertNil(try toggled.paint(2.6).wake)
        let cleared = try toggled.paint(3.0, ["on": .bool(false)])
        XCTAssertNil(cleared.look.revealMask)
    }

    func testMaskKeyframesStayMaskedInShotAfterEnding() throws {
        func shot(_ source: String, wait: String? = nil) throws -> Data {
            let screen = try Screen(document: LoomCompiler.compile(source), title: "", size: CGSize(width: 120, height: 120), state: [:])
            let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
            defer { try? FileManager.default.removeItem(at: file) }
            var args = ["mask.loom", "--scale", "1"]
            if let wait { args += ["--wait", wait] }
            args += ["--shot", file.path]
            XCTAssertTrue(try Desktop.run(screen, Options(args)))
            return try Data(contentsOf: file)
        }
        let animated = try shot(##"ZStack { Rect().fill("#ee3333").frame(width: 100, height: 100).keyframes(maskWidth: [100, 40], maskHeight: [100, 40], duration: 0.4, curve: "linear") }.fillWidth().fillHeight().background("#ffffff")"##, wait: "0.5")
        let expected = try shot(##"ZStack { Rect().fill("#ee3333").frame(width: 40, height: 40) }.fillWidth().fillHeight().background("#ffffff")"##)
        let full = try shot(##"ZStack { Rect().fill("#ee3333").frame(width: 100, height: 100) }.fillWidth().fillHeight().background("#ffffff")"##)
        XCTAssertEqual(animated, expected)
        XCTAssertNotEqual(animated, full)
    }

    func testStrokeKeyframesAnimateDashedAndShapedBorders() throws {
        let dashed = try box(##".border("#000000", 6, dash: [30, 20]).keyframes(lineDashPhase: [0, 50], duration: 1, curve: "linear", repeat: true)"##)
        XCTAssertNotNil(try dashed.paint(2).wake)
        let midDash = try dashed.paint(2.5)
        XCTAssertEqual(try XCTUnwrap(midDash.look.dashPhase), 25, accuracy: 0.001)
        XCTAssertNotNil(midDash.wake)

        let shaped = try box(##".cornerRadius(topLeading: 40, bottomTrailing: 20).border("#000000", 6).keyframes(strokeStart: [0, 0.2], strokeEnd: [0, 1], lineWidth: [2, 10], duration: 1, curve: "linear")"##)
        XCTAssertNotNil(try shaped.paint(2).wake)
        let midShape = try shaped.paint(2.5)
        XCTAssertEqual(try XCTUnwrap(midShape.look.pathStroke).start, 0.1, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(midShape.look.pathStroke).end, 0.5, accuracy: 0.001)
        XCTAssertEqual(midShape.look.border, 6, accuracy: 0.001)

        let plain = try box(##".cornerRadius(12).border("#000000", 6).keyframes(strokeEnd: [0, 1], lineDashPhase: [0, 50], duration: 1, curve: "linear")"##)
        let plainMid = try plain.paint(2.5)
        XCTAssertNil(plainMid.look.pathStroke)
        XCTAssertNil(plainMid.look.dashPhase)
        XCTAssertNil(plainMid.wake)
    }

    func testStrokeKeyframesAnimateSvgPaths() throws {
        let svg = ##"<svg viewBox="0 0 100 100"><path d="M10 80 L40 20 L60 70 L90 20" fill="none" stroke="#000000" stroke-width="6"/></svg>"##
        let stage = try Stage("VStack { Svg(\"\"\"" + svg + "\"\"\").stroke(start: 0, end: 1).frame(width: 100, height: 100).keyframes(strokeStart: [0, 0.2], strokeEnd: [0, 1], lineWidth: [2, 10], duration: 1, curve: \"linear\").id(\"box\") }.fillWidth().fillHeight().background(\"#ffffff\")")
        XCTAssertNotNil(try stage.paint(2).wake)
        let middle = try stage.paint(2.5)
        XCTAssertEqual(try XCTUnwrap(middle.look.pathStroke).start, 0.1, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(middle.look.pathStroke).end, 0.5, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(middle.look.strokeWidth), 6, accuracy: 0.001)

        let dashedSvg = ##"<svg viewBox="0 0 100 100"><path d="M10 50 L90 50" fill="none" stroke="#000000" stroke-width="6" stroke-dasharray="16 10"/></svg>"##
        let dashStage = try Stage("VStack { Svg(\"\"\"" + dashedSvg + "\"\"\").stroke(start: 0, end: 1).frame(width: 100, height: 100).keyframes(lineDashPhase: [0, 26], duration: 1, curve: \"linear\").id(\"box\") }.fillWidth().fillHeight().background(\"#ffffff\")")
        _ = try dashStage.paint(2)
        XCTAssertEqual(try XCTUnwrap(dashStage.paint(2.5).look.dashPhase), 13, accuracy: 0.001)

        func shot(_ source: String, wait: String) throws -> Data {
            let screen = try Screen(document: LoomCompiler.compile(source), title: "", size: CGSize(width: 120, height: 120), state: [:])
            let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
            defer { try? FileManager.default.removeItem(at: file) }
            XCTAssertTrue(try Desktop.run(screen, Options(["svg.loom", "--scale", "1", "--wait", wait, "--shot", file.path])))
            return try Data(contentsOf: file)
        }
        let drawDoc = "VStack { Svg(\"\"\"" + svg + "\"\"\").stroke(start: 0, end: 1).frame(width: 100, height: 100).keyframes(strokeEnd: [0, 1], duration: 1, curve: \"linear\") }.fillWidth().fillHeight().background(\"#ffffff\")"
        let f1 = try shot(drawDoc, wait: "0.25"), f2 = try shot(drawDoc, wait: "0.5"), f3 = try shot(drawDoc, wait: "0.75")
        XCTAssertNotEqual(f1, f2)
        XCTAssertNotEqual(f2, f3)
        XCTAssertNotEqual(f1, f3)

        let dashDoc = "VStack { Svg(\"\"\"" + dashedSvg + "\"\"\").stroke(start: 0, end: 1).frame(width: 100, height: 100).keyframes(lineDashPhase: [0, 26], duration: 1, curve: \"linear\") }.fillWidth().fillHeight().background(\"#ffffff\")"
        XCTAssertNotEqual(try shot(dashDoc, wait: "0.25"), try shot(dashDoc, wait: "0.75"))

        let widthDoc = "VStack { Svg(\"\"\"" + svg + "\"\"\").stroke(start: 0, end: 1).frame(width: 100, height: 100).keyframes(lineWidth: [2, 14], duration: 1, curve: \"linear\") }.fillWidth().fillHeight().background(\"#ffffff\")"
        XCTAssertNotEqual(try shot(widthDoc, wait: "0.25"), try shot(widthDoc, wait: "0.75"))
    }

    func testSizeKeyframesKeepTheLeadingEdgeOrExplicitAnchor() throws {
        for (anchor, dx, dy) in [("", 0.0, 0.0), (".anchor(.bottomTrailing)", 20.0, 10.0), (".anchor(.center)", 10.0, 5.0)] {
            let stage = try Stage("ZStack(alignment: .topLeading) { Rect().frame(width: 80, height: 40)" + anchor + #".keyframes(width: [80, 40], height: [40, 20], duration: 1, curve: "linear").id("box") }.fillWidth().fillHeight()"#)
            let first = try stage.paint(2)
            XCTAssertNotNil(first.wake)
            let middle = try stage.paint(2.5).look.frame
            XCTAssertEqual(middle, CGRect(x: first.look.frame.minX + dx, y: first.look.frame.minY + dy, width: 60, height: 30))
            let end = try stage.paint(3.1)
            XCTAssertNil(end.wake)
            XCTAssertEqual(end.look.frame, first.look.frame)
        }
    }

    func testOnlyConicGradientsScheduleAngleKeyframes() throws {
        let frames = ".keyframes(startAngle: [0, 3], duration: 1)"
        let stage = try box(##".gradient(type: "conic", colors: ["#ffffff", "#000000"])"## + frames)
        XCTAssertNotNil(try stage.paint(2).wake)
        XCTAssertNil(try stage.paint(3.1).wake)
        XCTAssertNil(try box(##".gradient(colors: ["#ffffff", "#000000"])"## + frames).paint(2).wake)
        XCTAssertNil(try box(frames).paint(2).wake)
    }
    #endif

    func testPathGeometryInterpolatesCurveControls() throws {
        let stage = try Stage(##"Path("M0 0 C0 20 60 40 80 40").frame(width: 80, height: 40).keyframes(path: ["M0 0 C0 20 60 40 80 40", "M0 0 C20 0 40 20 80 40"], duration: 1, curve: "linear").id("box")"##)
        _ = try stage.paint(2)
        let middle = try XCTUnwrap(stage.paint(2.5).look.pathFrame)
        XCTAssertEqual(middle.content.points, [0, 0, 10, 10, 50, 30, 80, 40])
        XCTAssertNil(try stage.paint(3.1).look.pathFrame)
    }

    func testAChangedPathMorphsIntoPlace() throws {
        func points(_ from: String, _ to: String, _ modifiers: String) throws -> [[Float]?] {
            let stage = try Stage("state on = false\nPath(on ? \"\(to)\" : \"\(from)\")\(modifiers).fill(\"#ff0000\").frame(width: 100, height: 100).id(\"box\")")
            _ = try stage.paint(2)
            _ = try stage.paint(3, ["on": .bool(true)])
            let middle = try stage.paint(3.5), end = try stage.paint(4.1)
            XCTAssertEqual(middle.wake != nil, middle.look.pathFrame != nil)
            XCTAssertNil(end.wake)
            return [middle.look.pathFrame?.content.points, end.look.pathFrame?.content.points]
        }
        let line = #".animation(duration: 1, curve: "linear")"#, small = "M0 0 L10 0 L10 10 Z", large = "M0 0 L100 0 L100 100 Z"
        XCTAssertEqual(try points(small, large, line + #".contentMode("original")"#), [[0, 0, 55, 0, 55, 55], nil])
        XCTAssertEqual(try points(small, large, line), [nil, nil])
        XCTAssertEqual(try points("M0 0 L10 0 L10 5 Z", large, line), [[0, 12.5, 100, 12.5, 100, 87.5], nil])
        XCTAssertEqual(try points(small, "M0 0 L10 0 L10 10 L0 10 Z", line), [nil, nil])
        XCTAssertEqual(try points(small, large, ""), [nil, nil])
    }

    func testAChangedStrokeGrowsAlongPathsAndDrawings() throws {
        let line = #".animation(duration: 1, curve: "linear")"#
        for shape in [##"Path("M0 0 H100").border("#ff0000", 2)"##, ##"Svg("""<svg viewBox="0 0 100 10"><path d="M0 5 H100" stroke="#ff0000"/></svg>""")"##] {
            let stage = try Stage("state on = false\n\(shape)\(line).stroke(start: on ? 0.5 : 0, end: on ? 1 : 0.25).frame(width: 100, height: 10).id(\"box\")")
            XCTAssertNil(try stage.paint(2).look.pathStroke)
            _ = try stage.paint(3, ["on": .bool(true)])
            let middle = try stage.paint(3.5), end = try stage.paint(4.1)
            XCTAssertNotNil(middle.wake)
            XCTAssertEqual(middle.look.pathStroke, StrokeTrim(start: 0.25, end: 0.625))
            XCTAssertNil(end.wake)
            XCTAssertNil(end.look.pathStroke)
        }
        let still = try Stage("state on = false\nRect()\(line).stroke(end: on ? 1 : 0.25).frame(width: 100, height: 10).id(\"box\")")
        _ = try still.paint(2)
        XCTAssertNil(try still.paint(3, ["on": .bool(true)]).wake)
    }

    func testBorderSidesGrowWhileTheSameSidesAreShown() throws {
        func sides(_ border: String) throws -> [Insets] {
            let stage = try box(border + #".animation(duration: 1, curve: "linear")"#)
            _ = try stage.paint(2)
            _ = try stage.paint(3, ["on": .bool(true)])
            let middle = try stage.paint(3.5), end = try stage.paint(4.1)
            XCTAssertEqual(middle.wake != nil, middle.look.sides != end.look.sides)
            XCTAssertNil(end.wake)
            return [middle.look.sides, end.look.sides]
        }
        XCTAssertEqual(try sides(##".border("#000000", top: on ? 60 : 4, leading: 2)"##),
                       [Insets(top: 32, leading: 2, bottom: 0, trailing: 0), Insets(top: 60, leading: 2, bottom: 0, trailing: 0)])
        let switched = Insets(top: 0, leading: 0, bottom: 8, trailing: 0)
        XCTAssertEqual(try sides(##".border("#000000", top: on ? 0 : 4, bottom: on ? 8 : 0)"##), [switched, switched])
    }

    func testAShadowMovesGrowsAndFades() throws {
        func shadows(_ modifiers: String) throws -> [LoomShadowPlan?] {
            let stage = try box(modifiers + #"(duration: 1, curve: "linear")"#)
            _ = try stage.paint(2)
            _ = try stage.paint(3, ["on": .bool(true)])
            let middle = try stage.paint(3.5), end = try stage.paint(4.1)
            XCTAssertNotNil(middle.wake, modifiers)
            XCTAssertNil(end.wake, modifiers)
            return [middle.look.shadow, end.look.shadow]
        }
        let changed = ##".shadow(color: on ? "#ff0000" : "#000000", radius: on ? 12 : 4, x: on ? 8 : 0, y: on ? 6 : -2, opacity: on ? 0.75 : 0.25)"##
        let moved = try shadows(changed + ".animation")
        XCTAssertEqual(moved.map { $0?.radius }, [8, 12])
        XCTAssertEqual(moved.map { $0?.offset }, [CGSize(width: 4, height: 2), CGSize(width: 8, height: 6)])
        XCTAssertEqual(moved.map { $0?.opacity }, [0.5, 0.75])
        XCTAssertEqual(moved.map { $0?.color }, [ColorRef(string: "#ff0000"), ColorRef(string: "#ff0000")])
        let recolored = try shadows(changed + ".colorAnimation")
        XCTAssertEqual(recolored.map { $0?.radius }, [12, 12])
        XCTAssertEqual(recolored.map { $0?.opacity }, [0.5, 0.75])
        let shown = try shadows(".shadow(on ? 6 : 0).animation")
        XCTAssertEqual(shown.map { $0?.radius }, [6, 6])
        XCTAssertEqual(shown.map { $0?.opacity }, [0.09, 0.18])
        let hidden = try shadows(".shadow(on ? 0 : 6).animation")
        XCTAssertEqual(hidden.map { $0?.radius }, [6, nil])
        XCTAssertEqual(hidden.map { $0?.opacity }, [0.09, nil])
    }

    func testPathGeometryUpdatesGlassWithoutRefitting() throws {
        let a = try XCTUnwrap(PathFrame("M0 0 H80 V40 Z"))
        let b = try XCTUnwrap(PathFrame("M0 0 H40 V40 Z"))
        let bounds = CGRect(x: 10, y: 20, width: 160, height: 80)
        let original = try XCTUnwrap(GlassPath(a.content, a.node, into: bounds))
        let changed = try XCTUnwrap(GlassPath(a.content, a.node, into: bounds, frame: b))
        XCTAssertEqual(changed.box, CGRect(x: 10, y: 20, width: 80, height: 80))
        XCTAssertNotEqual(GlassKey(numbers: [], text: [], paths: [original]), GlassKey(numbers: [], text: [], paths: [changed]))
    }

    func testPathGeometrySchedulesOnlyDrawableFrames() throws {
        let frames = ##".keyframes(path: ["M0 0 H100", "M0 0 H50"], duration: 1, curve: "linear")"##
        let stage = try Stage(##"Path("M0 0 H100").frame(width: 100, height: 40).border("#ff0000", 2)"## + frames + #".id("box")"#)
        XCTAssertNotNil(try stage.paint(2).wake)
        XCTAssertNil(try stage.paint(3.1).wake)
        XCTAssertNil(try box(frames).paint(2).wake)
        let invalid = try Stage(##"Path("M0 0 H100").keyframes(path: ["M0 0 H100", ""], duration: 1).id("box")"##)
        XCTAssertNil(try invalid.paint(2).wake)
    }

    func testPathStrokeAloneSchedulesFramesAndStops() throws {
        let stage = try Stage(##"Path("M0 0 H100").frame(width: 100, height: 40).border("#ff0000", 2).keyframes(strokeEnd: [0, 1], lineWidth: [2, 6], duration: 1, curve: "linear").id("box")"##)
        XCTAssertNotNil(try stage.paint(2).wake)
        XCTAssertEqual(try stage.paint(2.5).look.border, 4)
        let ended = try stage.paint(3.1)
        XCTAssertNil(ended.wake)
        XCTAssertEqual(ended.look.border, 2)
        XCTAssertNil(try box(".keyframes(strokeEnd: [0, 1], duration: 1)").paint(2).wake)
    }

    func testSingleColorGradientFramesWakeAndReturnToModel() throws {
        let stage = try box(##".gradient(colors: ["#ffffff"]).keyframes(gradientColors: [["#ff0000"], ["#0000ff"]], duration: 1, curve: "linear")"##)
        let first = try stage.paint(2)
        XCTAssertNotNil(first.wake)
        XCTAssertEqual(first.look.gradientColors, [Ink(1, 0, 0), Ink(1, 0, 0)])
        let ended = try stage.paint(3.1)
        XCTAssertNil(ended.wake)
        XCTAssertNil(ended.look.gradientColors)
    }

    func testMismatchedGradientDoesNotScheduleFrames() throws {
        let stage = try box(##".gradient(colors: ["#ffffff", "#000000"]).keyframes(gradientStops: [[0], [1]], duration: 1)"##)
        XCTAssertNil(try stage.paint(2).wake)
    }

    func testOvershootDoesNotReadTheNextColorSegment() throws {
        let stage = try box(##".keyframes(background: ["#ff0000", "#00ff00", "#0000ff"], duration: 1, curve: cubicBezier(0.25, 2, 0.75, 2)).scrub(by: 0.25)"##)
        XCTAssertEqual(try stage.paint(1).look.fill.ink, Ink(0, 1, 0))
    }

    func testColorKeyframesUseSegmentTimesAndReturnToModel() throws {
        let stage = try box(##".keyframes(background: ["#000000", "#00ff00", "#0000ff"], times: [0, 0.25, 1], duration: 2, curve: "linear")"##)
        let first = try stage.paint(2)
        XCTAssertNotNil(first.wake)
        XCTAssertEqual(first.look.fill.ink, Ink(0, 0, 0))
        XCTAssertEqual(try stage.paint(2.5).look.fill.ink, Ink(0, 1, 0))
        let middle = try XCTUnwrap(stage.paint(3.25).look.fill.ink)
        XCTAssertEqual(middle.g, 0.5, accuracy: 0.001)
        XCTAssertEqual(middle.b, 0.5, accuracy: 0.001)
        let ended = try stage.paint(4.1)
        XCTAssertNil(ended.wake)
        XCTAssertEqual(ended.look.fill.ink, Ink(1, 0, 0))
    }

    func testScrubbedForegroundResolvesCurrentPaletteAndHonorsReducedMotion() throws {
        let stage = try box(##".keyframes(color: ["text", "#0000ff"], duration: 1, curve: "linear").scrub(by: progress)"##, state: "state progress = 0")
        let day = try stage.paint(1)
        XCTAssertNil(day.wake)
        XCTAssertEqual(day.look.fill.ink, stage.painter.palette.ink(.token("text")))
        stage.painter.type.palette = try Palette(file: nil, name: "Night")
        let night = try stage.paint(2)
        XCTAssertNotEqual(day.look.fill.ink, night.look.fill.ink)
        XCTAssertEqual(night.look.fill.ink, stage.painter.palette.ink(.token("text")))
        XCTAssertEqual(try stage.paint(3, ["progress": .double(1)]).look.fill.ink, Ink(0, 0, 1))
        stage.painter.reducesMotion = true
        XCTAssertEqual(try stage.paint(4).look.fill.ink, Ink(1, 0, 0))
    }

    func testForegroundFadesWithoutDarkeningAndDividerKeepsItsOwnGeometry() throws {
        let stage = try box(##".keyframes(foreground: ["clear", "#00ff00"], duration: 1, curve: "linear").scrub(by: 0.5)"##)
        let ink = try XCTUnwrap(stage.paint(1).look.fill.ink)
        XCTAssertEqual(ink.g, 1, accuracy: 0.001)
        XCTAssertEqual(ink.a, 0.5, accuracy: 0.001)
        let divider = try Stage(##"Divider().frame(width: 100).keyframes(foreground: ["#ff0000", "#0000ff"], duration: 1, curve: "linear").scrub(by: 0.5).id("box")"##)
        let line = try divider.paint(1).look
        XCTAssertNil(line.fill.ink)
        XCTAssertEqual(line.dividerInk, Ink(0.5, 0, 0.5))
    }

    func testKeyframesShareATimelineAndReleaseTheModel() throws {
        let stage = try box(#".opacity(0.7).keyframes(opacity: [0, 1, 0], x: [0, 20, 40], y: [0, -6, 0], rotation: [0, 90, 0], scale: [1, 2, 1], times: [0, 0.25, 1], duration: 2, curve: "linear")"#)
        let first = try stage.paint(1)
        XCTAssertNotNil(first.wake)
        XCTAssertEqual(first.look.opacity, 0)
        let middle = try stage.paint(1.5).look
        XCTAssertEqual(middle.turn.x, 20, accuracy: 0.001)
        XCTAssertEqual(middle.turn.y, -6, accuracy: 0.001)
        XCTAssertEqual(middle.turn.angle, 90, accuracy: 0.001)
        XCTAssertEqual(middle.turn.sx, 2, accuracy: 0.001)
        XCTAssertEqual(middle.turn.sy, 2, accuracy: 0.001)
        XCTAssertEqual(middle.opacity, 1, accuracy: 0.001)
        let done = try stage.paint(3)
        XCTAssertNil(done.wake)
        XCTAssertEqual(done.look.opacity, 0.7, accuracy: 0.001)
        XCTAssertEqual(done.look.turn.x, 0)
    }

    func testSizeKeyframesGrowFromTheLeadingEdgeOrAroundTheAnchor() throws {
        let edge = try box(#".keyframes(width: [0, 100], height: [40, 20], duration: 2, curve: "linear")"#)
        edge.draw(0)
        XCTAssertEqual(try edge.paint(1).look.frame, CGRect(x: 0, y: 0, width: 50, height: 30))
        XCTAssertEqual(try edge.paint(3).look.frame, CGRect(x: 0, y: 0, width: 40, height: 40))
        let anchored = try box(#".anchor("bottomTrailing").keyframes(width: [0, 100], duration: 2, curve: "linear")"#)
        anchored.draw(0)
        XCTAssertEqual(try anchored.paint(1).look.frame, CGRect(x: -10, y: 0, width: 50, height: 40))
    }

    func testKeyframesRestartAndRespectReducedMotion() throws {
        let stage = try box(#".keyframes(x: [0, 80], duration: 1, autoreverse: true, repeat: true, restart: on, curve: "linear")"#)
        stage.draw(0)
        XCTAssertEqual(try stage.paint(1.25).look.turn.x, 60, accuracy: 0.001)
        XCTAssertEqual(try stage.paint(1.5, ["on": .bool(true)]).look.turn.x, 0)
        XCTAssertEqual(try stage.paint(2).look.turn.x, 40, accuracy: 0.001)
        stage.painter.reducesMotion = true
        let still = try stage.paint(2.1)
        XCTAssertNil(still.wake)
        XCTAssertEqual(still.look.turn.x, 0)
    }

    func testScrubbedKeyframesStayStillAndFollowInput() throws {
        let stage = try box(#".keyframes(scaleX: [1, 3], scaleY: [1, 5], cornerRadius: [0, 20], duration: 2, curve: "linear").scrub(by: progress)"#, state: "state progress = 0.25")
        let first = try stage.paint(10)
        XCTAssertNil(first.wake)
        XCTAssertEqual(first.look.turn.sx, 1.5, accuracy: 0.001)
        XCTAssertEqual(first.look.turn.sy, 2, accuracy: 0.001)
        XCTAssertEqual(first.look.radii.tl, 5, accuracy: 0.001)
        let next = try stage.paint(20, ["progress": .double(0.75)])
        XCTAssertNil(next.wake)
        XCTAssertEqual(next.look.radii.tl, 15, accuracy: 0.001)
        XCTAssertNotNil(stage.painter.animated(try XCTUnwrap(stage.find("box"))))
    }

    func testKeyframesJoinGlobalAndExplicitClocks() throws {
        let global = try box(#".keyframes(x: [0, 100], duration: 2, repeat: true, phase: "global", curve: "linear")"#)
        XCTAssertEqual(try global.paint(10.5).look.turn.x, 25, accuracy: 0.001)
        let late = try box(#".keyframes(x: [0, 100], duration: 2, since: 10, delay: 0.5, curve: "linear")"#)
        XCTAssertEqual(try late.paint(11.5).look.turn.x, 50, accuracy: 0.001)
        XCTAssertNil(try late.paint(13).wake)
    }

    func testSpeedSetsTheClockOfAView() throws {
        let fast = try box(#".keyframes(x: [0, 100], duration: 2, curve: "linear").speed(2)"#)
        fast.draw(10)
        XCTAssertEqual(try fast.paint(10.5).look.turn.x, 50, accuracy: 0.001)
        XCTAssertNil(try fast.paint(11.1).wake)
        let started = try box(#".keyframes(x: [0, 100], duration: 2, since: 10, curve: "linear").speed(0.5)"#)
        XCTAssertEqual(try started.paint(11).look.turn.x, 25, accuracy: 0.001)
    }

    func testAViewWithoutSpeedStandsStillAndGoesOn() throws {
        let stage = try box(#".keyframes(x: [0, 100], duration: 2, curve: "linear").speed(on ? 0 : 1)"#)
        stage.draw(10)
        XCTAssertNotNil(try stage.paint(10.5).wake)
        for time in [10.5, 14] {
            let still = try stage.paint(time, ["on": .bool(true)])
            XCTAssertNil(still.wake)
            XCTAssertEqual(still.look.turn.x, 25, accuracy: 0.001)
            XCTAssertNotNil(stage.painter.animated(try XCTUnwrap(stage.find("box"))))
        }
        XCTAssertNotNil(try stage.paint(14, ["on": .bool(false)]).wake)
        XCTAssertEqual(try stage.paint(14.5).look.turn.x, 50, accuracy: 0.001)
    }

    func testAContainerSetsTheClockOfItsViews() throws {
        let stage = try Stage("state on = false\n" + #"ZStack(alignment: .topLeading) { Rect().frame(width: 40, height: 40).keyframes(x: [0, 100], duration: 2, curve: "linear").speed(2).id("box") }.speed(on ? 0 : 0.5).fillWidth().fillHeight()"#)
        stage.draw(10)
        XCTAssertEqual(try stage.paint(10.5).look.turn.x, 25, accuracy: 0.001)
        let still = try stage.paint(10.5, ["on": .bool(true)])
        XCTAssertNil(still.wake)
        XCTAssertEqual(try stage.paint(12).look.turn.x, 25, accuracy: 0.001)
    }

    func testTimeOffsetMovesTheClockOfAViewThatStandsStill() throws {
        let stage = try box(#".keyframes(x: [0, 100], duration: 2, curve: "linear").speed(0).timeOffset(moment)"#, state: "state moment = 0.0")
        XCTAssertEqual(try stage.paint(10).look.turn.x, 0)
        XCTAssertEqual(try stage.paint(11, ["moment": .double(1.5)]).look.turn.x, 75, accuracy: 0.001)
        XCTAssertEqual(try stage.paint(12, ["moment": .double(0.5)]).look.turn.x, 25, accuracy: 0.001)
    }

    func testBeginTimeHoldsTheAnimationsOfAView() throws {
        let stage = try box(#".keyframes(x: [0, 100], duration: 2, curve: "linear").beginTime(3)"#)
        XCTAssertNotNil(try stage.paint(10).wake)
        XCTAssertEqual(try stage.paint(12.9).look.turn.x, 0)
        XCTAssertEqual(try stage.paint(14).look.turn.x, 50, accuracy: 0.001)
        let fading = try box(#".opacity(on ? 0 : 1).animation(duration: 1, curve: "linear").speed(0)"#)
        fading.draw(0)
        fading.draw(1, ["on": .bool(true)])
        XCTAssertEqual(try fading.paint(5).look.opacity, 1)
    }

    func testAStoppedTimelineSettlesBackToTheModel() throws {
        let stage = try box(#".offset(x: 10).opacity(0.5).keyframes(x: on ? [] : [0, 100], scale: on ? [] : [1, 3], opacity: on ? [] : [1, 0], duration: 2, repeat: true, curve: "linear", settle: 0.4)"#)
        stage.draw(0)
        XCTAssertEqual(try stage.paint(1).look.turn.x, 50, accuracy: 0.001)
        let first = try stage.paint(1, ["on": .bool(true)])
        XCTAssertNotNil(first.wake)
        XCTAssertEqual(first.look.turn.x, 50, accuracy: 0.001)
        XCTAssertEqual(first.look.turn.sx, 2, accuracy: 0.001)
        let half = try stage.paint(1.2).look
        XCTAssertEqual(half.turn.x, 30, accuracy: 0.001)
        XCTAssertEqual(half.turn.sx, 1.5, accuracy: 0.001)
        XCTAssertEqual(half.turn.sy, 1.5, accuracy: 0.001)
        XCTAssertEqual(half.opacity, 0.5, accuracy: 0.001)
        let done = try stage.paint(1.41)
        XCTAssertNil(done.wake)
        XCTAssertEqual(done.look.turn.x, 10)
        XCTAssertEqual(done.look.turn.sx, 1)
    }

    func testATimelineSnapsBackWithoutSettleWithReducedMotionAndAfterItsEnd() throws {
        let snapping = try box(#".keyframes(x: on ? [] : [0, 100], duration: 2, repeat: true, curve: "linear")"#)
        snapping.draw(0)
        snapping.draw(1)
        let snapped = try snapping.paint(1, ["on": .bool(true)])
        XCTAssertNil(snapped.wake)
        XCTAssertEqual(snapped.look.turn.x, 0)
        let source = #".keyframes(x: on ? [] : [0, 100], duration: 1, curve: "linear", settle: 1)"#
        let ended = try box(source)
        ended.draw(0)
        ended.draw(3)
        XCTAssertNil(try ended.paint(3, ["on": .bool(true)]).wake)
        let calm = try box(source)
        calm.draw(0)
        calm.draw(0.5)
        calm.painter.reducesMotion = true
        let still = try calm.paint(0.5, ["on": .bool(true)])
        XCTAssertNil(still.wake)
        XCTAssertEqual(still.look.turn.x, 0)
    }

    func testANewTimelineCoversTheOneThatSettles() throws {
        let stage = try box(#".keyframes(x: on ? [] : [0, 100], y: on ? [0, 10] : [0, 40], duration: 2, curve: "linear", settle: 1)"#)
        stage.draw(0)
        stage.draw(1)
        try stage.paint(1, ["on": .bool(true)])
        let look = try stage.paint(1.5).look
        XCTAssertEqual(look.turn.x, 25, accuracy: 0.001)
        XCTAssertEqual(look.turn.y, 2.5, accuracy: 0.001)
    }

    func testOpacityMovesBetweenBothStates() throws {
        let stage = try box(".opacity(on ? 1 : 0).animation(duration: 1, curve: \"linear\")")
        XCTAssertEqual(try stage.paint(0).look.opacity, 0)
        XCTAssertNil(try stage.paint(1).wake)
        let first = try stage.paint(2, ["on": .bool(true)])
        XCTAssertEqual(first.look.opacity, 0)
        XCTAssertNotNil(first.wake)
        XCTAssertEqual(try stage.paint(2.25).look.opacity, 0.25, accuracy: 1e-9)
        XCTAssertEqual(try stage.paint(2.75).look.opacity, 0.75, accuracy: 1e-9)
        let last = try stage.paint(3)
        XCTAssertEqual(last.look.opacity, 1)
        XCTAssertNil(last.wake)
    }

    func testABlurMovesBetweenBothRadii() throws {
        let stage = try box(".blur(on ? 0 : 8).animation(duration: 1, curve: \"linear\")")
        XCTAssertNil(try stage.paint(0).look.blur)
        let first = try stage.paint(2, ["on": .bool(true)])
        XCTAssertEqual(first.look.blur, 8)
        XCTAssertNotNil(first.wake)
        XCTAssertEqual(try XCTUnwrap(stage.paint(2.25).look.blur), 6, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(stage.paint(2.75, ["on": .bool(false)]).look.blur), 2, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(stage.paint(3.25).look.blur), 5, accuracy: 1e-9)
        let last = try stage.paint(3.75)
        XCTAssertNil(last.look.blur)
        XCTAssertNil(last.wake)
    }

    func testABlurWithoutAnAnimationJumps() throws {
        let stage = try box(".blur(on ? 0 : 8)")
        try stage.paint(0)
        let changed = try stage.paint(1, ["on": .bool(true)])
        XCTAssertNil(changed.look.blur)
        XCTAssertNil(changed.wake)
    }

    func testAnInterruptedAnimationTurnsBackFromWhatItShows() throws {
        let stage = try box(".offset(x: on ? 100 : 0).animation(duration: 1, curve: \"linear\")")
        try stage.paint(0)
        try stage.paint(1, ["on": .bool(true)])
        XCTAssertEqual(try stage.paint(1.5, ["on": .bool(false)]).look.turn.x, 50, accuracy: 1e-9)
        XCTAssertEqual(try stage.paint(2).look.turn.x, 25, accuracy: 1e-9)
        XCTAssertEqual(try stage.paint(2.5).look.turn.x, 0)
    }

    func testFrameColorCornersAndTransformMoveTogether() throws {
        let stage = try Stage("""
        state on = false
        ZStack(alignment: .topLeading) {
            Rect().fill(on ? "#0000ff" : "#ff0000").frame(width: on ? 80 : 40, height: 40).cornerRadius(on ? 20 : 0)
                .scale(on ? 2 : 1).rotation(on ? 350 : 0).margin(leading: on ? 60 : 0)
                .animation(duration: 1, curve: "linear").id("box")
        }.fillWidth().fillHeight()
        """)
        try stage.paint(0)
        try stage.paint(1, ["on": .bool(true)])
        let look = try stage.paint(1.5).look
        XCTAssertEqual(look.frame, CGRect(x: 30, y: 0, width: 60, height: 40))
        XCTAssertEqual(look.radii, Radii(10))
        XCTAssertEqual(look.turn.sx, 1.5, accuracy: 1e-9)
        XCTAssertEqual(look.turn.angle, -5, accuracy: 1e-9)
        XCTAssertEqual(look.fill.ink, Ink(0.5, 0, 0.5))
    }

    func testDelayAndSpringFollowTheCurve() throws {
        let delayed = try box(".opacity(on ? 1 : 0).animation(duration: 0.5, curve: \"linear\", delay: 0.5)")
        try delayed.paint(0)
        try delayed.paint(1, ["on": .bool(true)])
        let waiting = try delayed.paint(1.5)
        XCTAssertEqual(waiting.look.opacity, 0)
        XCTAssertNotNil(waiting.wake)
        XCTAssertEqual(try delayed.paint(1.75).look.opacity, 0.5, accuracy: 1e-9)
        let spring = try box(".offset(x: on ? 100 : 0).animation(.bouncy)")
        try spring.paint(0)
        try spring.paint(1, ["on": .bool(true)])
        let highest = try (0..<120).map { try spring.paint(1 + Double($0) / 120).look.turn.x }.max()
        XCTAssertGreaterThan(try XCTUnwrap(highest), 101)
    }

    func testAChangeWithoutADurationIsImmediate() throws {
        let stage = try box(".opacity(on ? 1 : 0).animation(duration: slow ? 1 : 0, curve: \"linear\")", state: "state on = false\nstate slow = false")
        try stage.paint(0)
        let immediate = try stage.paint(1, ["on": .bool(true)])
        XCTAssertEqual(immediate.look.opacity, 1)
        XCTAssertNil(immediate.wake)
        XCTAssertEqual(try stage.paint(2, ["on": .bool(false), "slow": .bool(true)]).look.opacity, 1)
        XCTAssertEqual(try stage.paint(2.5).look.opacity, 0.5, accuracy: 1e-9)
    }

    func testAChangeWithoutADurationStopsARunningAnimation() throws {
        let stage = try box(".offset(x: x).animation(duration: slow ? 1 : 0, curve: \"linear\")", state: "state x = 0\nstate slow = true")
        try stage.paint(0)
        try stage.paint(1, ["x": .int(100)])
        let landed = try stage.paint(1.5, ["x": .int(40), "slow": .bool(false)])
        XCTAssertEqual(landed.look.turn.x, 40, accuracy: 1e-9)
        XCTAssertNil(landed.wake)
    }

    func testOnlyColorsUseTheColorAnimation() throws {
        let stage = try Stage("""
        state on = false
        ZStack(alignment: .topLeading) {
            Rect().fill(on ? "#0000ff" : "#ff0000").frame(width: 40, height: 40).opacity(on ? 1 : 0.5).colorAnimation(duration: 1, curve: "linear").id("box")
        }.fillWidth().fillHeight()
        """)
        try stage.paint(0)
        try stage.paint(1, ["on": .bool(true)])
        let look = try stage.paint(1.5).look
        XCTAssertEqual(look.opacity, 1)
        XCTAssertEqual(look.fill.ink, Ink(0.5, 0, 0.5))
    }

    func testThePaddingOfAPictureMovesWithTheAnimation() throws {
        let stage = try Stage("""
        state on = false
        ZStack(alignment: .topLeading) { Image("face").frame(width: 100, height: 60).padding(on ? 20 : 0).animation(duration: 1, curve: "linear") }.fillWidth().fillHeight()
        """)
        var drawn = CGRect.null
        stage.painter.art = { _, canvas, rect in
            drawn = canvas.t.bounds(rect)
            return true
        }
        stage.draw(0)
        XCTAssertNotNil(stage.draw(1, ["on": .bool(true)]))
        XCTAssertEqual(drawn, CGRect(x: 0, y: 0, width: 100, height: 60))
        stage.draw(1.5)
        XCTAssertEqual(drawn, CGRect(x: 10, y: 10, width: 80, height: 40))
        XCTAssertNil(stage.draw(2))
        XCTAssertEqual(drawn, CGRect(x: 20, y: 20, width: 60, height: 20))
    }

    func testAPillChangesItsCornersDuringTheWholeAnimation() throws {
        let stage = try box(".cornerRadius(on ? 8 : 999).animation(duration: 1, curve: \"linear\")")
        try stage.paint(0)
        XCTAssertEqual(try stage.paint(1, ["on": .bool(true)]).look.radii, Radii(20))
        XCTAssertEqual(try stage.paint(1.5).look.radii, Radii(14))
        XCTAssertEqual(try stage.paint(2).look.radii, Radii(8))
    }

    func testNewAndReturningViewsStartInPlace() throws {
        let stage = try box(".opacity(on ? 1 : 0.5).hidden(gone).animation(duration: 1, curve: \"linear\")", state: "state on = false\nstate gone = false")
        try stage.paint(0)
        stage.draw(1, ["gone": .bool(true)])
        XCTAssertEqual(try stage.paint(2, ["gone": .bool(false), "on": .bool(true)]).look.opacity, 1)
    }

    func testResizingTheWindowDoesNotAnimate() throws {
        let stage = try Stage("ZStack { Rect().fillWidth().fillHeight().animation(duration: 1, curve: \"linear\").id(\"box\") }.fillWidth().fillHeight()")
        try stage.paint(0)
        stage.size = CGSize(width: 300, height: 200)
        let resized = try stage.paint(1)
        XCTAssertEqual(resized.look.frame.width, 300)
        XCTAssertNil(resized.wake)
    }

    func testResizingTheWindowStopsARunningAnimation() throws {
        let stage = try Stage("""
        state part = 50
        ZStack(alignment: .leading) {
            Rect().frame(width: "\\(part)%", height: 20).animation(duration: 1, curve: "linear").id("box")
        }.fillWidth().fillHeight()
        """)
        try stage.paint(0)
        try stage.paint(1, ["part": .int(100)])
        stage.size = CGSize(width: 300, height: 200)
        let resized = try stage.paint(1.5)
        XCTAssertEqual(resized.look.frame.width, 300)
        XCTAssertNil(resized.wake)
    }

    func testAFrameThatFollowsThePointerStillFadesTheHoverColor() throws {
        let stage = try box(".offset(x: x).hoverColor(\"#0000ff\").animation(duration: 1, curve: \"linear\")", state: "state x = 0")
        try stage.paint(0)
        stage.painter.hoverColored = stage.find("box")
        stage.painter.followsPointer = true
        let moved = try stage.paint(1, ["x": .int(100)]).look
        XCTAssertEqual(moved.turn.x, 100)
        XCTAssertEqual(moved.fill.ink, Ink(1, 0, 0))
        XCTAssertEqual(try stage.paint(3).look.fill.ink, Ink(0, 0, 1))
    }

    func testAnInstanceReappearsAtItsCurrentPosition() throws {
        let stage = try Stage("""
        state x = 12
        state gone = false
        MetalView("quad", "red", instances: [["x": x, "y": 10, "width": 4, "height": 4]])
            .frame(width: 100, height: 20).animation(duration: 1, curve: "linear").hidden(gone)
        """)
        XCTAssertNil(stage.draw(0))
        stage.draw(1, ["gone": true])
        stage.draw(2, ["x": 72])
        XCTAssertNil(stage.draw(3, ["gone": false]))
        XCTAssertNotNil(stage.draw(4, ["x": 42]))
    }

    func testARecycledRowStartsWithItsOwnLook() throws {
        let stage = try Stage("""
        ScrollView { List(spacing: 0) { for row in range(400) key row {
            ZStack(alignment: row % 2 == 0 ? .leading : .trailing) {
                Rect().fill(row % 2 == 0 ? "#ff0000" : "#0000ff").frame(width: 20, height: 20).animation(duration: 1, curve: "linear")
                MetalView("quad", "red", instances: [["x": 2 + row % 180, "y": 10, "width": 4, "height": 4]])
                    .frame(width: 200, height: 20).animation(duration: 1, curve: "linear")
            }.frame(height: 20).fillWidth().opacity(row % 3 == 0 ? 0.5 : 1).animation(duration: 1, curve: "linear").id("\\(row)")
        } } }.fillWidth().fillHeight().id("scroll")
        """)
        XCTAssertNil(stage.draw(0))
        let scroll = try XCTUnwrap(stage.find("scroll"))
        var names: [ObjectIdentifier: Set<String>] = [:]
        for frame in 1...20 {
            scroll.scrollOffset.y = CGFloat(frame) * 210
            XCTAssertNil(stage.draw(Double(frame) / 60), "\(frame)")
            scroll.forEachDescendant { if $0.kind == .zstack, !$0.style.id.isEmpty { names[ObjectIdentifier($0), default: []].insert($0.style.id) } }
        }
        XCTAssertTrue(names.values.contains { $0.count > 1 })
    }

    func testRowsMovedTogetherWithTheScrollOffsetStayInPlace() throws {
        let stage = try Stage("""
        state lead = 0
        ScrollView { List { Rect().frame(height: 50 + lead).fillWidth()
            Rect().frame(height: 50).fillWidth().animation(duration: 1, curve: "linear").id("box")
            Rect().frame(height: 900).fillWidth() } }.fillWidth().fillHeight().id("scroll")
        """)
        try stage.paint(0)
        try XCTUnwrap(stage.find("scroll")).scrollOffset.y = 40
        try stage.paint(1)
        try XCTUnwrap(stage.find("scroll")).scrollOffset.y = 70
        let carried = try stage.paint(2, ["lead": .int(30)])
        XCTAssertEqual(carried.look.frame.minY, 80)
        XCTAssertNil(carried.wake)
        XCTAssertEqual(try stage.paint(3, ["lead": .int(0)]).look.frame.minY, 80)
        XCTAssertEqual(try stage.paint(3.5).look.frame.minY, 65)
        try XCTUnwrap(stage.find("scroll")).scrollOffset.y = 100
        XCTAssertEqual(try stage.paint(3.5, ["lead": .int(30)]).look.frame.minY, 95)
        XCTAssertEqual(try stage.paint(4).look.frame.minY, 80)
    }

    private static let turns = "state on = false\nstate gone = false\non turn() { withAnimation(1) { on = !on } }\n"

    private func eased(_ progress: Double) -> Double { LoomCurve(kind: .timing("easeOut"), duration: 1, delay: 0).progress(at: progress) }

    func testInstancesTakeTheUpdateCurveUnlessTheyHaveTheirOwn() throws {
        let source = Self.turns + """
        MetalView("quad", "red", instances: [["x": on ? 72 : 12, "y": 10, "width": 4, "height": 4]])
            .frame(width: 100, height: 20)
        """
        for own in [false, true] {
            let stage = try Stage(source + (own ? ".animation(duration: 2)" : ""))
            XCTAssertNil(stage.draw(0))
            XCTAssertTrue(stage.session.runtime.handle("turn", []))
            XCTAssertNotNil(stage.draw(1))
            XCTAssertNotNil(stage.draw(1.5))
            XCTAssertEqual(stage.draw(2.1) != nil, own)
            XCTAssertNil(stage.draw(3.1))
            stage.painter.reducesMotion = true
            XCTAssertTrue(stage.session.runtime.handle("turn", []))
            XCTAssertNil(stage.draw(4))
        }
    }

    func testAnAnimatedUpdateMovesResizesFadesAndRecolors() throws {
        let stage = try Stage(Self.turns + """
        ZStack(alignment: .topLeading) {
            Rect().fill(on ? "#0000ff" : "#ff0000").frame(width: on ? 80 : 40, height: 40).margin(leading: on ? 60 : 0).cornerRadius(on ? 20 : 0)
                .opacity(on ? 0.5 : 1).scale(on ? 2 : 1).blur(on ? 4 : 0).border("#00ff00", on ? 4 : 2).id("box")
        }.fillWidth().fillHeight()
        """)
        XCTAssertNil(stage.draw(0))
        let first = try stage.run("turn", 1)
        XCTAssertEqual(first.look.frame, CGRect(x: 0, y: 0, width: 40, height: 40))
        XCTAssertEqual(first.look.opacity, 1)
        XCTAssertNotNil(first.wake)
        let look = try stage.paint(1.5).look, half = eased(0.5)
        XCTAssertEqual(look.frame.minX, 60 * half, accuracy: 1e-6)
        XCTAssertEqual(look.frame.width, 40 + 40 * half, accuracy: 1e-6)
        XCTAssertEqual(look.opacity, 1 - 0.5 * half, accuracy: 1e-6)
        XCTAssertEqual(look.turn.sx, 1 + half, accuracy: 1e-6)
        XCTAssertEqual(look.radii.tl, 20 * half, accuracy: 1e-6)
        XCTAssertEqual(look.border, 2 + 2 * half, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(look.blur), 4 * half, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(look.fill.ink).b, half, accuracy: 0.01)
        let last = try stage.paint(2)
        XCTAssertEqual(last.look.frame, CGRect(x: 60, y: 0, width: 80, height: 40))
        XCTAssertNil(last.wake)
        XCTAssertNil(stage.draw(3))
        XCTAssertFalse(stage.painter.animations.covers(try XCTUnwrap(stage.find("box"))))
    }

    func testAnAnimatedUpdateMorphsDrawsAndCastsShadows() throws {
        let stage = try Stage(Self.turns + """
        state more = false
        ZStack(alignment: .topLeading) {
            Path(on ? (more ? "M0 0 L80 0" : "M0 0 L40 0") : "M0 0 L0 40").contentMode("original").border("#000000", 2).stroke(start: 0, end: on ? (more ? 0.75 : 1) : 0.25).frame(width: 40, height: 40).id("line")
            Path(on ? (more ? "M0 0 L10 20" : "M0 0 L10 10") : "M0 0 L10 5").border("#000000", 2).frame(width: 100, height: 100).id("fitted")
            Rect().fill("#ffffff").frame(width: 40, height: 40).border("#000000", top: on ? (more ? 30 : 20) : 4)
                .shadow(color: "#000000", radius: on ? (more ? 20 : 12) : 4, x: on ? (more ? 16 : 8) : 0, y: 0, opacity: on ? (more ? 1 : 0.75) : 0.25).id("box")
        }.fillWidth().fillHeight()
        """)
        func look(_ id: String) throws -> Shown { stage.painter.shown(try XCTUnwrap(stage.find(id))).look }
        stage.draw(0)
        try stage.run("turn", 1)
        let half = eased(0.5)
        func part(_ from: Double, _ to: Double) -> Double { from + (to - from) * half }
        let steps: [(Bool, [Double], Double, [Double])] = [(false, [20, 12, 8, 0.75, 1], 40, [0, 2.5, 10, 7.5, 0, 0, 10, 10]),
                                                           (true, [30, 20, 16, 1, 0.75], 80, [-5, 5, 15, 15, 0, 0, 10, 20])]
        for (more, ends, line, fitted) in steps {
            let box = try stage.paint(1.5, ["more": .bool(more)]), shadow = try XCTUnwrap(box.look.shadow)
            XCTAssertNotNil(box.wake)
            let stroke = try XCTUnwrap(look("line").pathStroke)
            let values: [Double] = [Double(box.look.sides.top), Double(shadow.radius), Double(shadow.offset.width), Double(shadow.opacity), stroke.end]
            let starts: [Double] = [4, 4, 0, 0.25, 0.25]
            for index in starts.indices { XCTAssertEqual(values[index], part(starts[index], ends[index]), accuracy: 1e-5) }
            let outlines: [String: [Double]] = ["line": [0, 0, part(0, line), part(40, 0)], "fitted": (0..<4).map { part(fitted[$0], fitted[$0 + 4]) }]
            for (id, wanted) in outlines {
                let points = try XCTUnwrap(look(id).pathFrame).content.points
                XCTAssertEqual(points.count, 4)
                for (point, value) in zip(points, wanted) { XCTAssertEqual(Double(point), value, accuracy: 1e-5) }
            }
        }
        let last = try stage.paint(2)
        XCTAssertNil(last.wake)
        XCTAssertEqual([last.look.sides.top, last.look.shadow?.radius], [30, 20])
        XCTAssertNil(try look("line").pathFrame)
        XCTAssertNil(try look("line").pathStroke)
    }

    func testCornersFollowAViewThatOnlyItsParentResizes() throws {
        let stage = try Stage(Self.turns + "ZStack(alignment: .topLeading) { ZStack { Rect().fill(\"#ff0000\").cornerRadius(50).fillWidth().fillHeight().id(\"box\") }.frame(width: 100, height: on ? 20 : 60) }.fillWidth().fillHeight()")
        stage.draw(0)
        XCTAssertEqual(try stage.run("turn", 1).look.radii.tl, 30, accuracy: 1e-6)
        let half = try stage.paint(1.5).look
        XCTAssertEqual(half.radii.tl, 30 - 20 * eased(0.5), accuracy: 1e-6)
        XCTAssertEqual(half.frame.height, 60 - 40 * eased(0.5), accuracy: 1e-6)
    }

    func testAPictureIsAskedForInItsLastSizeWhileItsViewResizes() throws {
        let stage = try Stage(Self.turns + """
        ZStack(alignment: .topLeading) {
            Image("image").padding(h: 6, v: 2).frame(width: on ? 160 : 40, height: 40).id("box")
            Media("media").padding(4).frame(width: 60, height: on ? 30 : 90)
        }.fillWidth().fillHeight()
        """)
        var asked: [String: CGSize] = [:]
        stage.painter.images.host = { name, size in
            asked[name] = size
            return HostPicture(id: 0)
        }
        func sizes(_ draw: () throws -> Void) rethrows -> [String: CGSize] {
            asked = [:]
            try draw()
            return asked
        }
        for _ in 0..<2 {
            let start = stage.painter.time + 1, before = sizes { stage.draw(start) }
            XCTAssertEqual(before.count, 2)
            let during = try [sizes { try stage.run("turn", start + 1) }] + [0.25, 0.5, 0.9].map { step in try sizes { try stage.paint(start + 1 + step) } }
            let width = try stage.paint(start + 1.95).look.frame.width
            XCTAssertTrue(width > 40 && width < 160)
            let last = sizes { stage.draw(start + 3) }
            XCTAssertNotEqual(before["image"], last["image"])
            XCTAssertNotEqual(before["media"], last["media"])
            for step in during { XCTAssertEqual(step, last) }
        }
    }

    func testAViewWithAMaskIsDrawnWhileAnUpdateMovesAnother() throws {
        let stage = try Stage(Self.turns + """
        ZStack(alignment: .topLeading) {
            Image("masked").frame(width: 20, height: 20).keyframes(maskWidth: [10, 10], duration: 10, curve: "linear").id("masked")
            Image("moved").frame(width: 20, height: 20).margin(leading: on ? 100 : 0).id("box")
        }.fillWidth().fillHeight()
        """), draw = pictures(stage)
        _ = draw(0, [:])
        try stage.run("turn", 1)
        let drawn = draw(1.5, [:])
        XCTAssertEqual(drawn["masked"], CGRect(x: 0, y: 0, width: 20, height: 20))
        XCTAssertEqual(try XCTUnwrap(drawn["moved"]).minX, 100 * eased(0.5), accuracy: 1e-6)
        XCTAssertEqual(stage.painter.shown(try XCTUnwrap(stage.find("masked"))).look.revealMask?.rect.width, 10)
    }

    func testOnlyAnAnimatedUpdateRecordsTheOldLooks() throws {
        let stage = try Stage(Self.turns + "on jump() { on = !on }\non idle() { withAnimation(1) { on = on } }\nZStack(alignment: .topLeading) { Rect().frame(width: 40, height: 40).offset(x: on ? 100 : 0).id(\"box\") }.fillWidth().fillHeight()")
        stage.draw(0)
        let box = try XCTUnwrap(stage.find("box"))
        XCTAssertTrue(stage.session.runtime.handle("jump", []))
        XCTAssertFalse(stage.painter.animations.covers(box))
        XCTAssertNil(stage.draw(1))
        XCTAssertTrue(stage.session.runtime.handle("idle", []))
        XCTAssertNil(stage.draw(2))
        XCTAssertFalse(stage.painter.animations.covers(box))
        XCTAssertEqual(try stage.paint(2).look.turn.x, 100)
        XCTAssertNotNil(try stage.run("turn", 3).wake)
    }

    func testTheAnimationOfAViewWinsOverTheUpdate() throws {
        let stage = try Stage(Self.turns + """
        ZStack(alignment: .topLeading) {
            Rect().frame(width: 40, height: 40).offset(x: on ? 100 : 0).animation(duration: 2, curve: "linear").id("box")
            Rect().frame(width: 40, height: 40).offset(x: on ? 100 : 0).fill(on ? "#0000ff" : "#ff0000").colorAnimation(duration: 2, curve: "linear").id("color")
        }.fillWidth().fillHeight()
        """)
        stage.draw(0)
        try stage.run("turn", 1)
        XCTAssertEqual(try stage.paint(1.5).look.turn.x, 25, accuracy: 1e-6)
        let color = stage.painter.shown(try XCTUnwrap(stage.find("color"))).look
        XCTAssertEqual(color.turn.x, 100 * eased(0.5), accuracy: 1e-6)
        XCTAssertEqual(color.fill.ink, Ink(0.75, 0, 0.25))
    }

    func testAnUpdateDuringAnotherOneGoesOnFromWhatIsShown() throws {
        for color in ["", ".colorAnimation(duration: 1)"] {
            let stage = try Stage(Self.turns + "state x = 0\nZStack(alignment: .topLeading) { Rect().frame(width: 40, height: 40).offset(x: on ? 100 : x).opacity(x == 0 ? 1 : 0.5)\(color).id(\"box\") }.fillWidth().fillHeight()")
            stage.draw(0)
            try stage.run("turn", 1)
            let shown = 100 * eased(0.5)
            XCTAssertEqual(try stage.run("turn", 1.5).look.turn.x, shown, accuracy: 1e-6)
            let redirected = try stage.paint(2, ["x": .int(40)])
            XCTAssertEqual(redirected.look.turn.x, shown + (40 - shown) * eased(0.5), accuracy: 1e-6)
            XCTAssertEqual(redirected.look.opacity, 0.5)
            XCTAssertNotNil(redirected.wake)
            let last = try stage.paint(2.5)
            XCTAssertEqual(last.look.turn.x, 40)
            XCTAssertNil(last.wake)
            XCTAssertEqual(try stage.paint(3, ["x": .int(60)]).look.turn.x, 60)
        }
    }

    func testUpdatesBetweenTwoFramesShareTheLongerAnimation() throws {
        let stage = try Stage(Self.turns + "state wide = false\non widen() { withAnimation(0.5) { wide = true } }\nZStack(alignment: .topLeading) { Rect().frame(width: wide ? 80 : 40, height: 40).offset(x: on ? 100 : 0).id(\"box\") }.fillWidth().fillHeight()")
        stage.draw(0)
        for action in ["turn", "widen"] {
            XCTAssertTrue(stage.session.runtime.handle(action, []))
            _ = stage.session.layout(in: stage.size)
        }
        XCTAssertEqual(try stage.paint(1).look.turn.x, 0)
        let look = try stage.paint(1.5).look
        XCTAssertEqual(look.turn.x, 100 * eased(0.5), accuracy: 1e-6)
        XCTAssertEqual(look.turn.x / 100, (look.frame.width - 40) / 40, accuracy: 1e-6)
    }

    func testTheHostCanGiveTheUpdateASpring() throws {
        let stage = try box(".offset(x: on ? 100 : 0)")
        stage.draw(0)
        stage.session.runtime.animateNextFlush(1, curve: .spring(response: 0.4, bounce: 0.4))
        try stage.paint(1, ["on": .bool(true)])
        let highest = try (0..<120).map { try stage.paint(1 + Double($0) / 120).look.turn.x }.max()
        XCTAssertGreaterThan(try XCTUnwrap(highest), 101)
    }

    func testNewViewsAppearInPlaceDuringAnAnimatedUpdate() throws {
        let stage = try Stage(Self.turns + """
        ZStack(alignment: .topLeading) { VStack(spacing: 0, alignment: .leading) {
            if on { Rect().frame(width: 40, height: 20).id("new") }
            Rect().frame(width: 40, height: 20).offset(x: on ? 50 : 0).hidden(!on).id("shown")
            Rect().frame(width: 40, height: 20).id("box")
        } }.fillWidth().fillHeight()
        """)
        stage.draw(0)
        let first = try stage.run("turn", 1)
        XCTAssertEqual(first.look.frame.minY, 0)
        for id in ["new", "shown"] { XCTAssertFalse(stage.painter.animations.covers(try XCTUnwrap(stage.find(id))), id) }
        XCTAssertEqual(try stage.paint(2).look.frame.minY, 40)
    }

    func testAnAnimatedUpdateBeforeTheFirstFrameStartsInPlace() throws {
        let stage = try Stage(Self.turns + "ZStack(alignment: .topLeading) { Rect().frame(width: 40, height: 40).offset(x: on ? 100 : 0).id(\"box\") }.fillWidth().fillHeight()")
        _ = stage.session.layout(in: stage.size)
        let first = try stage.run("turn", 1)
        XCTAssertEqual(first.look.turn.x, 100)
        XCTAssertNil(first.wake)
    }

    func testResizingTheWindowLandsAnAnimatedUpdate() throws {
        let stage = try Stage(Self.turns + "ZStack(alignment: .leading) { Rect().fill(\"#ff0000\").frame(width: on ? \"100%\" : \"50%\", height: 20).id(\"box\") }.fillWidth().fillHeight()")
        stage.draw(0)
        try stage.run("turn", 1)
        stage.size.width = 300
        let resized = try stage.paint(1.5)
        XCTAssertEqual(resized.look.frame.width, 300)
        XCTAssertNil(resized.wake)
        stage.size.width = 200
        let both = try stage.run("turn", 2)
        XCTAssertEqual(both.look.frame.width, 100)
        XCTAssertNil(both.wake)
    }

    func testRowsMadeByScrollingDoNotJoinAnAnimatedUpdate() throws {
        let stage = try Stage(Self.turns + """
        ScrollView { List(spacing: 0) { for row in range(400) key row {
            ZStack(alignment: .leading) { Rect().fill("#ff0000").frame(width: 20, height: 20).offset(x: on ? 30 : 0) }.frame(height: 20).fillWidth().opacity(row % 3 == 0 ? 0.5 : 1).id("\\(row)")
        } } }.fillWidth().fillHeight().id("scroll")
        """)
        stage.draw(0)
        XCTAssertTrue(stage.session.runtime.handle("turn", []))
        XCTAssertNotNil(stage.draw(1))
        let scroll = try XCTUnwrap(stage.find("scroll"))
        for frame in 1...10 {
            scroll.scrollOffset.y = CGFloat(frame) * 410
            stage.draw(1 + Double(frame) / 60)
            let row = try XCTUnwrap(stage.find("\(frame * 21)"))
            XCTAssertFalse(stage.painter.animations.moves(row), "\(frame)")
            XCTAssertFalse(stage.painter.animations.moves(try XCTUnwrap(row.children.first)), "\(frame)")
        }
        XCTAssertNil(stage.draw(1.5))
    }

    func testAnAnimatedUpdateFollowsTheClockOfItsContainerAndReducedMotion() throws {
        let stage = try Stage(Self.turns + "ZStack(alignment: .topLeading) { Rect().frame(width: 40, height: 40).offset(x: on ? 100 : 0).id(\"box\") }.fillWidth().fillHeight().speed(0.5)")
        stage.painter.reducesMotion = true
        stage.draw(0)
        try stage.run("turn", 1)
        XCTAssertEqual(try stage.paint(2).look.turn.x, 100 * eased(0.5), accuracy: 1e-6)
        XCTAssertNil(try stage.paint(3).wake)
    }

    func testAMovingViewTurnsBackFromWhereItIs() throws {
        let stage = try Stage("""
        state open = false
        ZStack(alignment: .topLeading) { VStack(spacing: 0, alignment: .leading) {
            Rect().frame(width: 20, height: open ? 100 : 0)
            Rect().fill("#ff0000").frame(width: 40, height: 40).animation(duration: 1, curve: "linear").id("box")
        } }.fillWidth().fillHeight()
        """)
        for time in [0.0, 1] { XCTAssertNil(stage.draw(time)) }
        stage.draw(2, ["open": .bool(true)])
        XCTAssertEqual(try stage.paint(2.5).look.frame.minY, 50, accuracy: 0.001)
        XCTAssertNotNil(stage.draw(2.5, ["open": .bool(false)]))
        XCTAssertEqual(try stage.paint(3).look.frame.minY, 25, accuracy: 0.001)
        XCTAssertNil(try stage.paint(4).wake)
        stage.draw(5, ["open": .bool(true)])
        XCTAssertEqual(try stage.paint(5.5).look.frame.minY, 50, accuracy: 0.001)
    }

    func testAMovingViewShowsANewThemePressHoverSizeAndStyle() throws {
        let stage = try Stage(Self.turns + """
        state low = false
        ZStack(alignment: .topLeading) {
            Rect().fill("card").hoverColor("#0000ff").pressColor("#00ff00").frame(width: 40, height: low ? 20 : 40).cornerRadius(999).opacity(low ? 0.5 : 1).margin(leading: on ? 100 : 0).id("box")
        }.fillWidth().fillHeight()
        """)
        let night = try Palette(file: nil, name: "Night"), box = try XCTUnwrap(stage.find("box")), painter = stage.painter
        let day = painter.palette.colors["card"]
        func look(_ time: Double, _ changes: [String: Value] = [:]) throws -> Shown {
            try stage.paint(time, changes)
            let look = try stage.paint(time + 0.01).look
            XCTAssertEqual(look.frame.minX, 100 * eased(time - 0.99), accuracy: 1e-6)
            return look
        }
        stage.draw(0)
        try stage.run("turn", 1)
        XCTAssertEqual(try look(1.1).fill.ink, day)
        painter.type.palette = night
        XCTAssertEqual(try look(1.2).fill.ink, night.colors["card"])
        painter.hoverColored = box
        XCTAssertEqual(try look(1.3).fill.ink, Ink(0, 0, 1))
        painter.pressed = box
        XCTAssertEqual(try look(1.4).fill.ink, Ink(0, 1, 0))
        (painter.pressed, painter.hoverColored) = (nil, nil)
        let round = try look(1.5)
        XCTAssertEqual(round.fill.ink, night.colors["card"])
        XCTAssertEqual(round.radii, Radii(20))
        XCTAssertEqual(round.opacity, 1)
        let low = try look(1.6, ["low": .bool(true)])
        XCTAssertEqual(low.frame.height, 20)
        XCTAssertEqual(low.radii, Radii(10))
        XCTAssertEqual(low.opacity, 0.5)
        XCTAssertNil(try stage.paint(2).wake)
    }

    func testAColorStartsFromTheThemeThatCameWhileTheViewRested() throws {
        let stage = try Stage(Self.turns + """
        Rect().fill(on ? "#ff0000" : "card").frame(width: 40, height: 40).animation(duration: 1, curve: "linear").id("box")
        """)
        let night = try Palette(file: nil, name: "Night")
        stage.draw(0)
        stage.painter.type.palette = night
        stage.draw(1)
        try stage.run("turn", 2)
        XCTAssertEqual(try stage.paint(2.5).look.fill.ink, try XCTUnwrap(night.colors["card"]).mixed(Ink(1, 0, 0), 0.5))
    }

    func testAKeptLookIsTheOneOfThatFrameInEveryKindOfMotion() throws {
        for motion in [
            "",
            ".animation(duration: 0.5)",
            ".animation(.bouncy)",
            ".animation(duration: 0.4, curve: \"linear\", delay: 0.3)",
            ".colorAnimation(duration: 0.3)",
            ".animation(duration: 1.5, curve: \"linear\").colorAnimation(duration: 0.2)",
            ".keyframes(x: [0, 30, 0], opacity: [1, 0.2, 1], width: [40, 70, 40], cornerRadius: [0, 20, 0], duration: 0.7, repeat: true)",
            ".keyframes(x: low ? [] : [0, 30], scale: low ? [] : [1, 2], duration: 3, settle: 0.5)",
            ".keyframes(y: [0, 30], background: [\"#ff0000\", \"#00ff00\"], duration: 0.8, restart: low).animation(duration: 0.5)",
            ".keyframes(maskWidth: [0, 40], blur: [0, 8], shadowOpacity: [0, 1], duration: 0.6, autoreverse: true, repeat: true)"
        ] {
            let source = """
            meta structuralAnimation = 0.6
            state items = [1]
            state low = false
            state mirrored = false
            \(Self.turns)
            ZStack(alignment: .topLeading) { VStack(spacing: 0, alignment: .leading) {
                for item in items key item { Rect().frame(width: 20, height: 20) }
                Rect().fill("card").hoverColor("#0000ff").pressColor("#00ff00").border("separator", low ? 3 : 1).shadow(radius: low ? 8 : 2, y: 2)
                    .frame(width: 40, height: low ? 20 : 40).cornerRadius(999).opacity(low ? 0.5 : 1).offset(x: on ? 50 : 0)\(motion).id("box")
                HStack(spacing: 0) { Rect().fill("card").fillWidth().fillHeight().cornerRadius(999).offset(x: 10).layoutDirection(.leftToRight)\(motion).id("bar") }
                    .frame(width: 60, height: low ? 10 : 30)
            } }.fillWidth().fillHeight().layoutDirection(mirrored ? .rightToLeft : .leftToRight)
            """
            let stage = try Stage(source), fresh = try Stage(source), night = try Palette(file: nil, name: "Night")
            for stage in [stage, fresh] { stage.session.engine.rightToLeft = true }
            func shown(_ stage: Stage, _ frame: Int) throws -> [String] {
                let painter = stage.painter, box = try XCTUnwrap(stage.find("box")), bar = try XCTUnwrap(stage.find("bar"))
                func forget() { if stage === fresh { painter.type.palette = painter.type.palette } }
                switch frame {
                case 5: stage.session.runtime.set("items", numbers([1, 2]))
                case 12: painter.type.palette = night
                case 18: painter.hoverColored = box
                case 24: painter.pressed = box
                case 30: (painter.pressed, painter.hoverColored) = (nil, nil)
                case 36, 80: stage.session.runtime.set("low", .bool(frame == 36))
                case 44, 90: XCTAssertTrue(stage.session.runtime.handle("turn", []))
                case 50, 135: stage.session.runtime.set("items", numbers(frame == 50 ? [2] : [2, 3]))
                case 58, 96: stage.session.runtime.set("mirrored", .bool(frame == 58))
                default: break
                }
                forget()
                let wake = stage.draw(Double(frame) / 60)
                forget()
                return ["\(painter.shown(box))", "\(painter.shown(bar))", "\(String(describing: wake))"]
            }
            for frame in 0..<150 { XCTAssertEqual(try shown(stage, frame), try shown(fresh, frame), "\(motion) \(frame)") }
        }
    }

    func testKeyframesStartAnewAfterReducedMotion() throws {
        let stage = try box(#".keyframes(x: [0, 100], duration: 1, curve: "linear")"#)
        stage.draw(0)
        XCTAssertEqual(try stage.paint(0.5).look.turn.x, 50, accuracy: 0.001)
        stage.painter.reducesMotion = true
        XCTAssertNil(try stage.paint(0.6).wake)
        XCTAssertEqual(try stage.paint(0.6).look.turn.x, 0)
        stage.painter.reducesMotion = false
        XCTAssertNotNil(try stage.paint(0.7).wake)
        XCTAssertEqual(try stage.paint(1.2).look.turn.x, 50, accuracy: 0.001)
    }

    func testViewsThatStartTogetherKeepTheirOwnCurvesClocksAndStarts() throws {
        let linear = ".animation(duration: 1, curve: \"linear\")", eased = LoomCurve(kind: .timing("easeIn"), duration: 1, delay: 0).progress(at: 0.5)
        let views: [(state: String, motion: String, width: Double)] = [
            ("open", linear, 70),
            ("open", ".animation(duration: 1, curve: \"easeIn\")", 20 + 100 * eased),
            ("open", ".animation(duration: 2, curve: \"linear\")", 45),
            ("open", ".animation(duration: 1, curve: \"linear\", delay: 0.25)", 45),
            ("open", linear + ".speed(0.5)", 45),
            ("late", linear, 45)
        ]
        let marks = views.enumerated().map { "Rect().frame(width: \($1.state) ? 120 : 20, height: 20)\($1.motion).id(\"view\($0)\")" }
        let stage = try Stage("state open = false\nstate late = false\nVStack(spacing: 0, alignment: .leading) { \(marks.joined(separator: "\n")) }.fillWidth().fillHeight()")
        for time in [0.0, 1] { XCTAssertNil(stage.draw(time)) }
        stage.draw(2, ["open": .bool(true)])
        stage.draw(2.25, ["late": .bool(true)])
        stage.draw(2.5)
        for (index, view) in views.enumerated() {
            XCTAssertEqual(Double(stage.painter.shown(try XCTUnwrap(stage.find("view\(index)"))).look.frame.width), view.width, accuracy: 0.001, "\(view)")
        }
    }

    func testClicksAndScreenReadersUseTheFinalPlaceAtOnce() throws {
        let screen = try Screen(document: LoomCompiler.compile(Self.turns + "ZStack(alignment: .topLeading) { Rect().frame(width: 40, height: 40).margin(leading: on ? 100 : 0).accessibilityLabel(\"box\").onTap { withAnimation(1) { on = !on } } }.fillWidth().fillHeight()"), title: "", size: CGSize(width: 200, height: 100), state: [:])
        let box = { screen.accessNodes().first { $0.label == "box" }?.frame.minX }
        func click(_ x: CGFloat, _ time: Double) {
            screen.down(CGPoint(x: x, y: 20), button: 0, clicks: 1, modifiers: 0)
            screen.up(CGPoint(x: x, y: 20), button: 0, clicks: 1, modifiers: 0)
            screen.frame(CGSize(width: 200, height: 100), scale: 1, time: time)
        }
        screen.frame(CGSize(width: 200, height: 100), scale: 1, time: 0)
        XCTAssertEqual(box(), 0)
        click(20, 1)
        XCTAssertEqual(box(), 100)
        XCTAssertTrue(screen.painter.animations.moves(try XCTUnwrap(screen.runtime.root.children.first)))
        click(20, 1.1)
        XCTAssertEqual(box(), 100)
        click(120, 1.2)
        XCTAssertEqual(box(), 0)
    }

    private static let list = """
    state items = [1, 2, 3]
    state tall = false
    state tint = "#ff0000"
    state shift = 0
    ZStack(alignment: .topLeading) { ScrollView { List(spacing: 0) { for item in items key item {
        Rect().fill(tint).frame(height: tall && item == 1 ? 50 : 20).fillWidth().opacity(tint == "#ff0000" ? 1 : 0.5).id("\\(item)")
    } } }.fillWidth().height(80).offset(x: shift).id("scroll")
    Rect().frame(width: 20, height: 20).margin(leading: shift).id("box") }.fillWidth().fillHeight()
    """

    private func listStage(_ seconds: Double? = 1, _ source: String = AnimationTests.list) throws -> Stage {
        let stage = try Stage((seconds.map { "meta structuralAnimation = \($0)\n" } ?? "") + source)
        XCTAssertNil(stage.draw(0))
        return stage
    }

    private func top(_ id: String, _ stage: Stage) throws -> CGFloat { stage.painter.shown(try XCTUnwrap(stage.find(id), id)).look.frame.minY }

    private func numbers(_ values: [Int]) -> Value { .list(values.map { .int($0) }) }

    func testRowsSlideWhenARowIsAddedRemovedOrResized() throws {
        let half = eased(0.5)
        for (change, from, to) in [(["items": numbers([1, 9, 2, 3])], 20.0, 40.0), (["items": numbers([2, 3])], 20, 0), (["tall": .bool(true)], 20, 50)] as [([String: Value], Double, Double)] {
            let stage = try listStage()
            XCTAssertNotNil(stage.draw(1, change))
            XCTAssertEqual(try top("2", stage), from)
            XCTAssertEqual(try XCTUnwrap(stage.find("2")).frame.minY, to)
            XCTAssertNotNil(stage.draw(1.5))
            XCTAssertEqual(try top("2", stage), from + (to - from) * half, accuracy: 1e-6)
            XCTAssertNil(stage.draw(2))
            XCTAssertEqual(try top("2", stage), to)
            XCTAssertNil(stage.draw(3))
            XCTAssertFalse(stage.painter.animations.covers(try XCTUnwrap(stage.find("2"))))
        }
    }

    func testAGrowingRowChangesItsHeightWithTheRowsBelow() throws {
        let stage = try listStage()
        stage.draw(1, ["tall": .bool(true)])
        stage.draw(1.5)
        let row = stage.painter.shown(try XCTUnwrap(stage.find("1"))).look.frame
        XCTAssertEqual(row.minY, 0, accuracy: 1e-6)
        XCTAssertEqual(row.height, 20 + 30 * eased(0.5), accuracy: 1e-6)
        XCTAssertEqual(row.maxY, try top("2", stage), accuracy: 1e-6)
    }

    func testAStructuralUpdateAnimatesOnlyPlaceAndSize() throws {
        let stage = try listStage()
        stage.draw(1, ["items": numbers([9, 1, 2, 3]), "tint": .string("#0000ff")])
        stage.draw(1.5)
        let row = stage.painter.shown(try XCTUnwrap(stage.find("1"))).look
        XCTAssertEqual(row.frame.minY, 20 * eased(0.5), accuracy: 1e-6)
        XCTAssertEqual(row.opacity, 0.5)
        XCTAssertEqual(row.fill.ink, Ink(0, 0, 1))
    }

    func testOtherUpdatesApplyAtOnceInAStructuralDocument() throws {
        let stage = try listStage()
        for (time, change) in [(1.0, ["tint": .string("#0000ff")]), (2, ["shift": .int(50)])] as [(Double, [String: Value])] {
            XCTAssertNil(stage.draw(time, change))
        }
        XCTAssertEqual(stage.painter.shown(try XCTUnwrap(stage.find("box"))).look.frame.minX, 50)
        XCTAssertNotNil(stage.draw(3, ["tall": .bool(true)]))
        XCTAssertNil(stage.draw(5, ["shift": .int(0)]))
    }

    func testRowsJumpWithoutAStructuralDuration() throws {
        for seconds in [nil, 0] as [Double?] {
            let stage = try listStage(seconds)
            XCTAssertNil(stage.draw(1, ["items": numbers([9, 1, 2, 3])]))
            XCTAssertEqual(try top("1", stage), 20)
        }
        let host = try listStage(nil)
        host.session.structuralAnimation = 1
        XCTAssertNotNil(host.draw(1, ["items": numbers([9, 1, 2, 3])]))
        XCTAssertEqual(try top("1", host), 0)
    }

    func testChildrenOfAStackMakeRoom() throws {
        let stage = try listStage(1, "state on = false\nstate gone = true\nZStack(alignment: .topLeading) { VStack(spacing: 0) { if on { Rect().frame(width: 40, height: 20).id(\"new\") }; Rect().frame(width: 40, height: 20).hidden(gone).id(\"back\"); Rect().frame(width: 40, height: 20).id(\"box\") } }.fillWidth().fillHeight()")
        stage.draw(1, ["on": .bool(true)])
        XCTAssertEqual(try top("box", stage), 0)
        XCTAssertEqual(try top("new", stage), 0)
        stage.draw(1.5)
        XCTAssertEqual(try top("box", stage), 20 * eased(0.5), accuracy: 1e-6)
    }

    func testAStructuralUpdateDoesNotAnimateBordersAndShadows() throws {
        let stage = try listStage(1, """
        state on = false
        ZStack(alignment: .topLeading) { VStack(spacing: 0) {
            if on { Rect().frame(width: 40, height: 20) }
            Rect().frame(width: 40, height: 20).border("#000000", top: on ? 8 : 4).shadow(color: "#000000", radius: on ? 12 : 4, x: 0, y: 0, opacity: on ? 0.75 : 0.25).id("box")
            Path(on ? "M0 0 L40 0" : "M0 0 L0 40").contentMode("original").border("#000000", 2).stroke(start: 0, end: on ? 1 : 0.25).frame(width: 40, height: 40).id("line")
        } }.fillWidth().fillHeight()
        """)
        XCTAssertNotNil(stage.draw(1, ["on": .bool(true)]))
        let look = try stage.paint(1.5).look, line = stage.painter.shown(try XCTUnwrap(stage.find("line"))).look
        XCTAssertEqual(look.frame.minY, 20 * eased(0.5), accuracy: 1e-6)
        XCTAssertEqual([look.sides.top, look.shadow?.radius], [8, 12])
        XCTAssertEqual(look.shadow?.opacity, 0.75)
        XCTAssertEqual(line.frame.minY, 20 + 20 * eased(0.5), accuracy: 1e-6)
        XCTAssertNil(line.pathFrame)
        XCTAssertNil(line.pathStroke)
    }

    func testAReturningViewStartsInPlaceInAStructuralUpdate() throws {
        let stage = try listStage(1, "state on = false\nstate gone = false\nZStack(alignment: .topLeading) { VStack(spacing: 0) { if on { Rect().frame(width: 40, height: 20) }; Rect().frame(width: 40, height: 20).hidden(gone).id(\"back\"); Rect().frame(width: 40, height: 20).id(\"box\") } }.fillWidth().fillHeight()")
        stage.draw(1, ["gone": .bool(true)])
        XCTAssertNil(stage.draw(3))
        stage.draw(4, ["gone": .bool(false), "on": .bool(true)])
        XCTAssertEqual(try top("back", stage), 20)
        XCTAssertEqual(try top("box", stage), 0)
    }

    func testAStructuralUpdateDuringAnotherOneGoesOnFromWhatIsShown() throws {
        let stage = try listStage()
        stage.draw(1, ["items": numbers([9, 1, 2, 3])])
        stage.draw(1.5, ["items": numbers([1, 2, 3]), "tint": .string("#0000ff")])
        let shown = 20 * eased(0.5)
        XCTAssertEqual(try top("1", stage), shown, accuracy: 1e-6)
        XCTAssertEqual(stage.painter.shown(try XCTUnwrap(stage.find("1"))).look.opacity, 0.5)
        stage.draw(2)
        XCTAssertEqual(try top("1", stage), shown * (1 - eased(0.5)), accuracy: 1e-6)
        XCTAssertNil(stage.draw(2.5))
        XCTAssertEqual(try top("1", stage), 0)
    }

    func testTheAnimationOfARowAndWithAnimationWinOverTheStructuralOne() throws {
        let own = try listStage(1, "state items = [1, 2]\nZStack(alignment: .topLeading) { List(spacing: 0) { for item in items key item { Rect().frame(height: 20).fillWidth().animation(duration: 2, curve: \"linear\").id(\"\\(item)\") } } }.fillWidth().fillHeight()")
        own.draw(1, ["items": numbers([9, 1, 2])])
        own.draw(1.5)
        XCTAssertEqual(try top("1", own), 5, accuracy: 1e-6)
        let asked = try listStage()
        asked.session.runtime.animateNextFlush(2)
        asked.draw(1, ["items": numbers([9, 1, 2, 3]), "tint": .string("#0000ff")])
        asked.draw(2)
        let row = asked.painter.shown(try XCTUnwrap(asked.find("1"))).look
        XCTAssertEqual(row.frame.minY, 20 * eased(0.5), accuracy: 1e-6)
        XCTAssertEqual(row.opacity, 1 - 0.5 * eased(0.5), accuracy: 1e-6)
    }

    func testAnUpdateAndAnEarlierStructuralOneBetweenTwoFramesBothRun() throws {
        let stage = try listStage(0.5)
        stage.session.runtime.set("items", numbers([9, 1, 2, 3]))
        _ = stage.session.layout(in: stage.size)
        stage.session.runtime.animateNextFlush(1)
        stage.draw(1, ["shift": .int(50)])
        XCTAssertEqual(try top("1", stage), 0)
        stage.draw(1.5)
        XCTAssertEqual(try top("1", stage), 20 * eased(0.5), accuracy: 1e-6)
        XCTAssertEqual(stage.painter.shown(try XCTUnwrap(stage.find("box"))).look.frame.minX, 50 * eased(0.5), accuracy: 1e-6)
    }

    private func pictures(_ stage: Stage) -> (Double, [String: Value]) -> [String: CGRect] {
        var drawn: [String: CGRect] = [:]
        stage.painter.art = { name, canvas, rect in
            drawn[name] = canvas.t.bounds(rect)
            return true
        }
        return { time, changes in
            drawn = [:]
            stage.draw(time, changes)
            return drawn
        }
    }

    func testPlainViewsAreDrawnWhereTheUpdateMovesThem() throws {
        let source = "state on = false\nZStack(alignment: .topLeading) { VStack(spacing: 0, alignment: .leading) { if on { Rect().frame(width: 20, height: 40) }; HStack(spacing: 0) { Image(\"face\").frame(width: 20, height: 20) } } }.fillWidth().fillHeight()"
        for asked in [true, false] {
            let stage = try listStage(asked ? nil : 1, source), draw = pictures(stage)
            XCTAssertEqual(draw(0, [:])["face"]?.minY, 0)
            if asked { stage.session.runtime.animateNextFlush(1) }
            XCTAssertEqual(draw(1, ["on": .bool(true)])["face"]?.minY, 0)
            XCTAssertEqual(try XCTUnwrap(draw(1.5, [:])["face"]).minY, 40 * eased(0.5), accuracy: 1e-6)
            XCTAssertEqual(draw(2, [:])["face"]?.minY, 40)
        }
    }

    func testRowsSlideInAndOutOfTheWindow() throws {
        let stage = try listStage(1, "state items = [1, 2, 3, 4, 5, 6]\nScrollView { List(spacing: 0) { for item in items key item { Image(\"\\(item)\").frame(width: 20, height: 20) } } }.fillWidth().fillHeight()"), draw = pictures(stage)
        stage.size = CGSize(width: 200, height: 60)
        XCTAssertEqual(draw(0, [:])["3"]?.minY, 40)
        let out = draw(1, ["items": numbers([7, 8, 9, 1, 2, 3, 4, 5, 6])])
        XCTAssertEqual(out["3"]?.minY, 40)
        XCTAssertEqual(try XCTUnwrap(draw(1.1, [:])["3"]).minY, 40 + 60 * eased(0.1), accuracy: 1e-6)
        XCTAssertNil(stage.draw(3))
        let back = draw(4, ["items": numbers([1, 2, 3, 4, 5, 6])])
        XCTAssertEqual(back["1"]?.minY, 60)
        XCTAssertEqual(try XCTUnwrap(draw(4.5, [:])["1"]).minY, 60 - 60 * eased(0.5), accuracy: 1e-6)
    }

    func testStructuralUpdatesBetweenTwoFramesStartFromTheLastFrame() throws {
        let stage = try listStage()
        for items in [[9, 1, 2, 3], [8, 9, 1, 2, 3]] {
            stage.session.runtime.set("items", numbers(items))
            _ = stage.session.layout(in: stage.size)
        }
        stage.draw(1)
        XCTAssertEqual(try top("1", stage), 0)
        stage.draw(1.5)
        XCTAssertEqual(try top("1", stage), 40 * eased(0.5), accuracy: 1e-6)
    }

    func testAStructuralUpdateKeepsAnEarlierAnimatedOne() throws {
        let stage = try listStage()
        stage.session.runtime.animateNextFlush(1)
        stage.session.runtime.set("tint", .string("#0000ff"))
        _ = stage.session.layout(in: stage.size)
        stage.draw(1, ["items": numbers([9, 1, 2, 3])])
        stage.draw(1.5)
        let row = stage.painter.shown(try XCTUnwrap(stage.find("1"))).look
        XCTAssertEqual(row.opacity, 1 - 0.5 * eased(0.5), accuracy: 1e-6)
        XCTAssertEqual(row.frame.minY, 20 * eased(0.5), accuracy: 1e-6)
    }

    func testANewRowFromARecycledOneAppearsInPlace() throws {
        let stage = try listStage(1, "state items = \(Array(1...400))\nScrollView { List(spacing: 0) { for item in items key item { ZStack { Rect().frame(width: 20, height: 20) }.frame(height: 20).fillWidth().id(\"\\(item)\") } } }.fillWidth().fillHeight().id(\"scroll\")")
        let scroll = try XCTUnwrap(stage.find("scroll"))
        for (time, offset) in [(1.0, 2000.0), (2, 4000), (3, 0)] {
            scroll.scrollOffset.y = offset
            stage.draw(time)
        }
        stage.draw(4, ["items": numbers([1, 2, 901, 902, 903] + Array(3...400))])
        for id in ["901", "902", "903"] { XCTAssertFalse(stage.painter.animations.moves(try XCTUnwrap(stage.find(id))), id) }
        XCTAssertEqual(try top("901", stage), 40)
        XCTAssertEqual(try top("3", stage), 40)
    }

    func testAGrowingFieldMovesWhatIsBelowIt() throws {
        for (view, moves) in [("TextField(\"\")", true), ("Rect()", false)] {
            let stage = try listStage(1, "state tall = false\nZStack(alignment: .topLeading) { VStack(spacing: 0, alignment: .leading) { \(view).frame(width: 100, height: tall ? 60 : 30); Rect().frame(width: 40, height: 20).id(\"box\") } }.fillWidth().fillHeight()")
            XCTAssertEqual(stage.draw(1, ["tall": .bool(true)]) != nil, moves, view)
            stage.draw(1.5)
            XCTAssertEqual(try top("box", stage), moves ? 30 + 30 * eased(0.5) : 60, accuracy: 1e-6, view)
        }
    }

    func testScrollingAndResizingDoNotStartAStructuralAnimation() throws {
        let stage = try listStage(1, """
        ScrollView { List(spacing: 0) { for row in range(400) key row {
            Rect().frame(height: 20 + row % 3 * 7).fillWidth().id("\\(row)")
        } } }.fillWidth().fillHeight().id("scroll")
        """)
        let scroll = try XCTUnwrap(stage.find("scroll"))
        for frame in 1...20 {
            scroll.scrollOffset.y = CGFloat(frame) * 210
            XCTAssertNil(stage.draw(Double(frame) / 60), "\(frame)")
        }
        stage.size = CGSize(width: 150, height: 120)
        XCTAssertNil(stage.draw(2))
    }

    private func scrolled(_ offset: CGFloat = 0, anchor: String = "", _ rows: String = "", foot: String = "", asked: Bool = false, in container: String = "List(spacing: 0)") throws -> (Stage, (Double, [Int]?) -> [String: CGFloat]) {
        let stage = try Stage("""
        \(asked ? "" : "meta structuralAnimation = 1")
        state items = \(Array(1...30))
        ZStack(alignment: .topLeading) { ScrollView\(anchor) { VStack(spacing: 0, alignment: .leading) {
            \(container) { for item in items key item { Image("\\(item)").frame(width: 20, height: 20)\(rows) } }
            \(foot)
        } }.fillWidth().frame(height: 100).id("scroll") }.fillWidth().fillHeight()
        """)
        let draw = pictures(stage)
        _ = draw(0, [:])
        if offset > 0 { try XCTUnwrap(stage.find("scroll")).scrollOffset.y = offset }
        XCTAssertNil(stage.draw(0.5))
        return (stage, { time, items in
            if asked, items != nil { stage.session.runtime.animateNextFlush(1) }
            return draw(time, items.map { ["items": self.numbers($0)] } ?? [:]).mapValues(\.minY).filter { $0.value > -20 && $0.value < 100 }
        })
    }

    private func check(_ drawn: [String: CGFloat], _ expected: [String: Double], _ message: String = "", line: UInt = #line) {
        XCTAssertEqual(drawn.keys.sorted(), expected.keys.sorted(), message, line: line)
        for (name, y) in expected { XCTAssertEqual(drawn[name] ?? .nan, y, accuracy: 0.02, "\(name) \(message)", line: line) }
    }

    func testRowsInViewStayWhenRowsAboveThemChange() throws {
        let still = ["6": 0.0, "7": 20, "8": 40, "9": 60, "10": 80]
        for (asked, rows, foot) in [(false, "", ""), (true, "", ""), (false, ".animation(duration: 2, curve: \"linear\")", ""), (false, "", "Rect().frame(height: 20)")] {
            let (stage, draw) = try scrolled(100, rows, foot: foot, asked: asked)
            for (time, items) in [(1.0, [91, 92] + Array(1...30)), (3, Array(3...30)), (5, Array(-200...30)), (7, Array(-200...5) + [93, 94] + Array(6...30))] {
                check(draw(time, items), still, "\(time) \(rows)")
                XCTAssertNil(stage.draw(time), "\(time) \(rows)")
                check(draw(time + 0.5, nil), still, "\(time) \(rows)")
            }
        }
    }

    func testTilesInViewStayWhenAGridGetsRowsOrAViewAboveThem() throws {
        let still = Dictionary(uniqueKeysWithValues: (10...24).map { ("\($0)", Double(($0 - 10) / 3 * 20)) })
        for (head, items) in [("", [91, 92, 93] + Array(1...30)), ("if count(items) > 30 { Rect().frame(width: 20, height: 40) }; ", Array(1...33))] {
            for asked in [false, true] {
                let (stage, draw) = try scrolled(60, asked: asked, in: head + "LazyGrid(columns: 3, spacing: 0, rowSpacing: 0)")
                check(draw(1, items), still, "\(head) \(asked)")
                XCTAssertNotEqual(stage.find("scroll")?.scrollOffset.y, 60, "\(head) \(asked)")
                XCTAssertNil(stage.draw(1), "\(head) \(asked)")
                check(draw(1.5, nil), still, "\(head) \(asked)")
            }
        }
    }

    func testOnlyTheRowsBelowANewOneSlideWhenTheListAlsoGrowsAboveTheWindow() throws {
        let (_, draw) = try scrolled(100), half = eased(0.5)
        let items = [91, 92] + Array(1...7) + [93] + Array(8...30)
        check(draw(1, items).filter { $0.key != "93" }, ["6": 0, "7": 20, "8": 40, "9": 60, "10": 80])
        check(draw(1.5, nil).filter { $0.key != "93" }, ["6": 0, "7": 20, "8": 40 + 20 * half, "9": 60 + 20 * half, "10": 80 + 20 * half])
        check(draw(2, nil), ["6": 0, "7": 20, "93": 40, "8": 60, "9": 80])
    }

    func testAListAtItsEndSlidesUpForANewRow() throws {
        let half = eased(0.5)
        for (asked, container) in [(false, "List(spacing: 0)"), (true, "List(spacing: 0)"), (false, "VStack(spacing: 0, alignment: .leading)")] {
            let (stage, draw) = try scrolled(anchor: "(anchor: .bottom)", asked: asked, in: container)
            check(draw(1, Array(1...31)), ["26": 0, "27": 20, "28": 40, "29": 60, "30": 80])
            XCTAssertEqual(stage.find("scroll")?.scrollOffset.y, 520)
            XCTAssertNotNil(stage.draw(1.25))
            check(draw(1.5, nil), ["26": -20 * half, "27": 20 - 20 * half, "28": 40 - 20 * half, "29": 60 - 20 * half, "30": 80 - 20 * half, "31": 100 - 20 * half])
            let shown = 20 * (1 - half)
            check(draw(1.5, Array(1...32)), ["26": shown - 20, "27": shown, "28": shown + 20, "29": shown + 40, "30": shown + 60, "31": shown + 80])
            check(draw(2.5, nil), ["28": 0, "29": 20, "30": 40, "31": 60, "32": 80])
            XCTAssertNil(stage.draw(2.5))
        }
    }

    func testTwoRowsBetweenTwoFramesSlideTheListByBoth() throws {
        let (stage, draw) = try scrolled(anchor: "(anchor: .bottom)")
        for last in [31, 32] {
            stage.session.runtime.set("items", numbers(Array(1...last)))
            _ = stage.session.layout(in: stage.size)
        }
        check(draw(1, nil), ["26": 0, "27": 20, "28": 40, "29": 60, "30": 80])
        check(draw(2, nil), ["28": 0, "29": 20, "30": 40, "31": 60, "32": 80])
    }

    func testRowsThatComeInFollowTheOnesThatMoveUp() throws {
        let (_, draw) = try scrolled(100), left = 40 * (1 - eased(0.5))
        check(draw(1, [91, 92] + Array(1...7) + Array(10...30)), ["6": 0, "7": 20, "10": 80])
        check(draw(1.5, nil), ["6": 0, "7": 20, "10": 40 + left, "11": 60 + left, "12": 80 + left].filter { $0.value < 100 })
    }

    func testAViewInAHeldRowMovesOnlyInsideIt() throws {
        let stage = try listStage(1, """
        state items = \(Array(1...30))
        state low = false
        ScrollView { List(spacing: 0) { for item in items key item { ZStack(alignment: .topLeading) { Image("\\(item)").frame(width: 20, height: 20).margin(top: low ? 4 : 0) }.frame(height: 24).fillWidth() } } }.fillWidth().fillHeight().id("scroll")
        """), draw = pictures(stage)
        try XCTUnwrap(stage.find("scroll")).scrollOffset.y = 120
        XCTAssertEqual(draw(0.5, [:])["6"]?.minY, 0)
        for (time, change, y) in [(1.0, ["items": numbers([91, 92] + Array(1...30)), "low": .bool(true)], 0.0), (1.5, [:], 4 * eased(0.5)), (2, [:], 4)] as [(Double, [String: Value], Double)] {
            XCTAssertEqual(try XCTUnwrap(draw(time, change)["6"]).minY, y, accuracy: 0.02, "\(time)")
        }
    }

    func testAListInAHeldRowKeepsItsOwnPlace() throws {
        let stage = try listStage(1, """
        state items = \(Array(1...30))
        state inner = \(Array(1...10))
        ScrollView { List(spacing: 0) { for item in items key item {
            if item == 7 { ScrollView { List(spacing: 0) { for item in inner key item { Image("s\\(item)").frame(width: 20, height: 20) } } }.fillWidth().frame(height: 40).id("inner") } else { Image("\\(item)").frame(width: 20, height: 20) }
        } } }.fillWidth().fillHeight().id("scroll")
        """), draw = pictures(stage)
        try XCTUnwrap(stage.find("scroll")).scrollOffset.y = 100
        _ = draw(0.5, [:])
        try XCTUnwrap(stage.find("inner")).scrollOffset.y = 160
        XCTAssertEqual(draw(0.5, [:])["s9"]?.minY, 20)
        for (time, change) in [(1.0, ["items": numbers([91, 92] + Array(1...30)), "inner": numbers(Array(3...10))]), (1.5, [:]), (2, [:])] as [(Double, [String: Value])] {
            let drawn = draw(time, change)
            XCTAssertEqual(try XCTUnwrap(drawn["s9"]).minY, 20, accuracy: 0.02, "\(time)")
            XCTAssertEqual(try XCTUnwrap(drawn["s10"]).minY, 40, accuracy: 0.02, "\(time)")
        }
    }

    func testAListAtItsEndStaysWhenAPageLandsAboveIt() throws {
        let (stage, draw) = try scrolled(anchor: "(anchor: .bottom)")
        let still = ["26": 0.0, "27": 20, "28": 40, "29": 60, "30": 80]
        check(draw(1, Array(-200...30)), still)
        XCTAssertNil(stage.draw(1))
        for step in 1...9 { check(draw(1 + Double(step) / 10, nil), still) }
    }

    func testAListAtItsEndMakesRoomInTheMiddle() throws {
        let (_, draw) = try scrolled(anchor: "(anchor: .bottom)"), half = eased(0.5)
        check(draw(1, Array(1...28) + [91, 29, 30]).filter { $0.key != "91" }, ["26": 0, "27": 20, "28": 40, "29": 60, "30": 80])
        check(draw(1.5, nil).filter { $0.key != "91" }, ["26": -20 * half, "27": 20 - 20 * half, "28": 40 - 20 * half, "29": 60, "30": 80])
        check(draw(2, nil), ["27": 0, "28": 20, "91": 40, "29": 60, "30": 80])
    }

    func testAListThatLosesItsLastRowSlidesDown() throws {
        let (_, draw) = try scrolled(500), half = eased(0.5)
        check(draw(1, Array(1...29)).filter { $0.key != "25" }, ["26": 0, "27": 20, "28": 40, "29": 60])
        check(draw(1.5, nil), ["25": -20 + 20 * half, "26": 20 * half, "27": 20 + 20 * half, "28": 40 + 20 * half, "29": 60 + 20 * half])
        check(draw(2, nil), ["25": 0, "26": 20, "27": 40, "28": 60, "29": 80])
    }

    func testWhatFollowsAListStaysWithItsRows() throws {
        let (stage, draw) = try scrolled(520, foot: "Image(\"foot\").frame(width: 20, height: 20)")
        let still = ["27": 0.0, "28": 20, "29": 40, "30": 60, "foot": 80]
        check(draw(1, [91, 92] + Array(1...30)), still)
        XCTAssertNil(stage.draw(1))
        check(draw(1.5, nil), still)
    }

    func testScrollingDuringASlideMovesTheRowsAlong() throws {
        let (stage, draw) = try scrolled(anchor: "(anchor: .bottom)")
        _ = draw(1, Array(1...31))
        let scroll = try XCTUnwrap(stage.find("scroll")), left = 20 * (1 - eased(0.5))
        scroll.scrollOffset.y -= 30
        scroll.sticksToBottom = false
        let drawn = draw(1.5, nil)
        XCTAssertEqual(try XCTUnwrap(drawn["30"]), 60 + 30 + left, accuracy: 0.02)
        XCTAssertEqual(try XCTUnwrap(drawn["26"]), -20 + 30 + left, accuracy: 0.02)
        XCTAssertEqual(try XCTUnwrap(draw(2, nil)["26"]), 10, accuracy: 0.02)
    }

    func testAPinnedHeaderStaysDuringTheSlide() throws {
        let (_, draw) = try scrolled(anchor: "(anchor: .bottom)", ".sticky(item == 1)")
        for (time, items) in [(1.0, Array(1...31)), (1.5, nil), (2, nil)] as [(Double, [Int]?)] {
            XCTAssertEqual(try XCTUnwrap(draw(time, items)["1"]), 0, accuracy: 0.02, "\(time)")
        }
    }

    func testViewsOfAHorizontalListSlide() throws {
        let stage = try Stage("""
        meta structuralAnimation = 1
        state items = \(Array(1...30))
        ZStack(alignment: .topLeading) { ScrollView(.horizontal) { List(axis: .horizontal, spacing: 0) { for item in items key item { Image("\\(item)").frame(width: 20, height: 20) } } }.fillWidth().frame(height: 20).id("scroll") }.fillWidth().fillHeight()
        """), draw = pictures(stage)
        _ = draw(0, [:])
        try XCTUnwrap(stage.find("scroll")).scrollOffset.x = 200
        XCTAssertEqual(draw(0.5, [:])["12"]?.minX, 20)
        XCTAssertEqual(draw(1, ["items": numbers([91, 92] + Array(1...30))])["12"]?.minX, 20)
        XCTAssertEqual(try XCTUnwrap(draw(1.5, [:])["12"]).minX, 20 + 40 * eased(0.5), accuracy: 1e-6)
        XCTAssertEqual(draw(2, [:])["12"]?.minX, 60)
    }

    private func shot(_ modifiers: String, _ steps: [String]) throws -> Data {
        try picture("Rect().fill(on ? \"#0000ff\" : \"#ff0000\").frame(width: on ? 80 : 40, height: 40).opacity(on ? 0.5 : 1)\(modifiers)", steps)
    }

    private func picture(_ view: String, _ steps: [String]) throws -> Data {
        let screen = try Screen(document: LoomCompiler.compile("state on = false\n\(view).onTap { on = true }"), title: "", size: CGSize(width: 100, height: 100), state: [:])
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        defer { try? FileManager.default.removeItem(at: file) }
        XCTAssertTrue(try Desktop.run(screen, Options(["animation.loom"] + steps + ["--shot", file.path])))
        return try Data(contentsOf: file)
    }

    func testAPictureShowsTheOldStateUntilTheAnimationStarts() throws {
        let click = ["--click", "50,50"], animation = ".animation(duration: 1, curve: \"linear\", delay: 60)"
        let old = try shot("", []), new = try shot("", click)
        XCTAssertNotEqual(old, new)
        XCTAssertEqual(try shot(animation, click), old)
        XCTAssertEqual(try shot(animation, click + ["--wait", "62"]), new)
    }

    func testAPictureShowsTheMiddleOfAChangedShape() throws {
        let click = ["--click", "50,50"]
        for (view, side) in [
            (##"Path(on ? "M0 0 H100 V90 H0 Z" : "M0 0 H100 V10 H0 Z").contentMode("original").fill("#ff0000")"##, 100),
            (##"Path("M0 50 H100").contentMode("original").border("#ff0000", 8).stroke(end: on ? 1 : 0)"##, 100),
            (##"Svg("""<svg viewBox="0 0 100 100"><g opacity="0.5"><path d="M0 50 H100" stroke="#ff0000" stroke-width="8"/><path d="M50 0 V100" stroke="#ff0000" stroke-width="8"/></g></svg>""").stroke(end: on ? 1 : 0)"##, 100),
            (##"Svg("""<svg viewBox="0 0 100 100"><path d="M0 50 H100" stroke="#ff0000" stroke-width="8"/></svg>""").stroke(end: on ? 1 : 0)"##, 100),
            (##"Rect().fill("#0000ff").border("#ff0000", top: on ? 80 : 10)"##, 100),
            (##"Rect().fill("#0000ff").shadow(color: "#ff0000", radius: on ? 24 : 2, y: 0, opacity: 1)"##, 60),
            (##"Text("Glow").shadow(color: "#ff0000", radius: 2, y: on ? 24 : 2, opacity: 1, path: false)"##, 60),
            (##"Text("Glow").shadowStyle(on ? null : ["color": "#ff0000", "radius": 2, "y": 24, "opacity": 1, "path": false])"##, 60),
            (##"Path("M0 60 L30 0 L60 60 Z").fill("#0000ff").shadow(color: "#ff0000", radius: on ? 24 : 2, y: 0, opacity: 1)"##, 60)
        ] {
            func scene(_ animation: String) -> String { "ZStack { \(view).frame(width: \(side), height: \(side))\(animation) }" }
            let still = scene(""), moving = scene(".animation(duration: 10, curve: \"linear\")")
            let old = try picture(moving, []), middle = try picture(moving, click + ["--wait", "5"]), new = try picture(moving, click + ["--wait", "11"])
            XCTAssertEqual(old, try picture(still, []), view)
            XCTAssertEqual(new, try picture(still, click), view)
            XCTAssertEqual(Set([old, middle, new]).count, 3, view)
        }
    }
}
