import AppKit
import CoreText
import XCTest
import CLoomMacDisplay
@testable import LoomCompiler
@testable import LoomCore
@_spi(LoomBench) @testable import LoomUI

@dynamicMemberLookup
struct PageText {
    let layer: CALayer
    var media: LoomMorphingText? { LoomMacKeptMedia(layer) as? LoomMorphingText }
    var morph: TextMorph? { media?.morph }
    var box: TextBox? { media?.shown?.side.box }
    var rests: Bool { layer.animation(forKey: "morph.rest") != nil }
    var hasGlyphs: Bool { !rests && (layer.contents != nil || layer.sublayers?.isEmpty == false) }

    init(_ view: LoomView) throws {
        func texts(_ l: CALayer) -> [CALayer] { (LoomMacKeptMedia(l) != nil || LoomMacKeptPaint(l) != nil || l.contents != nil ? [l] : []) + (l.sublayers ?? []).flatMap(texts) }
        layer = try XCTUnwrap(texts(try XCTUnwrap(view.rustPage?.shownContent)).first)
    }

    func endMorph() { media?.end() }
    subscript<T>(dynamicMember path: KeyPath<CALayer, T>) -> T { layer[keyPath: path] }
}

final class TextMorphTests: XCTestCase {
    override func setUp() {
        super.setUp()
        TextLayer.reducesMotion = { false }
    }

    override func tearDown() {
        TextLayer.reducesMotion = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
        LoomHostText.shared.removeAll()
        super.tearDown()
    }

    private func view(_ text: String, width: Int = 220, modifiers: String = ".contentTransition(\"textMorph\")") throws -> LoomView {
        let source = """
        state t = ""
        ZStack(alignment: .topLeading) {
            Text(t).font(size: 13).frame(width: \(width))\(modifiers).id("t")
        }
        """
        return try rendered(source, width: 300, height: 300, state: ["t": .string(text)], encoded: true)
    }

    private func layer(_ view: LoomView) throws -> PageText { try PageText(view) }

    private func pixels(_ layer: CALayer) -> Data? {
        func display(_ l: CALayer) {
            l.displayIfNeeded()
            l.sublayers?.forEach(display)
        }
        display(layer)
        let scale = max(1, layer.contentsScale)
        let w = Int(ceil(layer.bounds.width * scale)) + 8, h = Int(ceil(layer.bounds.height * scale)) + 8
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.translateBy(x: 4, y: CGFloat(h) - 4)
        ctx.scaleBy(x: scale, y: -scale)
        layer.render(in: ctx)
        return ctx.makeImage()?.dataProvider?.data as Data?
    }

    func testAChangedTextMorphsAndCollapsesToTheStaticRender() throws {
        let v = try view("Hello wrold, see you at five")
        let l = try layer(v)
        let before = l.box
        v.runtime.set("t", .string("Hello world, see you at six or a little after that"))
        v.updateNow()
        let morph = try XCTUnwrap(l.morph)
        XCTAssertTrue(morph.container.superlayer === l.layer)
        XCTAssertTrue(l.rests)
        let counts = try XCTUnwrap(v.textMorph(try XCTUnwrap(v.element(id: "t"))))
        XCTAssertEqual(counts.moved, morph.counts.moved)
        XCTAssertEqual(counts.duration, morph.total)
        XCTAssertGreaterThan(counts.moved, 15)
        XCTAssertGreaterThan(counts.inserted, 10)
        XCTAssertGreaterThan(counts.removed, 0)
        XCTAssertFalse(l.box === before)
        l.endMorph()
        XCTAssertNil(l.morph)
        XCTAssertNil(morph.container.superlayer)
        XCTAssertTrue(l.hasGlyphs)
        let fresh = try view("Hello world, see you at six or a little after that")
        let s = try layer(fresh)
        XCTAssertEqual(l.bounds, s.bounds)
        let a = try XCTUnwrap(pixels(l.layer)), b = try XCTUnwrap(pixels(s.layer))
        XCTAssertGreaterThan(a.contains { $0 != 0 } ? 1 : 0, 0)
        XCTAssertEqual(a, b)
    }

