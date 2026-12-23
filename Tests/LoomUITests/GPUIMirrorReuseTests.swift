#if DEBUG && os(macOS)
import AppKit
import XCTest
@testable import LoomUI

final class GPUIMirrorReuseTests: XCTestCase {
    private struct Seeded: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return state ^ state >> 29
        }
    }

    private let size = CGSize(width: 200, height: 160)
    private var shown: (mirror: GPUIMirror, sequence: Int, records: [[UInt8]])?

    private func color(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat, _ alpha: CGFloat = 1) -> CGColor {
        CGColor(srgbRed: red, green: green, blue: blue, alpha: alpha)
    }

    private func makeRoot() -> CALayer {
        let root = CALayer()
        root.isGeometryFlipped = true
        root.frame = CGRect(origin: .zero, size: size)
        root.backgroundColor = color(1, 1, 1)
        return root
    }

    @discardableResult
    private func box(_ frame: CGRect, _ fill: CGColor?, in parent: CALayer) -> CALayer {
        let layer = CALayer()
        layer.delegate = LoomActionlessDelegate.shared
        layer.frame = frame
        layer.backgroundColor = fill
        parent.addSublayer(layer)
        return layer
    }

    private func normalized(_ items: [GPUIItem]) -> [GPUIItem] {
        var names: [GPUIResource: UInt64] = [:]
        func name(_ resource: GPUIResource) -> GPUIResource {
            let handle = names[resource] ?? UInt64(names.count + 1)
            names[resource] = handle
            return GPUIResource(handle: handle)
        }
        func snapped(_ rect: CGRect) -> CGRect {
            func near(_ value: CGFloat) -> CGFloat { (value * 1024).rounded() / 1024 }
            return CGRect(x: near(rect.origin.x), y: near(rect.origin.y), width: near(rect.width), height: near(rect.height))
        }
        return items.map { item in
            switch item {
            case var .quad(quad):
                quad.rect = snapped(quad.rect)
                return .quad(quad)
            case var .gradient(gradient):
                gradient.rect = snapped(gradient.rect)
                return .gradient(gradient)
            case let .pushClip(rect, radii): return .pushClip(snapped(rect), radii)
            case var .pushTransform(transform):
                transform.tx = (transform.tx * 1024).rounded() / 1024
                transform.ty = (transform.ty * 1024).rounded() / 1024
                return .pushTransform(transform)
            case var .image(image):
                image.resource = name(image.resource)
                image.rect = snapped(image.rect)
                image.source = snapped(image.source)
                return .image(image)
            case var .path(path):
                path.resource = name(path.resource)
                return .path(path)
            case var .text(run):
                run.resource = name(run.resource)
                run.rect = snapped(run.rect)
                return .text(run)
            default: return item
            }
        }
    }

    private func word(_ bytes: [UInt8], _ index: Int) -> Int { (0 ..< 4).reduce(0) { $0 | Int(bytes[index + $1]) << (8 * $1) } }

    private func records(_ data: Data) -> [[UInt8]] {
        let bytes = [UInt8](data)
        var result: [[UInt8]] = []
        var index = 0
        while index < bytes.count {
            let length = word(bytes, index + 4)
            result.append(Array(bytes[index ..< index + length]))
            index += length
        }
        return result
    }

    private func check(_ mirror: GPUIMirror, _ root: CALayer, _ step: String, line: UInt = #line) {
        CATransaction.flush()
        if shown?.mirror !== mirror {
            shown = nil
            mirror.encodeAgain()
        }
        let frame = mirror.frame(root: root, size: size, scale: 2, time: 1)
        let fresh = GPUIMirror()
        let expected = GPUIRecordingSink()
        let natives = fresh.frame(root: root, size: size, scale: 2, time: 1, sink: expected).natives
        XCTAssertEqual(normalized(mirror.items), normalized(expected.items), step, line: line)
        XCTAssertEqual(frame.natives, natives, step, line: line)
        XCTAssertEqual(mirror.missedChanges, 0, step, line: line)
        let encoder = GPUIDisplayEncoder()
        encoder.begin(sequence: 1, time: 1)
        for item in mirror.items { encoder.draw(item) }
        encoder.end()
        let full = Array(records(encoder.take().reduce(into: Data()) { $0.append($1 as Data) }).dropFirst().dropLast())
        guard !frame.isUnchanged else { return XCTAssertEqual(shown?.records, full, step, line: line) }
        let resources: Set<UInt8> = [13, 14, 15, 16, 17, 18, 19, 20, 22]
        let sent = records(frame.data), known = shown?.records ?? []
        var result: [[UInt8]] = []
        for record in sent.dropFirst().dropLast() where !resources.contains(record[0]) {
            guard record[0] == 32 else {
                result.append(record)
                continue
            }
            XCTAssertEqual(word(record, 8), shown?.sequence, step, line: line)
            let first = word(record, 16), end = first + word(record, 20)
            guard end <= known.count else { return XCTFail("\(step) keeps records that were never sent", line: line) }
            result += known[first ..< end]
        }
        XCTAssertEqual(result, full, step, line: line)
        shown = (mirror, word(sent[0], 16), result)
    }

    private func picture(_ level: CGFloat) throws -> CGImage {
        let context = try XCTUnwrap(CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(color(level, 0, 1 - level))
        context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        return try XCTUnwrap(context.makeImage())
    }

    func testRandomChangesMatchAFreshWalk() throws {
        let images = try (0 ..< 4).map { try picture(CGFloat($0) / 4) }
        for seed in 1 ... 12 {
            var generator = Seeded(state: UInt64(seed) &* 104_729)
            func chance(_ odds: Double) -> Bool { Double.random(in: 0 ..< 1, using: &generator) < odds }
            func number(_ range: ClosedRange<CGFloat>) -> CGFloat { CGFloat.random(in: range, using: &generator).rounded() }
            func pick<T>(_ values: [T]) -> T { values[Int.random(in: 0 ..< values.count, using: &generator)] }
            func frame() -> CGRect { CGRect(x: number(-20 ... 160), y: number(-20 ... 120), width: number(4 ... 90), height: number(4 ... 70)) }
            func tint() -> CGColor { color(number(0 ... 4) / 4, number(0 ... 4) / 4, number(0 ... 4) / 4, chance(0.2) ? 0.5 : 1) }
            let root = makeRoot()
            let mirror = GPUIMirror()
            var layers: [CALayer] = []
            func grow() {
                let parent = layers.isEmpty || chance(0.3) ? root : pick(layers)
                let layer: CALayer
                switch Int.random(in: 0 ..< 6, using: &generator) {
                case 0:
                    let shape = CAShapeLayer()
                    shape.path = CGPath(ellipseIn: CGRect(x: 0, y: 0, width: 20, height: 20), transform: nil)
                    layer = shape
                case 1:
                    let gradient = CAGradientLayer()
                    gradient.colors = [tint(), tint()]
                    layer = gradient
                default: layer = CALayer()
                }
                layer.delegate = LoomActionlessDelegate.shared
                layer.frame = frame()
                if chance(0.6) { layer.backgroundColor = tint() }
                parent.addSublayer(layer)
                layers.append(layer)
            }
            for _ in 0 ..< 24 { grow() }
            check(mirror, root, "seed \(seed) start")
            for step in 0 ..< 80 {
                let layer = pick(layers)
                switch Int.random(in: 0 ..< 24, using: &generator) {
                case 0: layer.position = CGPoint(x: number(0 ... 150), y: number(0 ... 120))
                case 1: layer.bounds.origin = CGPoint(x: number(-10 ... 10), y: number(-10 ... 10))
                case 2: layer.opacity = pick([0, 0.3, 0.5, 1])
                case 3: layer.isHidden.toggle()
                case 4: layer.backgroundColor = chance(0.2) ? nil : tint()
                case 5: layer.contents = chance(0.2) ? nil : pick(images)
                case 6: layer.masksToBounds.toggle()
                case 7: layer.cornerRadius = number(0 ... 12)
                case 8: layer.zPosition = number(-2 ... 2)
                case 9: layer.transform = chance(0.4) ? CATransform3DIdentity : CATransform3DMakeRotation(number(-3 ... 3), 0, 0, 1)
                case 10: layer.borderWidth = number(0 ... 3); layer.borderColor = tint()
                case 11: layer.shadowOpacity = pick([0, 0.5]); layer.shadowPath = CGPath(rect: layer.bounds, transform: nil)
                case 12: layer.setValue(NSNumber(value: Double(number(1 ... 3)) / 2), forKeyPath: "transform.scale")
                case 13:
                    if chance(0.4) { layer.mask = nil } else {
                        let mask = CALayer()
                        mask.frame = CGRect(x: number(0 ... 20), y: number(0 ... 20), width: number(5 ... 60), height: number(5 ... 60))
                        mask.backgroundColor = color(0, 0, 0, chance(0.5) ? 1 : 0.5)
                        layer.mask = mask
                    }
                case 14: layer.mask?.frame = CGRect(x: number(0 ... 20), y: number(0 ... 20), width: number(5 ... 60), height: number(5 ... 60))
                case 15: grow()
                case 16: layer.removeFromSuperlayer()
                case 17:
                    let parent = pick(layers)
                    var above: CALayer? = parent
                    while let next = above, next !== layer { above = next.superlayer }
                    if above == nil { chance(0.5) ? parent.addSublayer(layer) : parent.insertSublayer(layer, at: 0) }
                case 18: layer.superlayer.map { $0.sublayers = $0.sublayers?.reversed() }
                case 19: (layer as? CAShapeLayer)?.path = CGPath(rect: CGRect(x: 0, y: 0, width: number(1 ... 30), height: 9), transform: nil)
                case 20: (layer as? CAShapeLayer)?.fillColor = tint()
                case 21: (layer as? CAGradientLayer)?.colors = [tint(), tint(), tint()]
                case 22: layer.isGeometryFlipped.toggle()
                default: break
                }
                check(mirror, root, "seed \(seed) step \(step)")
            }
        }
    }

    func testChangesDuringAnimationsMatchAFreshWalk() throws {
        let images = try (0 ..< 3).map { try picture(CGFloat($0) / 3) }
        for seed in 1 ... 8 {
            var generator = Seeded(state: UInt64(seed) &* 15_485_863)
            func number(_ range: ClosedRange<Int>) -> CGFloat { CGFloat(Int.random(in: range, using: &generator)) }
            let root = makeRoot()
            root.speed = 0
            root.timeOffset = 100
            func animate(_ layer: CALayer) {
                let paths = ["position.x", "opacity", "cornerRadius", "transform.scale", "bounds.size.width"]
                let path = paths[Int(number(0 ... 4))]
                let animation = CABasicAnimation(keyPath: path)
                animation.fromValue = path == "opacity" || path == "transform.scale" ? 0.5 : 10
                animation.beginTime = 99.7
                animation.duration = 1
                layer.add(animation, forKey: path)
            }
            var layers: [CALayer] = []
            for index in 0 ..< 12 {
                let layer = box(CGRect(x: number(0 ... 120), y: number(0 ... 90), width: number(10 ... 60), height: number(10 ... 50)),
                                color(0, number(0 ... 4) / 4, 1), in: index < 6 ? root : layers[index - 6])
                let shape = CAShapeLayer(), gradient = CAGradientLayer()
                shape.path = CGPath(ellipseIn: CGRect(x: 0, y: 0, width: 12, height: 9), transform: nil)
                gradient.colors = [color(1, 0, 0), color(0, 0, 1)]
                for (drawn, spot) in [(shape, 3), (gradient, 20)] as [(CALayer, Int)] {
                    drawn.delegate = LoomActionlessDelegate.shared
                    drawn.frame = CGRect(x: spot, y: 4, width: 14, height: 14)
                    layer.addSublayer(drawn)
                    if index % 3 == 0 { animate(drawn) }
                }
                if index % 2 == 0 { animate(layer) }
                layers.append(layer)
            }
            let mirror = GPUIMirror()
            check(mirror, root, "seed \(seed) start")
            for step in 0 ..< 60 {
                let layer = layers[Int(number(0 ... 11))]
                if step % 3 != 0 { root.timeOffset += 0.02 }
                switch Int(number(0 ... 12)) {
                case 0: layer.position = CGPoint(x: number(0 ... 150), y: number(0 ... 120))
                case 1: layer.bounds.size = CGSize(width: number(5 ... 60), height: number(5 ... 60))
                case 2: layer.opacity = Float(number(1 ... 4)) / 4
                case 3: layer.cornerRadius = number(0 ... 8)
                case 4: layer.contents = images[Int(number(0 ... 2))]
                case 5: layer.isHidden.toggle()
                case 6: layer.backgroundColor = color(number(0 ... 4) / 4, 0, 0)
                case 7: animate(layer)
                case 8: layer.removeAllAnimations()
                case 9: layer.transform = CATransform3DMakeScale(number(1 ... 3) / 2, 1, 1)
                default: layer.insertSublayer(box(CGRect(x: 2, y: 2, width: 6, height: 6), color(1, 1, 0), in: root), at: 0)
                }
                check(mirror, root, "seed \(seed) step \(step)")
            }
        }
    }

    func testMovingFadingAndScalingLayersKeepTheirContent() throws {
        let icon = try picture(0.5)
        for paths in [["position.y"], ["opacity"], ["transform.scale"], ["opacity", "transform.scale"], ["opacity", "position.y"], ["transform.rotation"]] {
            let root = makeRoot()
            root.speed = 0
            root.timeOffset = 100
            let row = box(CGRect(x: 60, y: 40, width: 80, height: 40), color(0.9, 1, 1), in: root)
            for index in 0 ..< 6 {
                let title = box(CGRect(x: 4 + CGFloat(index) * 12, y: 4, width: 10, height: 9), color(1, 0, 0), in: row)
                title.contents = index % 2 == 0 ? icon : nil
            }
            for path in paths {
                let animation = CABasicAnimation(keyPath: path)
                animation.fromValue = path == "position.y" ? 50 : 0.4
                animation.toValue = path == "position.y" ? 70 : 0.9
                animation.beginTime = 99.9
                animation.duration = 1
                row.add(animation, forKey: path)
            }
            let mirror = GPUIMirror()
            for step in 0 ..< 12 {
                check(mirror, root, "\(paths) step \(step)")
                if step > 1 { XCTAssertLessThan(mirror.statistics.visited, 4, "\(paths) step \(step)") }
                root.timeOffset += 0.05
            }
            row.opacity = 0.7
            check(mirror, root, "\(paths) model")
            root.timeOffset += 2
            check(mirror, root, "\(paths) over")
            row.removeAllAnimations()
            check(mirror, root, "\(paths) removed")
        }
    }

    func testScrollingKeepsVisiblePicturesAndSendsOneTranslation() throws {
        let root = makeRoot()
        let scroll = ScrollLayer()
        scroll.frame = CGRect(x: 10, y: 10, width: 180, height: 140)
        scroll.contentsScale = 2
        scroll.showsIndicator = false
        root.addSublayer(scroll)
        let icon = try picture(0.4)
        for index in 0 ..< 8 {
            box(CGRect(x: 6, y: CGFloat(30 + index * 14), width: 10, height: 10), nil, in: scroll.content).contents = icon
        }
        let mirror = GPUIMirror()
        func move(_ offset: CGFloat) -> [[UInt8]] {
            scroll.apply(offset: CGPoint(x: 0, y: offset), contentSize: CGSize(width: 180, height: 900))
            CATransaction.flush()
            return records(mirror.frame(root: root, size: size, scale: 2, time: 1).data)
        }
        XCTAssertEqual(move(20).filter { $0[0] == 5 }.count, 8)
        let shifted = move(21.5)
        XCTAssertEqual(shifted.filter { $0[0] == 11 }.count, 1)
        XCTAssertTrue(shifted.contains { $0[0] == 32 && word($0, 20) >= 8 })
        XCTAssertFalse(shifted.contains { $0[0] == 5 || $0[0] == 13 })
    }

    func testScrollSnapsTheMiddleSliceAtTheWindowEdge() throws {
        let root = makeRoot()
        let scroll = ScrollLayer()
        scroll.frame = CGRect(x: 0, y: 0, width: 180, height: 140)
        scroll.showsIndicator = false
        scroll.contentsScale = 2
        root.addSublayer(scroll)
        let strip = box(CGRect(x: 4, y: 7.75, width: 50, height: 20), nil, in: scroll.content)
        strip.contents = try picture(0.5)
        strip.contentsScale = 1
        strip.contentsCenter = CGRect(x: 0, y: 0.25, width: 1, height: 0.5)
        let mirror = GPUIMirror()
        func middle(_ offset: CGFloat) -> CGRect? {
            scroll.apply(offset: CGPoint(x: 0, y: offset), contentSize: CGSize(width: 180, height: 900))
            check(mirror, root, "slice at \(offset)")
            var transform = CGAffineTransform.identity
            for item in mirror.items {
                switch item {
                case let .pushTransform(value): transform = value
                case .popTransform: transform = .identity
                case let .image(image) where image.source.height == 0.5: return image.rect.applying(transform)
                default: break
                }
            }
            return nil
        }
        XCTAssertEqual(middle(9.5)?.minY, 0.5)
        XCTAssertEqual(middle(10), CGRect(x: 4, y: -0.5, width: 50, height: 16.5))
        XCTAssertEqual(middle(9.5)?.minY, 0.5)
    }

    func testScrollContentMatchesOrdinaryLayersAcrossClipEdgesAndChanges() {
        let root = makeRoot(), reference = makeRoot()
        let scroll = ScrollLayer()
        scroll.frame = CGRect(x: 10, y: 10, width: 180, height: 140)
        scroll.showsIndicator = false
        root.addSublayer(scroll)
        let viewport = box(scroll.frame, nil, in: reference)
        viewport.masksToBounds = true
        let content = box(.zero, nil, in: viewport)
        content.anchorPoint = .zero
        for layer in [scroll.content, content] {
            layer.bounds = CGRect(x: 0, y: 0, width: 320, height: 10_000_000)
            for y in [12.0, 72, 152, 2064, 300_024, 300_112, 4_194_304.25, 9_000_020] {
                box(CGRect(x: 35, y: CGFloat(y), width: 64, height: 20), color(1, 0, 0), in: layer)
            }
        }
        func rows(_ items: [GPUIItem]) -> [CGRect] {
            var transform = CGAffineTransform.identity
            var rects: [CGRect] = []
            for item in items {
                switch item {
                case let .pushTransform(value): transform = value
                case .popTransform: transform = .identity
                case let .quad(quad) where quad.rect.width == 64:
                    var rect = quad.rect
                    rect.origin.y = CGFloat(Float(rect.origin.y))
                    rects.append(rect.applying(transform))
                default: break
                }
            }
            return rects
        }
        let mirror = GPUIMirror()
        for offset in [0.0, -5, 17.5, 28.25, 30, 2047.5, 2048, 300_000.5, 300_011, 4_194_250, 9_000_000, 0] {
            let position = CGPoint(x: -8.5, y: -offset)
            if offset == 30 {
                scroll.content.sublayers?[1].position.x += 3
                content.sublayers?[1].position.x += 3
            }
            scroll.content.position = position
            content.position = position
            check(mirror, root, "scroll \(offset)")
            let plain = GPUIRecordingSink()
            _ = GPUIMirror().frame(root: reference, size: size, scale: 2, time: 1, sink: plain)
            XCTAssertFalse(rows(plain.items).isEmpty)
            XCTAssertEqual(rows(mirror.items), rows(plain.items))
            if offset == 28.25 || offset < 0 {
                XCTAssertFalse(mirror.items.contains {
                    if case .pushTransform = $0 { return true }
                    return false
                })
            }
        }
    }

    func testScrollingMatchesAFreshWalkAndReusesTheRows() throws {
        let icon = try picture(0.5)
        for seed in 1 ... 8 {
            var generator = Seeded(state: UInt64(seed) &* 7_919)
            func number(_ range: ClosedRange<Int>) -> CGFloat { CGFloat(Int.random(in: range, using: &generator)) }
            let root = makeRoot()
            let viewport = box(CGRect(x: 10, y: 10, width: 180, height: 140), color(1, 1, 1), in: root)
            viewport.masksToBounds = seed % 2 == 0
            viewport.cornerRadius = seed % 4 == 0 ? 12 : 0
            let content = box(CGRect(x: 0, y: 0, width: 180, height: 900), nil, in: viewport)
            var titles: [CALayer] = []
            for index in 0 ..< 36 {
                let row = box(CGRect(x: 0, y: CGFloat(index) * 25, width: 180, height: 25), index % 3 == 0 ? color(0.9, 1, 1) : nil, in: content)
                let avatar = box(CGRect(x: 2, y: 2, width: 20, height: 20), color(0, number(0 ... 4) / 4, 1), in: row)
                avatar.cornerRadius = 10
                avatar.masksToBounds = index % 2 == 0
                box(CGRect(x: 4, y: 4, width: 30, height: 9), color(1, 0, 0), in: avatar).contents = index % 4 == 0 ? icon : nil
                let title = box(CGRect(x: 30, y: 3, width: 60 + number(0 ... 60), height: 12), nil, in: row)
                title.contents = icon
                title.contentsGravity = index % 5 == 0 ? .topLeft : .resize
                titles.append(title)
                let badge = CAShapeLayer()
                badge.delegate = LoomActionlessDelegate.shared
                badge.frame = CGRect(x: 160, y: 5, width: 12, height: 12)
                badge.path = CGPath(ellipseIn: badge.bounds, transform: nil)
                badge.fillColor = color(0, 0.6, 0)
                if index % 5 == 0 { badge.bounds = .zero }
                row.addSublayer(badge)
                if index % 6 == 0 {
                    let stretched = box(CGRect(x: 100, y: 14, width: 41, height: 9), nil, in: row)
                    stretched.contents = icon
                    stretched.contentsCenter = CGRect(x: 0.4, y: 0.4, width: 0.2, height: 0.2)
                }
                if index % 7 == 0 {
                    avatar.shadowOpacity = 0.4
                    avatar.shadowRadius = 2
                }
            }
            let mirror = GPUIMirror()
            check(mirror, root, "seed \(seed) start")
            for step in 0 ..< 60 {
                let distance = step % 5 == 4 ? number(-40 ... 90) / 7 : number(-10 ... 30) / 2
                if step % 2 == 0 { content.position.y -= distance } else { viewport.bounds.origin.y += distance }
                if step % 4 == 0 { titles[Int(number(0 ... 35))].opacity = Float(number(1 ... 4)) / 4 }
                check(mirror, root, "seed \(seed) scroll \(step)")
                if step % 4 != 0, step % 5 != 4 { XCTAssertLessThan(mirror.statistics.visited, 80, "seed \(seed) scroll \(step) by \(distance)") }
            }
        }
    }

    func testAStillTreeIsNotWalkedAndAChangeVisitsOnlyItsPath() {
        let root = makeRoot()
        var leaves: [CALayer] = []
        for column in 0 ..< 10 {
            let group = box(CGRect(x: column * 20, y: 0, width: 20, height: 160), color(0.9, 0.9, 0.9), in: root)
            for row in 0 ..< 40 { leaves.append(box(CGRect(x: 2, y: row * 4, width: 10, height: 3), color(0, 0, 1), in: group)) }
        }
        let mirror = GPUIMirror()
        let first = mirror.frame(root: root, size: size, scale: 2, time: 1)
        XCTAssertFalse(first.isUnchanged)
        XCTAssertEqual(mirror.statistics.visited, 410)
        let still = mirror.frame(root: root, size: size, scale: 2, time: 2)
        XCTAssertTrue(still.isUnchanged)
        XCTAssertFalse(still.animates)
        XCTAssertEqual(mirror.statistics.visited, 0)
        leaves[45].backgroundColor = color(1, 0, 0)
        let changed = mirror.frame(root: root, size: size, scale: 2, time: 3)
        XCTAssertFalse(changed.isUnchanged)
        XCTAssertEqual(mirror.statistics.visited, 50)
        XCTAssertEqual(mirror.statistics.reused, 48)
        XCTAssertEqual(mirror.items.count, 411)
    }

    func testReusedImagesStayRegisteredAndDroppedOnesAreReleased() throws {
        let root = makeRoot()
        let image = box(CGRect(x: 0, y: 0, width: 20, height: 20), nil, in: root)
        image.contents = try picture(1)
        let other = box(CGRect(x: 40, y: 0, width: 20, height: 20), color(1, 0, 0), in: root)
        let mirror = GPUIMirror()
        _ = mirror.frame(root: root, size: size, scale: 2, time: 1)
        for step in 0 ..< 3 {
            other.position.x += 1
            _ = mirror.frame(root: root, size: size, scale: 2, time: Double(step))
        }
        XCTAssertEqual(mirror.resources.imageCount, 1)
        XCTAssertEqual(mirror.resources.uploads, 1)
        image.removeFromSuperlayer()
        var frames = 0
        while mirror.frame(root: root, size: size, scale: 2, time: 9).animates { frames += 1 }
        XCTAssertLessThan(frames, 4)
        XCTAssertEqual(mirror.resources.imageCount, 0)
    }

    func testALateReaderForgetsWhatItMissed() {
        let root = makeRoot()
        let layers = (0 ..< 3).map { box(CGRect(x: $0 * 30, y: 0, width: 20, height: 20), color(0, 0, 1), in: root) }
        let mirror = GPUIMirror()
        _ = mirror.frame(root: root, size: size, scale: 2, time: 1)
        for step in 0 ... GPUIMirrorLog.capacity { layers[step % 2].opacity = step % 3 == 0 ? 0.5 : 1 }
        layers[2].backgroundColor = color(1, 0, 0)
        check(mirror, root, "overflow")
    }

    func testAnimatedLayersAreReadEveryFrameAndTheirSiblingsAreReused() throws {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 8, height: 8, mipmapped: false)
        descriptor.usage = [.renderTarget]
        let renderer = CARenderer(mtlTexture: try XCTUnwrap(device.makeTexture(descriptor: descriptor)))
        let root = makeRoot()
        renderer.layer = root
        defer { renderer.layer = nil }
        let still = box(CGRect(x: 0, y: 0, width: 40, height: 40), color(0, 1, 0), in: root)
        for index in 0 ..< 20 { box(CGRect(x: index, y: 0, width: 5, height: 5), color(0, 0, 1), in: still) }
        let spinner = box(CGRect(x: 60, y: 0, width: 20, height: 20), color(1, 0, 0), in: root)
        let spin = CABasicAnimation(keyPath: "transform.rotation.z")
        spin.toValue = 2 * Double.pi
        spin.duration = 1
        spin.repeatCount = .infinity
        spinner.add(spin, forKey: "spin")
        CATransaction.flush()
        let mirror = GPUIMirror()
        for step in 0 ..< 5 {
            let frame = mirror.frame(root: root, size: size, scale: 2, time: Double(step))
            XCTAssertTrue(frame.animates)
            if step > 0 {
                XCTAssertEqual(mirror.statistics.visited, 2)
                XCTAssertEqual(mirror.statistics.reused, 1)
            }
        }
        spinner.removeAllAnimations()
        CATransaction.flush()
        XCTAssertFalse(mirror.frame(root: root, size: size, scale: 2, time: 9).animates)
        XCTAssertTrue(mirror.frame(root: root, size: size, scale: 2, time: 10).isUnchanged)
    }
}
#endif