    func testTheScreenShowsTheOldTextThenTheLettersOnTheWayThenTheNewText() throws {
        TextLayer.reducesMotion = { false }
        let v = try view("Alpha beta gamma"), l = try layer(v), root = try XCTUnwrap(sequence(first: l.layer, next: \.superlayer).first { $0.bounds.size == v.bounds.size })
        root.isGeometryFlipped = true
        func shown() throws -> Data { try XCTUnwrap(coreAnimationImage(of: root).cgImage?.dataProvider?.data as Data?) }
        func distance(_ a: Data, _ b: Data) -> Int { zip(a, b).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) } }
        let old = try shown()
        v.runtime.set("t", .string("Alpha delta gamma"))
        v.updateNow()
        let first = try shown(), total = try XCTUnwrap(l.morph).total
        RunLoop.main.run(until: Date().addingTimeInterval(total * 0.2))
        let middle = try shown()
        RunLoop.main.run(until: Date().addingTimeInterval(total + 0.2))
        XCTAssertNil(l.morph)
        let new = try shown(), whole = distance(old, new)
        XCTAssertGreaterThan(whole, 0)
        XCTAssertLessThan(distance(first, old) * 3, whole)
        XCTAssertGreaterThan(distance(middle, old) * 20, whole)
        XCTAssertGreaterThan(distance(middle, new) * 20, whole)
    }

    private func travel(_ motion: String = "", around: String = "", stack: String = "", event: String = "move", steps: [Double]) throws -> CGFloat {
        TextLayer.reducesMotion = { false }
        let source = """
        state step = 0
        on move(to) { step = to }
        on slide(to) { withAnimation(0.3) { step = to } }
        ZStack(alignment: .topLeading) {
            Rect().fill("#ffffff").frame(width: 300, height: 5)
            VStack(spacing: 0) {
                Rect().fill("#ffffff").frame(width: 200, height: step > 0 ? 25 : 10)
                \(around.isEmpty ? "" : "ZStack {") Text(step > 1 ? "Alpha delta" : "Alpha beta").frame(width: 200, height: 20)\(motion).contentTransition("textMorph").id("t") \(around.isEmpty ? "" : "}" + around)
            }\(stack)
        }
        """
        let v = LoomView(document: try Document(data: LoomCompiler.compile(source).encoded()), frame: NSRect(x: 0, y: 0, width: 300, height: 300), trust: .app)
        let window = makeWindow(v, deferred: false)
        defer { window.close() }
        v.updateNow()
        for step in steps {
            CATransaction.flush()
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            XCTAssertTrue(v.handle(event, [.double(step)]))
            v.updateNow()
        }
        func layers(_ layer: CALayer) -> [CALayer] { [layer] + (layer.sublayers ?? []).flatMap(layers) }
        let morph = try XCTUnwrap(layer(v).morph)
        return layers(morph.container).compactMap { l in
            (l.animation(forKey: "morph.position") as? CABasicAnimation).flatMap { ($0.fromValue as? NSValue)?.pointValue }.map { abs($0.y - l.position.y) }
        }.max() ?? 0
    }

    func testLettersStartWhereTheTextIsOnTheScreen() throws {
        XCTAssertEqual(try travel(steps: [2]), 15, accuracy: 3)
        XCTAssertLessThan(try travel(steps: [1, 2]), 3)
        XCTAssertEqual(try travel(stack: ".animation(0.3)", steps: [2]), 15, accuracy: 3)
    }

    func testLettersDoNotRepeatTheSlideOfTheirText() throws {
        XCTAssertLessThan(try travel(".animation(duration: 0.3)", steps: [2]), 3)
        XCTAssertLessThan(try travel(".animation(0.3)", steps: [2]), 3)
        XCTAssertLessThan(try travel(around: ".animation(0.3)", steps: [2]), 3)
        XCTAssertLessThan(try travel(event: "slide", steps: [2]), 3)
    }

    func testATextMorphsAfterAChangeWithoutATransition() throws {
        TextLayer.reducesMotion = { false }
        let source = """
        state t = "Alpha"
        state quick = true
        ZStack { Text(t).frame(width: 200).contentTransition(quick ? "" : "textMorph").id("t") }
        """
        let v = try rendered(source, width: 300, height: 300, encoded: true), l = try layer(v)
        v.runtime.set("t", .string("Alpha beta"))
        v.updateNow()
        XCTAssertNil(l.morph)
        XCTAssertNil(l.layer.animation(forKey: kCATransition))
        v.runtime.set("quick", .bool(false))
        v.runtime.set("t", .string("Alpha delta"))
        v.updateNow()
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(l.morph).counts.moved, 8)
    }

    func testAnEmptyTextFadesIntoTheNextOne() throws {
        TextLayer.reducesMotion = { false }
        let v = try view("Alpha")
        v.runtime.set("t", .string(""))
        v.updateNow()
        XCTAssertEqual(try layer(v).layer.bounds.height, 0)
        try layer(v).layer.removeAnimation(forKey: kCATransition)
        v.runtime.set("t", .string("Beta"))
        v.updateNow()
        XCTAssertNotNil(try layer(v).layer.animation(forKey: kCATransition))
    }

    func testColoursWithTheSameHashStillDiffer() throws {
        func style(_ color: String) throws -> Int64 {
            let view = try rendered("Text { Span(\"a\").color(\"\(color)\") }.contentTransition(\"textMorph\").id(\"t\")", width: 40, height: 40, encoded: true)
            let box = try XCTUnwrap(layer(view).box)
            let atlas = LoomGlyphAtlas.make(box: box, color: .black, bounds: CGRect(origin: .zero, size: box.size), scale: 2, inset: Insets(), align: .start, space: LoomRasterSpace.sRGB, limit: 4)
            return try XCTUnwrap(atlas?.glyphs.first).style
        }
        for (one, other) in [("#000000", "#feb24c"), ("#ffffff", "#a36935"), ("#2481cc", "#e81594")] {
            XCTAssertNotEqual(try style(one), try style(other), other)
            XCTAssertEqual(try style(one), try style(one), one)
        }
    }

    func testAMorphOutlivesNothing() throws {
        let v = try view("One")
        let l = try layer(v)
        weak var gone: TextMorph?
        autoreleasepool {
            v.runtime.set("t", .string("Two"))
            v.updateNow()
            gone = l.morph
            XCTAssertNotNil(gone)
            l.endMorph()
        }
        XCTAssertNil(l.morph)
        XCTAssertNil(gone)
        XCTAssertTrue(l.sublayers?.contains { $0 is LetterLayer } != true)
    }

    func testAMorphEndsByItself() throws {
        let v = try view("Alpha beta")
        let l = try layer(v)
        v.runtime.set("t", .string("Alpha gamma"))
        v.updateNow()
        XCTAssertNil(try XCTUnwrap(l.morph?.container.animation(forKey: "morph.clock")).delegate)
        let deadline = Date().addingTimeInterval(5)
        while l.morph != nil && Date() < deadline {
            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01))
        }
        XCTAssertNil(l.morph)
        XCTAssertTrue(l.hasGlyphs)
    }

    func testAMorphNeedsNoCommitOfItsOwn() throws {
        TextLayer.reducesMotion = { false }
        let v = try view("Alpha beta")
        let window = makeWindow(v, deferred: true)
        defer { window.close() }
        var morphs = 0
        XCTAssertEqual(FrameCommitTests.commitsBetweenFrames(of: v, frames: 160) { frame in
            if frame % 80 == 0 { v.runtime.set("t", .string(frame == 0 ? "Alpha gamma" : "Alpha beta")) }
            if frame % 80 == 1, (try? self.layer(v))?.morph != nil { morphs += 1 }
        }, 0)
        XCTAssertGreaterThan(morphs, 0)
        XCTAssertNil(try layer(v).morph)
    }

    func testAMorphEndsInsideTheNextFrameWhileFramesRun() throws {
        TextLayer.reducesMotion = { false }
        let v = try view("Alpha beta")
        let window = makeWindow(v, deferred: true)
        defer { window.close() }
        window.orderFrontRegardless()
        let l = try layer(v)
        LoomFrameCommit.beginFrames()
        defer { LoomFrameCommit.endFrames() }
        v.runtime.set("t", .string("Alpha gamma"))
        v.updateNow()
        CATransaction.flush()
        RunLoop.current.run(until: Date().addingTimeInterval(try XCTUnwrap(l.morph).total + 0.2))
        XCTAssertNotNil(l.morph, "the morph ended outside a frame")
        LoomFrameCommit.frame(bracket: true) {}
        XCTAssertNil(l.morph)
    }

    func testAReplayedMorphEndsOnTheSceneClock() throws {
        TextLayer.reducesMotion = { false }
        SnapshotReplay.begin(7)
        defer { SnapshotReplay.end() }
        let v = try view("18 selected")
        v.runtime.set("t", .string("19 selected"))
        v.updateNow()
        let l = try layer(v)
        let total = try XCTUnwrap(l.morph).total
        RunLoop.main.run(until: Date().addingTimeInterval(total + 0.4))
        XCTAssertNotNil(l.morph)
        SnapshotReplay.advance(total + 0.01)
        XCTAssertNil(l.morph)
    }

    func testUnchangedTextAndOtherTransitionsDoNotMorph() throws {
        let v = try view("Same text")
        let l = try layer(v)
        v.runtime.set("t", .string("Same text"))
        v.updateNow()
        XCTAssertNil(l.morph)
        let push = try view("First", modifiers: ".contentTransition(\"push\")")
        let p = try layer(push)
        push.runtime.set("t", .string("Second"))
        push.updateNow()
        XCTAssertNil(p.morph)
        XCTAssertNotNil(p.layer.animation(forKey: kCATransition))
    }

    func testStreamKeepsTheLeadingWordsAndMasksTheOutgoingSuffix() throws {
        TextLayer.reducesMotion = { false }
        let v = try view("Installing dependencies", modifiers: ".contentTransition(\"stream\")")
        let l = try layer(v)
        XCTAssertNil(l.mask)
        v.runtime.set("t", .string("Installing the agent"))
        v.updateNow()
        let cover = try XCTUnwrap(l.mask)
        let solid = try XCTUnwrap(cover.sublayers?.first)
        let grow = try XCTUnwrap(solid.animation(forKey: "loom.stream.grow") as? CABasicAnimation)
        let suffix = try XCTUnwrap(l.superlayer?.sublayers?.first { $0.name == "loom.stream.outgoing" })
        let start = try XCTUnwrap(grow.fromValue as? CGFloat)
        XCTAssertGreaterThan(start, 0)
        XCTAssertEqual(try XCTUnwrap(suffix.mask).frame.minX, cover.frame.minX + start, accuracy: 0.5)
        XCTAssertNil(l.layer.animation(forKey: kCATransition))
        XCTAssertEqual(suffix.animation(forKey: "loom.stream.leave")?.duration, 0.12)
        XCTAssertNotNil(cover.sublayers?.last?.animation(forKey: "loom.stream.show"))

        v.runtime.set("t", .string("Installing plugins"))
        v.updateNow()
        XCTAssertNil(suffix.superlayer)
        XCTAssertFalse(l.mask === cover)
        XCTAssertNil(l.mask?.sublayers?.last?.animation(forKey: "loom.stream.show"))
        let deadline = Date().addingTimeInterval(2)
        while l.mask != nil && Date() < deadline {
            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01))
        }
        XCTAssertNil(l.mask)
        XCTAssertTrue(l.hasGlyphs)
    }

    func testNumericPushFollowsTheIntegerDirectionAcrossLocalizedDigits() throws {
        TextLayer.reducesMotion = { false }
        let v = try view("٩", modifiers: ".contentTransition(\"pushNumeric\")")
        let label = try layer(v)
        XCTAssertNil(label.layer.animation(forKey: kCATransition))

        for (value, direction) in [("١٠", CATransitionSubtype.fromTop), ("٨", .fromBottom)] {
            v.runtime.set("t", .string(value))
            v.updateNow()
            let push = try XCTUnwrap(label.layer.animation(forKey: kCATransition) as? CATransition)
            XCTAssertEqual(push.type, .push)
            XCTAssertEqual(push.subtype, direction)
            XCTAssertEqual(push.duration, 0.2)
        }

        label.layer.removeAnimation(forKey: kCATransition)
        TextLayer.reducesMotion = { true }
        v.runtime.set("t", .string("١٢"))
        v.updateNow()
        XCTAssertNil(label.layer.animation(forKey: kCATransition))
    }

    func testStreamFadesNumericUpdatesAndRespectsReduceMotion() throws {
        TextLayer.reducesMotion = { false }
        let v = try view("Downloading 42 MB, 1:03 left", modifiers: ".contentTransition(\"stream\")")
        let l = try layer(v)
        v.runtime.set("t", .string("Downloading 43 MB, 1:02 left"))
        v.updateNow()
        let tick = try XCTUnwrap(l.layer.animation(forKey: kCATransition) as? CATransition)
        XCTAssertEqual(tick.duration, 0.14)
        XCTAssertEqual(tick.type, .fade)
        XCTAssertNil(l.mask)
        XCTAssertFalse(l.superlayer?.sublayers?.contains { $0.name == "loom.stream.outgoing" } ?? true)
        XCTAssertTrue(LoomStreamedText.isNumericUpdate("بقي ١٢:٣٤", "بقي ١٢:٣٥"))
        XCTAssertTrue(LoomStreamedText.isNumericUpdate("بقي ۱۲:۳۴", "بقي ۱۲:۳۵"))
        XCTAssertFalse(LoomStreamedText.isNumericUpdate("Downloading 42 MB", "Installing 42 MB"))
        XCTAssertFalse(LoomStreamedText.isNumericUpdate("Saved.", "Saved:"))
        XCTAssertFalse(LoomStreamedText.isNumericUpdate("Wait...", "Wait."))
        XCTAssertTrue(LoomStreamedText.isNumericUpdate("Total: 9.5.", "Total: 1,204."))

        TextLayer.reducesMotion = { true }
        v.runtime.set("t", .string("Unpacking"))
        v.updateNow()
        XCTAssertNil(l.layer.animation(forKey: kCATransition))
        XCTAssertNil(l.mask)
        XCTAssertEqual(l.box?.string as String?, "Unpacking")
    }

    func testALongTextMorphsLineByLineAndCollapsesToTheStaticRender() throws {
        let paragraph = "Длинное сообщение на русском языке, которое переводится целиком и занимает много строк в пузыре. "
        let long = String(repeating: paragraph, count: 8)
        let english = String(repeating: "A long message in Russian that is translated as a whole and takes many lines in the bubble. ", count: 8)
        let v = try view(long, width: 290)
        let l = try layer(v)
        v.runtime.set("t", .string(english))
        v.updateNow()
        XCTAssertNil(l.layer.animation(forKey: kCATransition))
        let counts = try XCTUnwrap(l.morph).counts
        XCTAssertEqual(counts.moved, 0)
        XCTAssertGreaterThan(counts.lines, 10)
        XCTAssertGreaterThan(counts.removed, 10)
        XCTAssertGreaterThan(counts.inserted, 10)
        XCTAssertLessThan(try XCTUnwrap(l.morph).total, 0.75)
        l.endMorph()
        XCTAssertNil(l.morph)
        let fresh = try view(english, width: 290)
        let a = try XCTUnwrap(pixels(l.layer)), b = try XCTUnwrap(pixels(try layer(fresh).layer))
        XCTAssertEqual(a, b)
    }

    func testReducedMotionFadesInstead() throws {
        TextLayer.reducesMotion = { true }
        let r = try view("Online")
        let rl = try layer(r)
        r.runtime.set("t", .string("Typing"))
        r.updateNow()
        XCTAssertNil(rl.morph)
        XCTAssertNotNil(rl.layer.animation(forKey: kCATransition))
    }

    func testANewTextDuringAMorphRestartsFromTheLastTarget() throws {
        let v = try view("Version one")
        let l = try layer(v)
        v.runtime.set("t", .string("Version two"))
        v.updateNow()
        let first = try XCTUnwrap(l.morph)
        v.runtime.set("t", .string("Version three"))
        v.updateNow()
        let second = try XCTUnwrap(l.morph)
        XCTAssertFalse(first === second)
        XCTAssertTrue(first.ended)
        XCTAssertNil(first.container.superlayer)
    }

    private func shows(_ image: CGImage, in layer: CALayer) -> Bool {
        layer.contents.map { CFEqual($0 as CFTypeRef, image) } == true || layer.sublayers?.contains { shows(image, in: $0) } == true
    }

    func testANewTextDuringAMorphReusesTheDrawnLettersOnlyWhileTheyMatch() throws {
        let v = try view("Version one")
        let l = try layer(v)
        v.runtime.set("t", .string("Version two"))
        v.updateNow()
        let drawn = try XCTUnwrap(l.morph?.drawn)
        v.runtime.set("t", .string("Version three"))
        v.updateNow()
        let next = try XCTUnwrap(l.morph)
        XCTAssertTrue(shows(drawn.atlas.image, in: next.container))
        let side = drawn.side
        XCTAssertTrue(drawn.matches(side, scale: drawn.scale, space: drawn.space))
        XCTAssertFalse(drawn.matches(side, scale: drawn.scale + 1, space: drawn.space))
        let tinted = TextMorph.Side(box: side.box, color: CGColor(red: 1, green: 0, blue: 0, alpha: 1), bounds: side.bounds, inset: side.inset, align: side.align)
        XCTAssertFalse(drawn.matches(tinted, scale: drawn.scale, space: drawn.space))
        let resized = TextMorph.Side(box: side.box, color: side.color, bounds: side.bounds.insetBy(dx: 1, dy: 0), inset: side.inset, align: side.align)
        XCTAssertFalse(drawn.matches(resized, scale: drawn.scale, space: drawn.space))
        side.box.inkVersion += 1
        XCTAssertFalse(drawn.matches(side, scale: drawn.scale, space: drawn.space))
    }

    private func hostLayout(_ text: String, width: CGFloat = 200) throws -> LoomHostTextLayout {
        let font = NSFont.systemFont(ofSize: 13)
        let string = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: NSColor(srgbRed: 0.1, green: 0.2, blue: 0.3, alpha: 1)])
        let typesetter = CTTypesetterCreateWithAttributedString(string)
        let lineHeight = floor(CTFontGetAscent(font) + CTFontGetDescent(font))
        var lines: [CTLine] = []
        var origins: [CGPoint] = []
        var start = 0
        var maxWidth: CGFloat = 0
        while start < string.length {
            let count = CTTypesetterSuggestLineBreak(typesetter, start, Double(width))
            let line = CTTypesetterCreateLine(typesetter, CFRange(location: start, length: count))
            origins.append(CGPoint(x: 0, y: CGFloat(lines.count + 1) * lineHeight - 3))
            maxWidth = max(maxWidth, ceil(CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))))
            lines.append(line)
            start += count
        }
        return try XCTUnwrap(LoomHostTextLayout(lines: lines, origins: origins, size: CGSize(width: maxWidth, height: CGFloat(lines.count) * lineHeight),
                                                lineHeight: lineHeight, string: string, paletteIdentity: LoomTheme.light.identity, supported: true))
    }

    func testHostLaidOutBubbleTextMorphsAcrossLines() throws {
        let original = "Привет! Как дела? Увидимся завтра в кафе на углу"
        let translated = "Hi! How are you? See you tomorrow at the cafe on the corner"
        LoomHostText.shared.register("chat/m1.v1", try hostLayout(original))
        LoomHostText.shared.register("chat/m1.v2", try hostLayout(translated))
        let source = """
        state s = []
        ZStack(alignment: .topLeading) {
            Text(spans: s).offset(x: 10, y: 6).contentTransition("textMorph").id("t")
        }
        """
        let v = LoomView(document: try Document(data: LoomCompiler.compile(source).encoded()), initialState: ["s": .list([.record(["text": .string(original), "host": .string("chat/m1.v1")])])],
                         frame: NSRect(x: 0, y: 0, width: 300, height: 300), trust: .app)
        v.updateNow()
        let l = try layer(v)
        XCTAssertNotNil(l.box?.key.host)
        v.runtime.set("s", .list([.record(["text": .string(translated), "host": .string("chat/m1.v2")])]))
        v.updateNow()
        let counts = try XCTUnwrap(l.morph).counts
        XCTAssertGreaterThan(counts.inserted, 30)
        XCTAssertGreaterThan(counts.removed, 30)
        XCTAssertLessThan(counts.moved, 6)
        l.endMorph()
        XCTAssertNil(l.morph)
        XCTAssertTrue(l.hasGlyphs)
    }

    private func morphSublayerCount(_ morph: TextMorph) -> Int {
        (morph.container.sublayers ?? []).reduce(0) { $0 + ($1.sublayers?.count ?? 0) }
    }

    func testOneLetterEditInMiddleOfLongTextMorphsOnlyEditedToken() throws {
        let sentence = "The quick brown fox jumps over the lazy dog and runs through the forest every single morning. "
        let original = String(repeating: sentence, count: 32)
        XCTAssertGreaterThan(original.count, 3000)
        let targetRange = try XCTUnwrap(original.range(of: "forest", range: original.index(original.startIndex, offsetBy: 1450)..<original.endIndex))
        let edited = original.replacingCharacters(in: targetRange, with: "forast")

        let v = try view(original, width: 320)
        let l = try layer(v)
        v.runtime.set("t", .string(edited))
        v.updateNow()

        let morph = try XCTUnwrap(l.morph)
        let counts = try XCTUnwrap(l.morph).counts
        XCTAssertEqual(counts.removed, 1)
        XCTAssertEqual(counts.inserted, 1)
        XCTAssertGreaterThan(counts.moved, 0)
        XCTAssertLessThanOrEqual(counts.moved, 12)
        XCTAssertGreaterThan(counts.lines, 40)
        XCTAssertLessThan(morphSublayerCount(morph), 25)

        l.endMorph()
        XCTAssertNil(l.morph)
        let fresh = try view(edited, width: 320)
        XCTAssertEqual(try XCTUnwrap(pixels(l.layer)), try XCTUnwrap(pixels(try layer(fresh).layer)))
    }

    func testOneLetterEditNearStartAndEndOfLongTextMorphsOnlyEditedToken() throws {
        let sentence = "The quick brown fox jumps over the lazy dog and runs through the forest every single morning. "
        let original = String(repeating: sentence, count: 32)

        let startRange = try XCTUnwrap(original.range(of: "quick"))
        let startEdited = original.replacingCharacters(in: startRange, with: "quack")
        let vStart = try view(original, width: 320)
        let lStart = try layer(vStart)
        vStart.runtime.set("t", .string(startEdited))
        vStart.updateNow()
        let startMorph = try XCTUnwrap(lStart.morph)
        let startCounts = try XCTUnwrap(lStart.morph).counts
        XCTAssertEqual(startCounts.removed, 1)
        XCTAssertEqual(startCounts.inserted, 1)
        XCTAssertGreaterThan(startCounts.moved, 0)
        XCTAssertLessThanOrEqual(startCounts.moved, 20)
        XCTAssertLessThan(morphSublayerCount(startMorph), 30)
        lStart.endMorph()
        XCTAssertEqual(try XCTUnwrap(pixels(lStart.layer)), try XCTUnwrap(pixels(try layer(try view(startEdited, width: 320)).layer)))

        let reflowEdited = original.replacingCharacters(in: startRange, with: "quicks")
        let vReflow = try view(original, width: 290)
        let lReflow = try layer(vReflow)
        vReflow.runtime.set("t", .string(reflowEdited))
        vReflow.updateNow()
        let reflowMorph = try XCTUnwrap(lReflow.morph)
        let reflowCounts = try XCTUnwrap(lReflow.morph).counts
        XCTAssertEqual(reflowCounts.removed, 0)
        XCTAssertEqual(reflowCounts.inserted, 1)
        XCTAssertGreaterThan(reflowCounts.moved, 0)
        XCTAssertLessThan(morphSublayerCount(reflowMorph), TextMorph.maxGlyphs + 20)
        lReflow.endMorph()
        XCTAssertEqual(try XCTUnwrap(pixels(lReflow.layer)), try XCTUnwrap(pixels(try layer(try view(reflowEdited, width: 290)).layer)))

        let endRange = try XCTUnwrap(original.range(of: "morning", options: .backwards))
        let endEdited = original.replacingCharacters(in: endRange, with: "marning")
        let vEnd = try view(original, width: 320)
        let lEnd = try layer(vEnd)
        vEnd.runtime.set("t", .string(endEdited))
        vEnd.updateNow()
        let endMorph = try XCTUnwrap(lEnd.morph)
        let endCounts = try XCTUnwrap(lEnd.morph).counts
        XCTAssertEqual(endCounts.removed, 1)
        XCTAssertEqual(endCounts.inserted, 1)
        XCTAssertGreaterThan(endCounts.moved, 0)
        XCTAssertLessThanOrEqual(endCounts.moved, 12)
        XCTAssertLessThan(morphSublayerCount(endMorph), 25)
        lEnd.endMorph()
        XCTAssertEqual(try XCTUnwrap(pixels(lEnd.layer)), try XCTUnwrap(pixels(try layer(try view(endEdited, width: 320)).layer)))
    }

    func testWholeTextRewriteOfLongTextStillMorphsFully() throws {
        let original = String(repeating: "The quick brown fox jumps over the lazy dog and runs through the forest every single morning. ", count: 32)
        let rewritten = String(repeating: "A fast silver wolf leaps across the sleepy bear and darts beneath the valley each quiet night. ", count: 32)
        let v = try view(original, width: 320)
        let l = try layer(v)
        v.runtime.set("t", .string(rewritten))
        v.updateNow()

        let counts = try XCTUnwrap(l.morph).counts
        XCTAssertEqual(counts.moved, 0)
        XCTAssertGreaterThan(counts.lines, 40)
        XCTAssertGreaterThan(counts.removed, 40)
        XCTAssertGreaterThan(counts.inserted, 40)
        l.endMorph()
        XCTAssertNil(l.morph)
        XCTAssertEqual(try XCTUnwrap(pixels(l.layer)), try XCTUnwrap(pixels(try layer(try view(rewritten, width: 320)).layer)))
    }

    func testOneLetterEditInLongHostedBubbleTextMorphsOnlyEditedToken() throws {
        let sentence = "The quick brown fox jumps over the lazy dog and runs through the forest every single morning. "
        let original = String(repeating: sentence, count: 32)
        let targetRange = try XCTUnwrap(original.range(of: "forest", range: original.index(original.startIndex, offsetBy: 1450)..<original.endIndex))
        let edited = original.replacingCharacters(in: targetRange, with: "forast")
        LoomHostText.shared.register("chat/long.v1", try hostLayout(original, width: 320))
        LoomHostText.shared.register("chat/long.v2", try hostLayout(edited, width: 320))
        let source = """
        state s = []
        ZStack(alignment: .topLeading) {
            Text(spans: s).offset(x: 10, y: 6).contentTransition("textMorph").id("t")
        }
        """
        let v = LoomView(document: try Document(data: LoomCompiler.compile(source).encoded()),
                         initialState: ["s": .list([.record(["text": .string(original), "host": .string("chat/long.v1")])])],
                         frame: NSRect(x: 0, y: 0, width: 400, height: 1400), trust: .app)
        v.updateNow()
        let l = try layer(v)
        v.runtime.set("s", .list([.record(["text": .string(edited), "host": .string("chat/long.v2")])]))
        v.updateNow()
        let counts = try XCTUnwrap(l.morph).counts
        XCTAssertEqual(counts.removed, 1)
        XCTAssertEqual(counts.inserted, 1)
        XCTAssertGreaterThan(counts.moved, 0)
        XCTAssertLessThanOrEqual(counts.moved, 12)
        l.endMorph()
        XCTAssertNil(l.morph)
        XCTAssertTrue(l.hasGlyphs)
    }

    func testPureInsertionAndDeletionInLongTextMorphOnlyChangedWord() throws {
        let paragraph = "The quick brown fox jumps over the lazy dog and runs through the forest every single morning.\n"
        let original = String(repeating: paragraph, count: 32)
        let midRange = try XCTUnwrap(original.range(of: "the forest", range: original.index(original.startIndex, offsetBy: 1450)..<original.endIndex))
        let insertedText = original.replacingCharacters(in: midRange, with: "the deep forest")

        let vIns = try view(original, width: 320)
        let lIns = try layer(vIns)
        vIns.runtime.set("t", .string(insertedText))
        vIns.updateNow()
        let insCounts = try XCTUnwrap(lIns.morph).counts
        XCTAssertEqual(insCounts.removed, 0)
        XCTAssertEqual(insCounts.inserted, 4)
        lIns.endMorph()

        let vDel = try view(insertedText, width: 320)
        let lDel = try layer(vDel)
        vDel.runtime.set("t", .string(original))
        vDel.updateNow()
        let delCounts = try XCTUnwrap(lDel.morph).counts
        XCTAssertEqual(delCounts.removed, 4)
        XCTAssertEqual(delCounts.inserted, 0)
        lDel.endMorph()
    }

    func testOneLetterEditInUnderlinedLongTextKeepsUnchangedLinesStatic() throws {
        let sentence = "The quick brown fox jumps over the lazy dog and runs through the forest every single morning. "
        let original = String(repeating: sentence, count: 32)
        let targetRange = try XCTUnwrap(original.range(of: "forest", range: original.index(original.startIndex, offsetBy: 1450)..<original.endIndex))
        let edited = original.replacingCharacters(in: targetRange, with: "forast")

        let v = try view(original, width: 320, modifiers: ".underline().contentTransition(\"textMorph\")")
        let l = try layer(v)
        v.runtime.set("t", .string(edited))
        v.updateNow()

        let counts = try XCTUnwrap(l.morph).counts
        XCTAssertEqual(counts.removed, 1)
        XCTAssertEqual(counts.inserted, 1)
        XCTAssertGreaterThan(counts.lines, 40)
        l.endMorph()
        XCTAssertNil(l.morph)
        XCTAssertEqual(try XCTUnwrap(pixels(l.layer)), try XCTUnwrap(pixels(try layer(try view(edited, width: 320, modifiers: ".underline().contentTransition(\"textMorph\")")).layer)))
    }
}
