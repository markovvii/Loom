import AppKit
import CLoomMacDisplay
import CLoomBridge
import LoomApp; import LoomBridge
import LoomCore
import LoomCoreAnimation

extension ImageLayer {
    static func checkboxPaint(_ style: borrowing Style, _ font: FontSpec, _ foreground: ColorRef?, _ size: CGSize, _ theme: LoomTheme, _ scale: CGFloat) -> Any {
        let base = checkboxImage(style.image, style, font, foreground, size: size, theme: theme, scale: scale)
        let mark = checkboxImage(style.leafImage.checkmark, style, font, foreground, size: size, theme: theme, scale: base.1)
        return LoomMacPaintPair(base.0, base.1, mark.0, mark.1)
    }
}

extension LoomSlotTrack {
    static let trackKeys = ["transform", "position", "bounds", "path", "opacity"].map(trackKey)
    private static func trackKey(_ path: String) -> String { path == "opacity" ? LoomNativeFollow.keyPrefix + "slot.opacity" : "loom.slot." + path }

    private func drawnStart(_ place: CALayer?, near time: Double) -> Double? {
        var found: Double?, next = place
        while let layer = next {
            for case let play as CAKeyframeAnimation in (layer.animationKeys() ?? []).compactMap(layer.animation) {
                let start = layer.convertTime(play.beginTime, to: nil)
                if abs(start - time) < abs((found ?? time + 0.1) - time) { found = start }
            }
            next = layer.superlayer
        }
        return found
    }

    func play(on layer: CALayer, mask: CALayer?, anchor: CGPoint, isFlipped: Bool, flips: Bool, height: CGFloat, place: CALayer?, frameTime: Double, stepped: Double) {
        let (host, name) = [6: (layer, "transform"), 7: (mask, "position"), 9: (layer, "opacity")][kind] ?? (mask, "path")
        if host?.animation(forKey: Self.trackKey(name)) != nil { return }
        var played: [(CALayer?, String, [Any])] = []
        switch kind {
        case 9:
            played = [(layer, "opacity", values.map { NSNumber(value: $0[0]) })]
        case 6:
            played = [(layer, "transform", values.map { LoomTransform3D(loom: .list($0.map(Value.double))) ?? .identity }.map { NSValue(caTransform3D: .init($0.hostedViewPose(anchor: anchor, isFlipped: isFlipped))) })]
        case 7:
            let rects = values.map { CGRect(x: $0[0], y: flips ? height - $0[1] - $0[3] : $0[1], width: $0[2], height: $0[3]) }
            played = [(mask, "position", rects.map { NSValue(point: CGPoint(x: $0.midX, y: $0.midY)) }), (mask, "bounds", rects.map { NSValue(rect: $0) })]
            mask?.masksToBounds = true
        default:
            played = [(mask, "path", values.map { values in
                let path = CGMutablePath()
                path.addLines(between: stride(from: 0, to: values.count, by: 2).map { CGPoint(x: values[$0], y: flips ? height - values[$0 + 1] : values[$0 + 1]) })
                path.closeSubpath()
                return path
            })]
        }
        let (began, media) = (CACurrentMediaTime() + span[0] - (span[4] == 0 ? frameTime : Date().timeIntervalSince1970), span[4])
        let start = media > 0 ? media : media < 0 ? began : drawnStart(place, near: began) ?? (span[0] >= stepped ? 0 : began)
        for case let (target?, path, samples) in played {
            let animation = CAKeyframeAnimation(path, values: samples, times: times.map(NSNumber.init(value:)), seconds: span[1])
            animation.autoreverses = span[2] != 0
            animation.repeatCount = Float(span[3])
            animation.isRemovedOnCompletion = target === layer
            animation.fillMode = target === layer ? .backwards : .both
            animation.beginTime = start == 0 ? 0 : layer.convertTime(start, from: nil)
            target.add(animation, forKey: Self.trackKey(path))
        }
    }
}

struct LoomSpokenRights {
    var press: UInt8 = 0, adjust = false, menu = false, focus = false, reveal = false, unclipped = false, link = false
    var selected: Bool? = false
}

struct LoomSpokenSegment {
    var title = "", frame = CGRect.zero, present = false, hit = false, selected = false, press = false, menu = false
}

struct LoomSpokenItem {
    let page: UInt64, identity: UInt64, revision: UInt64, instance: UInt32
    let frame: CGRect?, clip: CGRect?
    let focused: Bool, shown: Bool, sensitive: Bool, secret: Bool, search: Bool, rights: LoomSpokenRights, commands: [(kind: UInt8, name: String)]
    var sized: Bool { frame.map { $0.width > 0 && $0.height > 0 } == true }

    func rect(clipped: Bool, in bounds: CGRect, part: CGRect? = nil) -> CGRect? {
        guard let base = frame else { return nil }
        let hasPart = part.map { $0.width > 0 && $0.height > 0 } == true
        let rect: CGRect
        if hasPart, let part {
            rect = part.offsetBy(dx: base.minX, dy: base.minY)
        } else {
            guard base.width > 0 && base.height > 0 else { return nil }
            rect = base
        }
        if !clipped && !hasPart { return rect }
        let within = clip.map { Self.intersect(rect, $0) } ?? rect
        guard let within, let shown = Self.intersect(within, bounds) else { return nil }
        return clipped ? shown : rect
    }

    private static func intersect(_ a: CGRect, _ b: CGRect) -> CGRect? {
        let x = max(a.minX, b.minX), y = max(a.minY, b.minY)
        let w = min(a.maxX, b.maxX) - x, h = min(a.maxY, b.maxY) - y
        return w > 0 && h > 0 ? CGRect(x: x, y: y, width: w, height: h) : nil
    }

    static func read(_ reader: inout LoomRustReader, _ page: UInt64, _ revision: UInt64, _ sensitive: Bool, _ recital: LoomRecital)
        -> (UInt64, Int, LoomAccessibilityInfo, Self, [LoomSpokenSegment], [LoomAccessibilityElement.Link])? {
        guard let node = reader.integer(4),
              let identity = reader.integer(8), let index = reader.count(), let parent = reader.count(), let role = reader.byte().flatMap(LoomAccessibilityRole.init(rawValue:)),
              let enabled = reader.byte(), let focused = reader.byte(), let kinds = reader.byte() else { return nil }
        var frame: CGRect?, clip: CGRect?
        if kinds & 8 != 0 {
            guard let read = reader.rect() else { return nil }
            frame = read
            if kinds & 16 != 0 {
                guard let read = reader.rect() else { return nil }
                clip = read
            }
        }
        guard let help = reader.text(), let label = reader.text(), let type = reader.byte() else { return nil }
        let value: LoomAccessibilityValue?
        switch type {
        case 0: value = nil
        case 1: value = reader.text().map { .text(recital.said($0)) }
        case 2: value = reader.double().map(LoomAccessibilityValue.number)
        case 3, 4: value = .state(type == 4)
        default: return nil
        }
        let info = LoomAccessibilityInfo(role: role, label: recital.said(label), value: value, help: help.isEmpty ? nil : recital.said(help), enabled: enabled != 0)
        guard let press = reader.byte(), let flags = reader.byte(),
              let commands = reader.items(minimum: 5, { entry -> (kind: UInt8, name: String)? in
                  guard let kind = entry.byte(), let name = entry.text() else { return nil }
                  return (kind, name)
              }),
              let count = reader.count() else { return nil }
        let rights = LoomSpokenRights(press: press, adjust: flags & 1 != 0, menu: flags & 2 != 0, focus: flags & 4 != 0, reveal: flags & 8 != 0,
                                      unclipped: flags & 16 != 0, link: kinds & 1 != 0, selected: flags & 32 != 0 ? flags & 64 != 0 : nil)
        var tabs: [LoomSpokenSegment] = [], links: [LoomAccessibilityElement.Link] = []
        for _ in 0..<count {
            guard let title = reader.text() else { return nil }
            if kinds & 2 == 0 {
                guard let target = reader.text(), let start = reader.count(), let length = reader.count() else { return nil }
                links.append((title, target, NSRange(location: start, length: length)))
            } else if let state = reader.byte(), let frame = reader.rect() {
                tabs.append(.init(title: title, frame: frame, present: true, hit: state & 1 != 0, selected: state & 2 != 0, press: state & 4 != 0, menu: state & 8 != 0))
            } else { return nil }
        }
        return (node, parent, info, .init(page: page, identity: identity, revision: revision, instance: UInt32(index), frame: frame, clip: clip, focused: focused != 0, shown: kinds & 4 != 0, sensitive: sensitive, secret: kinds & 32 != 0, search: kinds & 64 != 0, rights: rights, commands: commands), tabs, links)
    }
}

typealias LoomDustLayer = CAEmitterLayer

typealias LoomRustHandle = LoomBridgeObject

extension LoomBridgeObject {
    convenience init?(_ answer: LoomRustAnswer) {
        try? self.init(LoomBridgeAnswer(id: answer.id, length: answer.length, state: answer.state, reason: answer.reason))
    }

    var motion: LoomRustScroll.Motion? { Self.bytes(LoomRustMotion(id)).flatMap(LoomRustScroll.read) }
    func nativeState(_ query: [UInt8]) -> UInt8 { (try? loom_page_observe(id, query, query.count).bytes())?.first ?? 1 }

    static func bytes(_ answer: LoomRustAnswer) -> [UInt8]? {
        guard let kept = LoomRustHandle(answer) else { return nil }
        var bytes = [UInt8](repeating: 0, count: answer.length)
        return withExtendedLifetime(kept) { LoomRustRead(kept.id, &bytes, bytes.count) } ? bytes : nil
    }
}

extension LoomRustReader {
    mutating func hostedLeaf(size: CGSize = .zero) -> Element? {
        var style = Style()
        return readLeaf(into: &style, keepsRounding: true).map { Element.hostedLeaf(kind: $0.kind, style: style, font: $0.font, foreground: $0.foreground, size: size) }
    }
}

private final class PaintedText {
    let box: TextBox, key: TextRasterizer.Key
    private let palette: Int
    let streamed: StreamedText?
    var bands: [CALayer]

    static func canFit(_ box: TextBox) -> Bool {
        box.wrapped && box.lines.count > 1 && !box.truncated && box.key.align == .start &&
            box.key.spans.isNull && box.key.markdown.isEmpty && !box.themed && box.emojis.isEmpty
    }

    func matches(_ next: PaintedText) -> Bool {
        if next.box.key.host == nil && next.box === box { return key == next.key && palette == next.palette }
        var previous = key
        previous.box = next.key.box
        guard previous == next.key else { return false }
        let text = next.box
        if text.key.host != nil { return text.hasSameHostInk(as: box) }
        return text.width != box.width && palette == next.palette && Self.canFit(text) &&
            text.key == box.key && text.key.hasSameUnits(as: box.key) &&
            box.shows(text.lines, at: text.origins, size: text.size, truncated: text.truncated)
    }

    init(_ box: TextBox, _ key: TextRasterizer.Key, palette: Int, after old: PaintedText?) {
        let old = old.flatMap { box.continues($0.box) ? $0 : nil }
        (self.box, self.key, self.palette) = (box, key, palette)
        streamed = old.map { $0.streamed ?? StreamedText() }
        bands = old?.bands ?? []
        if let old { TextRasterizer.shared.discard(old.key) }
    }
}

extension LoomRustSession {
    static var pages: [LoomRustPage] { owners.compactMap { $0 as? LoomRustPage } }

    private static let nativeRGB = LoomColor(red: 0, green: 0, blue: 0, alpha: 1).colorSpace
    static func colors(_ theme: LoomTheme, layer: Bool = false) -> Value {
        .record(theme.colors.merging(theme.compactSegmentStyle.map { ["segments.track": theme.color($0.track, default: "surface"), "segments.selection": theme.color($0.selection, default: "surface"), "segments.inactiveText": theme.color($0.inactiveText, default: "secondary")] } ?? [:]) { $1 }.compactMapValues { color in
            if layer, color.colorSpace == nativeRGB, let rgba = color.components, rgba.count == 4 { return .list(rgba.map { .double(Double($0)) }) }
            return LoomTheme.srgbComponents(color).map { .list($0.map { .double(min(1, max(0, $0))) }) }
        }.merging(theme.compactSegmentStyle.map { ["segments.compact": .list([$0.height, $0.fontSize, $0.minimumSlotWidth, $0.titleInset, $0.selectionInset, CGFloat($0.springDuration), $0.rightToLeft ? 1 : 0].map { .double(Double($0)) })] } ?? [:]) { $1 })
    }
}

extension LoomMacDisplay {
    func bindGradients(to spaces: LoomGradientSpaces<CAGradientLayer>) {
        gradientSpace = { layer, name, samples, at in
            if let name { spaces.bind(layer, space: name, samples: samples, sampleAt: at.map { CGFloat(truncating: $0) }) }
            else { _ = spaces.unbind(layer) }
        }
    }

    func bindCaptureMasks() {
        var masks: [LoomCaptureMask] = []
        protectLayer = { layer, active in
            if !active {
                if let mask = layer.mask as? LoomCaptureMask, masks.count < 32 { mask.mask = nil; masks.append(mask) }
                layer.mask = nil
                return false
            }
            if layer.mask == nil { if let mask = masks.popLast() { layer.mask = mask } else { LoomCaptureMask.protect(layer) } }
            if #available(macOS 10.15, *), let mask = layer.mask as? LoomCaptureMask { return mask.preventsCapture }
            return false
        }
    }

    func bindShaders(passthrough: Bool = false) -> () -> Void {
        blurLayer = { radius, scale, rect, flags, contentsScale, list in
            let layer = LoomLayer(), within = rect.isEmpty ? nil : SIMD4<Float>(Float(rect.minX), Float(rect.minY), Float(rect.width), Float(rect.height))
            layer.contentsScale = contentsScale
            let shader = layer.beginShading()
            shader.name = "identity"; shader.software = LoomShaders.softwarePasses
            let pass = LoomShaderPass(name: nil, radius: Float(radius.width), radiusY: Float(radius.height),
                                      scale: Float(scale.width), scaleY: Float(scale.height), extendsEdges: flags & 1 != 0, within: within, linearLight: flags & 2 != 0)
            shader.setList(list, passes: [pass])
            return layer
        }
        var inputs: [LoomShaderState] = []
        shaderSource = { layer in
            if let shader = (layer as? LoomLayer ?? layer.sublayers?.first as? LoomLayer)?.shader {
                inputs.append(shader)
                return shader.source
            }
            return passthrough ? layer : nil
        }
        return {
            for shader in inputs.reversed() where shader.owner?.superlayer != nil { shader.refresh(firstFrame: true) }
            inputs.removeAll(keepingCapacity: true)
        }
    }
}

private extension LoomMacDisplay {
    func bindPageLayers() -> () -> Void {
        bindCaptureMasks()
        detachInline = { ($0 as? LoomInlineEmoji)?.removeAll() }
        bindDeferredPaint = { TextRasterizer.shared.bindDeferred($0, to: $1) }
        return bindShaders()
    }
}

private final class ArrivingPicture {
    private enum State { case pending, ready, absent, failed }
    private var state = State.pending
    let key: LoomSourceImageKey, request = LoomImageRequestSlot<CGImage?>()
    private(set) weak var source: LoomImageSource?, shown: CGImage?
    init(_ key: LoomSourceImageKey, from source: LoomImageSource, on layer: CALayer, showing previous: CGImage?, shade: @escaping (CGImage) -> CGImage?) {
        (self.key, self.source, shown, layer.contents) = (key, source, previous, previous)
        request.load({ update in
            let pending = LoomImageLoad.withLoading(nil, showing: previous) { source.loadImage(key.name, size: CGSize(width: key.width, height: key.height), scale: key.scale, update: update) }
            if pending == nil, state == .pending { update(nil, false) }
            return pending
        }) { [weak self, weak layer, weak previous] image, animated in
            guard let self, let layer else { return }
            let next = image === previous ? image : image.flatMap(shade)
            self.state = image == nil ? .absent : next == nil ? .failed : .ready
            guard next !== self.shown else { return }
            LoomLayerTransaction.still { layer.contents = next; self.shown = next }
            if layer.superlayer != nil { LoomFrameCommit.shaderContentsChanged?() }
            if animated { let fade = CABasicAnimation(keyPath: "contents"); fade.duration = LoomSourceImageState<CGImage>.arrivalFade; layer.add(fade, forKey: "contents") }
        }
    }
    deinit { request.cancel() }
}

extension LoomPageLayers {
    static func pressPane(_ layer: CALayer, _ press: CGAffineTransform, _ motion: Int) {
        guard let pane = layer.rustGlassLayer ?? layer as? LoomLayer else { return }
        let transform = CATransform3DMakeAffineTransform(press), spring: LoomSpring? = [nil, .pressScale, .liftOn, .liftOff][motion]
        guard let tier = pane.surface?.hostedGlass?.group else { return LoomGlassTouch.apply(pane, press.isIdentity ? nil : transform, spring: spring) }
        LoomGlassMemberPress.apply(to: pane, in: tier, transform: transform, spring: spring)
    }

    func pageSurface(_ rows: [LoomElementRow], _ frame: CGRect, group: Bool, scale: CGFloat, reusing previous: LoomLayer? = nil) -> LoomLayer? {
        guard let row = rows.first else { return nil }
        var style = Style()
        for (key, value) in row.properties where key == .backdrop || key == .corners || key == .cornerRadius || key == .pathData || key == .glassGroup || key == .clip || key == .mask { style.apply(key, value) }
        let descriptor = LoomBackdropStyle(style), layer = previous ?? LoomLayer()
        layer.bounds.size = frame.size
        if group {
            applyGlassGroup(layer, spacing: descriptor.glassGroup)
            return layer
        }
        let corners = LoomCornerRadii(descriptor.corners, fallback: descriptor.cornerRadius)
        layer.cornerRadius = min(corners?.uniform ?? descriptor.cornerRadius, min(frame.width, frame.height) / 2)
        layer.setMaskedCorners(corners?.maskedCorners ?? LoomCornerRadii.all)
        layer.setCornerCurve(continuous: corners?.continuous == true)
        layer.contentsScale = scale
        layer.masksToBounds = style.clip
        applyBackdropSurface(layer, descriptor)
        return layer
    }
}

final class LoomRustPage: LoomRustSessionHost, LoomPageRows, LoomInputPage, LoomFlightPage {
    static var isOn = true
    private final class OpeningText {
        let key: TextKey, theme: Int
        var metrics: [CGFloat: (CGSize, Bool?, CGFloat?)] = [:]
        private(set) var boxes: [TextBox] = []
        var raster: (size: CGSize, scale: CGFloat, color: LoomColor, gravity: CALayerContentsGravity, image: LoomPixelImage)?
        init(_ key: TextKey, _ theme: Int) { self.key = key; self.theme = theme }
        func keep(_ box: TextBox) {
            guard box.images.isEmpty, !boxes.contains(where: { $0 === box }) else { return }
            if boxes.count == 4 { boxes.removeFirst() }
            boxes.append(box)
        }
    }
    private static let textAnswers: NSCache<NSNumber, OpeningText> = {
        let cache = NSCache<NSNumber, OpeningText>()
        cache.countLimit = 160; cache.totalCostLimit = 4 << 20
        return cache
    }()
    private lazy var tints = LoomImageCache<CGColor>(byteLimit: 256 << 10, countLimit: 32)
    private var pendingTextRasters: [() -> Void] = []
    private var batchResults: [(TextKey?, OpeningText?, CGFloat)] = [], batchJobs: [(key: TextKey, widths: [CGFloat])] = [], batchExact: Set<Int> = []

    private func openingText(_ key: TextKey) -> OpeningText? {
        guard !isLive, view.trust == .app, !key.secret, key.host == nil, !key.hostFallback, key.markdown.isEmpty,
              key.text.utf8.count <= 512, view.textSystem.sharedBoxes === LoomSharedTextBoxes.shared else { return nil }
        if !key.spans.isNull {
            guard case let .list(runs) = key.spans, runs.count <= 4 else { return nil }
            for run in runs {
                guard case let .record(fields) = run, fields.count <= 2 else { return nil }
                for (name, value) in fields {
                    guard name == "text" || name == "color", case let .string(text) = value, text.utf8.count <= 512 else { return nil }
                }
            }
        }
        let id = NSNumber(value: key.hashValue), theme = view.appliedTheme.identity
        if let prior = Self.textAnswers.object(forKey: id), prior.theme == theme, prior.key == key { return prior }
        let entry = OpeningText(key, theme)
        Self.textAnswers.setObject(entry, forKey: id, cost: 512)
        return entry
    }

    private struct Opening: Equatable { let document: ObjectIdentifier, trust: LoomTrust, theme: Int, filter: AnyHashable?, isDark: Bool, locale: String, wallpaper: LoomWallpaperMode?, wallpaperPhase: Int, generation: Int, segments: LoomCompactSegmentStyle? }
    private struct Surface: Equatable { let size: CGSize, scale: CGFloat, flags: Int, resources: Int, top: CGFloat, bottom: CGFloat, hasInsets: Bool, barTop: CGFloat, barBottom: CGFloat, indicator: Value? }
    private struct Drawn {
        let request: [UInt8], size: CGSize, theme: Int, scale: CGFloat, elements: [Element], layer: CALayer
    }
    private unowned let view: LoomView
    let display: LoomMacDisplay
    private let root = CALayer(), finishShaders: () -> Void
    private var page: LoomRustHandle?, opening: Opening?, surface: Surface?, resources = 1
    var reason: String?
    private var cleanup: Timer? { didSet { oldValue?.invalidate() } }
    private(set) var hasRowDrag = false
    private var deadline = Double.infinity, isMoving = false, stopFrames: (() -> Void)?, commitObserver: CFRunLoopObserver?, observing = false
    private var drawn: [UInt64: Drawn] = [:], elementBytes = [UInt8](repeating: 0, count: 4096), afterWork: [() -> Void] = [], waiting: (reason: LoomRustTimes.Reason, swift: Double)?
    var isWorking = false
    private var places: [LoomRustPlace] = [], slid: Int?, shown: CGFloat = 0
    private(set) var isLive = false, hasFailed = false, hasBusy = false
    var reducesMotion = LoomAccessibilityDisplay.reduceMotion() { didSet { if holdsTab { view.cancelPressForReorder() }; if reducesMotion != oldValue { surfaceChanged(); drawn.values.forEach { ($0.layer as? TextLayer)?.layoutAttachments() } } } }
    var shownContent: CALayer? { isLive ? root : nil }
    private var isTicking = false
    private var routesChanged = false
    private var hosted: [Hosted] = []
    private final class Fill {
        weak var element: Element?
        let layer = CALayer()
        var anchor: (layer: CALayer, offset: CGPoint)?
        init(element: Element) { self.element = element }
    }
    private var fills: [ObjectIdentifier: Fill] = [:], ripples: [Fill] = []
    private(set) var sprites: [ObjectIdentifier: Element] = [:]
    private var fieldLayers: [ObjectIdentifier: FieldLayer] = [:]
    var inputsChanged = false
    func inputLayer(_ e: Element) -> FieldLayer? { fieldLayers[ObjectIdentifier(e)] }
    func slotClips(_ e: Element, in space: CALayer? = nil, strips: Bool) -> [HostedClipPlan.Shape] {
        guard e.parent == nil, let page, let slot = inputLayer(e) else { return [] }
        let free = strips ? [] : places.filter { $0.element?.kind == .hscroll && $0.element?.style.pager == false }.flatMap { display.layers(page: page.id, node: .max, ordinal: UInt32($0.instance)) }
        return sequence(first: slot as CALayer, next: \.superlayer).dropFirst().prefix { $0 !== root && $0 !== display.upperRoot && $0 !== display.lowerRoot }.compactMap { layer in
            guard layer.masksToBounds || layer.mask is CAShapeLayer, !free.contains(where: { $0 === layer || $0.superlayer === layer }) else { return nil }
            let rounds = layer.masksToBounds && layer.maskedCorners.rawValue == 15
            return HostedClipPlan.Shape(rect: layer.convert(layer.bounds, to: space ?? view.content), radius: rounds ? min(layer.cornerRadius, min(layer.bounds.width, layer.bounds.height) / 2) : 0)
        }
    }
    func isBusy(_ field: Element) -> Bool? { (inputLayer(field)?.editor?.asList?.last).flatMap { observe([.string("isBusy"), $0]) }?.firstFlag }
    func hostedInput(for e: Element) -> Element? {
        guard NodeKind.pageEditors.contains(e.kind), !fieldLayers.isEmpty else { return nil }
        return inputLayer(e)?.owner ?? fieldLayers.values.first { $0.owner?.kind == e.kind && $0.owner?.node == e.node && $0.owner?.locals.elementsEqual(e.locals) == true }?.owner
    }
    func raisesInput(_ e: Element) -> Bool { mediaRaised.contains(ObjectIdentifier(e)) || inputLayer(e)?.isDescendant(of: display.upperRoot) == true }
    func ownsField(_ key: ObjectIdentifier) -> Bool { fieldLayers[key] != nil || mediaScrolls[key] != nil }
    func inputField(id: String) -> Element? { openingFrame(id) != nil ? openingAnchor : fieldLayers.values.lazy.compactMap(\.owner).first { $0.style.id == id && NodeKind.pageEditors.contains($0.kind) } }
    func isPinned(_ key: ObjectIdentifier, by pin: Element) -> Bool { mediaPins[key].map { view.runtime.projectedElement(instance: $0) === pin } == true }
    func presents(_ host: LoomPresentationHost) -> Bool { isLive && hosted.contains { $0.host === host } }
    func mediaHost(_ id: ObjectIdentifier) -> LoomPresentationHost? { mediaHosts[id]?.host }
    private func mountKey(_ e: Element) -> UInt64? {
        if let id = inputLayer(e)?.editor?.asList?.last?.asInt { return UInt64(truncatingIfNeeded: id) }
        if let key = lentIdentity(e) { return key }
        guard let page, !e.style.id.isEmpty else { return nil }
        return try? page.resolve(page.scope(), name: e.style.id).identity
    }
    func nativeSlot(_ e: Element) -> Element? { mountKey(e).flatMap(mediaSlot) }
    func mountedPose(_ e: Element) -> LoomTransform3D? { mountKey(e).flatMap { media.mounts[$0]?.pose } }
    func inputFrame(_ e: Element, in space: CALayer? = nil) -> CGRect? {
        if !media.mounts.isEmpty, view.nativeKinds.contains(e.kind), !ownsField(ObjectIdentifier(e)), let slot = nativeSlot(e) { return inputFrame(slot, in: space) }
        guard mediaScrolls[ObjectIdentifier(e)] != nil else { return inputLayer(e).map { $0.convert($0.bounds, to: space ?? view.content) } }
        let origin = space.flatMap { layer in hosted.first { $0.host?.layer === layer }?.origin } ?? .zero
        return e.frame.offsetBy(dx: -origin.x, dy: -origin.y - slideShift(e))
    }
    private func slideShift(_ e: Element) -> CGFloat { slid.flatMap { mediaScrolls[ObjectIdentifier(e)]?.contains($0) } == true ? shown : 0 }

    private var mediaHosts: [ObjectIdentifier: Hosted] = [:]
    private var media = LoomPageSlots(), mediaScrolls: [ObjectIdentifier: ArraySlice<Int>] = [:], mediaPins: [ObjectIdentifier: UInt64] = [:]
    private(set) var liftHost: LoomRaisedView?, lifted: Set<ObjectIdentifier> = []
    private var mediaRaised: Set<ObjectIdentifier> = [], mediaShift: CGFloat = 0, mediaStale = true, stillMedia = Set<UInt64>()
    private(set) var mediaOrder: [ObjectIdentifier: Int]?
    private(set) var slotFollowers = Set<ObjectIdentifier>()
    private var borrowedSlots: [(element: Element, restore: () -> Void)] = []
    private func lentElement(_ layer: FieldLayer) -> Element? {
        guard layer.hosted == nil, let e = layer.owner, NodeKind.pageEditors.contains(e.kind), view.isAttached(e) else { return nil }
        return e
    }
    func returnFields() -> Bool {
        guard fieldLayers.values.contains(where: { lentElement($0) != nil }) else { return false }
        var returned = false
        for (id, old) in drawn {
            guard let layer = old.layer as? FieldLayer, let e = lentElement(layer) else { continue }
            if view.rustDeferredLayout {
                layer.inputFrame = nil
            } else {
                clear(old); drawn[id] = nil; fieldPlaces.add(layer)
            }
            e.dirty.insert(.paint); e.touchToRoot(); returned = true
        }
        return returned
    }
    func mediaTarget(_ element: Element) -> Value? {
        if let ordinal = lentRows.values.first(where: { $0.row === element })?.ordinal { return .list([.int(Int(element.node)), .int(ordinal)]) }
        return element.style.id.isEmpty ? address(element).map(Value.list) : .string(element.style.id)
    }
    func visitMedia(in target: Value?, _ visit: (Element) -> Void) {
        guard !media.mounts.isEmpty || !fieldLayers.isEmpty, let target, var reply = observe([.string("mediaInside"), target]) else { return }
        while let key = reply.integer(8) { if let slot = mediaSlot(key) { visit(slot) } }
    }
    private func mediaSlot(_ key: UInt64) -> Element? {
        media.mounts[key]?.element ?? (drawn[key << 8 | UInt64(LoomMacResource.media.rawValue)]?.layer as? FieldLayer)?.owner
    }
    func mediaLayers(in target: Value?, outside layers: [CALayer]) -> [CALayer] {
        var result: [CALayer] = []
        visitMedia(in: target) { slot in
            if let layer = view.nativeView(for: slot)?.layer, layer.superlayer != nil, !layers.contains(where: { layer.isDescendant(of: $0) }) { result.append(layer) }
        }
        return result
    }

    func forgetMediaSlots(keepingDetached: Bool = false) {
        borrowedSlots.removeAll { slot in
            if keepingDetached, fieldLayers[ObjectIdentifier(slot.element)] != nil { return false }
            slot.restore()
            return true
        }
        if keepingDetached { return }
        playTracks([:], in: &mediaTracks)
        forgetRowTracks()
        for layer in settlingMedia { layer.removeAnimation(forKey: Self.settleKey) }
        settlingMedia.removeAll()
        for slot in media.mounts.values { retireSlot(slot.element) }
        mediaStale = true
        media = LoomPageSlots()
        slotFollowers.removeAll()
        view.followCubes(media)
        mediaHosts.removeAll(); mediaRaised.removeAll(); lifted.removeAll(); mediaScrolls.removeAll(); mediaPins.removeAll(); mediaOrder = nil
    }

    private func followNativeFade(_ control: LoomNativeControl, _ id: UInt64) {
        let place = drawn[id << 8 | UInt64(LoomMacResource.media.rawValue)]?.layer
        view.followedTargets.followFade(of: place, below: [root, display.upperRoot, display.lowerRoot], on: control.view, view.followedOpacity)
    }

    private var mediaTracks: [ObjectIdentifier: LoomSlotPlay] = [:], rowTracks: [ObjectIdentifier: LoomSlotPlay] = [:]
    private(set) var movingMedia = LoomPageSlots()
    private var stepped = 0.0


    private func forgetRowTracks() {
        playTracks([:], in: &rowTracks)
        movingMedia = LoomPageSlots()
    }

    private func playRowTracks() {
        guard view.hostsPageMedia, view.runtime.document.uses(.keyframes), let page else { return forgetRowTracks() }
        guard movingMedia.update(page, [.int(Int(NodeKind.media.rawValue))], view.runtime.document, [:], moving: true, follows: { _ in false }, remove: { _ in }) != nil else { return }
        var playing: [ObjectIdentifier: LoomSlotPlay] = [:]
        for (id, slot) in movingMedia.mounts where slot.flags & 1 == 0 {
            guard let place = drawn[id << 8 | UInt64(LoomMacResource.media.rawValue)]?.layer as? FieldLayer, let control = place.owner.flatMap(view.nativeControl) else { continue }
            let moves = control.followsAncestorMotion || control.followsAncestorTransforms
            let tracks = slot.tracks.filter { $0.kind == 9 ? control.followsAncestorOpacity : moves }
            guard !tracks.isEmpty else { continue }
            let anchor = view.nativeAnchor(of: control), center = view.content.convert(CGPoint(x: place.bounds.midX, y: place.bounds.midY), from: place)
            playing[ObjectIdentifier(control.view)] = (control, place, nil, tracks, CGPoint(x: anchor.x - center.x, y: anchor.y - center.y))
        }
        playTracks(playing, in: &rowTracks)
    }

    private func playTracks(_ next: [ObjectIdentifier: LoomSlotPlay], in tracks: inout [ObjectIdentifier: LoomSlotPlay]) {
        view.playTracks(next, in: &tracks, frameTime: frameTime, stepped: stepped, plane: view.scenePlane)
    }

    private func retireSlot(_ element: Element) {
        view.controlElements[ObjectIdentifier(element)] = nil
        element.adoptSlot(element.frame, under: nil)
        view.retiredSlots.append(element)
    }
    private func isStill(_ slot: LoomPageSlots.Mount) -> Bool? { view.nativeControl(for: slot.element).map { !$0.followsAncestorMotion && !$0.followsAncestorTransforms } }
    private var asksAgain: Bool { media.mounts.contains { id, slot in isStill(slot).map { $0 ? !stillMedia.contains(id) && !slot.isAtRest : stillMedia.contains(id) } == true } }
    private func placeMediaSlots(again: Bool = false) -> Bool {
        guard view.rustMediaSlots || !media.mounts.isEmpty else { return true }
        defer { view.followCubes(media) }
        let moved = mediaShift != shown
        if !mediaStale { if moved { mediaShift = shown; view.syncFields(resizeOnly: true) }; return true }
        mediaShift = shown
        stillMedia = Set(media.mounts.filter { isStill($0.value) == true }.keys)
        guard let page, let changed = media.update(page, view.rustSlotKinds, view.runtime.document, view.childDocuments, still: stillMedia, follows: { [view] in view.nativeControl(for: $0)?.followsAncestorOpacity == true }, remove: retireSlot) else { return false }
        view.pendingChildViews.bind(media)
        mediaStale = false
        if !changed, !again { if moved { view.syncFields(resizeOnly: true) }; return true }
        mediaScrolls.removeAll(keepingCapacity: true); mediaRaised.removeAll(keepingCapacity: true); lifted.removeAll(keepingCapacity: true); mediaPins.removeAll(keepingCapacity: true)
        slotFollowers.removeAll(keepingCapacity: true)
        for slot in media.mounts.values {
            let id = ObjectIdentifier(slot.element)
            if slot.flags & 1 == 0, slot.cube == nil { slotFollowers.insert(id) }
            view.controlElements[id] = slot.element
            for (e, scrolls) in slot.scrolls { mediaScrolls[ObjectIdentifier(e)] = scrolls }
            if slot.flags & 8 != 0 { lifted.insert(id) }
            if slot.flags & 2 != 0, mediaScrolls[id]?.isEmpty == true || display.raisesInScrolls { mediaRaised.insert(id) }
            if slot.pin != 0 { mediaPins[id] = slot.pin }
        }
        let previousOrder = mediaOrder
        mediaOrder = media.order { (drawn[$0 << 8 | UInt64(LoomMacResource.control.rawValue)]?.layer as? FieldLayer)?.owner }
        mediaHosts.removeAll(keepingCapacity: true)
        for route in hosted.reversed() {
            if let element = route.host?.element { visitMedia(in: mediaTarget(element)) { mediaHosts[ObjectIdentifier($0)] = route } }
        }
        if !mediaRaised.isEmpty, view.raisedView == nil { raisePlane() }
        view.leaveCubes(media)
        view.syncFields(reordered: previousOrder != mediaOrder, isRepeated: again)
        if !again, asksAgain { mediaStale = true; return placeMediaSlots(again: true) }
        playSlotTracks()
        return !media.mounts.values.contains { $0.flags & 1 != 0 && view.nativeControl(for: $0.element).map { $0.followsAncestorMotion || $0.followsAncestorOpacity || $0.followsAncestorTransforms } == true }
    }

    func playTracksAgain() {
        guard !isWorking else { return }
        stepped = frameTime
        if asksAgain { mediaStale = true; _ = placeMediaSlots(again: true) } else { playSlotTracks() }
        if view.rustDeferredLayout { playRowTracks() }
    }

    private func playSlotTracks() {
        var playing: [ObjectIdentifier: LoomSlotPlay] = [:]
        for (id, slot) in media.mounts where slot.cube == nil {
            guard let control = view.nativeControl(for: slot.element) else { continue }
            if control.view.layer == nil { control.view.wantsLayer = true }
            if control.followsAncestorOpacity {
                view.followedOpacity.apply(slot.level * Float(slot.element.parent?.style.opacity ?? 1), to: control.view)
                if !slot.tracks.contains(where: { $0.kind == 9 }) { followNativeFade(control, id) }
            } else if let opacity = slot.pathOpacity { view.followedOpacity.apply(Float(opacity), to: control.view) }
            else { view.followedOpacity.reset(control.view) }
            let tracks = slot.tracks.filter { $0.kind != 9 || control.followsAncestorOpacity }
            let anchor = view.nativeAnchor(of: control)
            if slot.pose != nil || !tracks.isEmpty { playing[ObjectIdentifier(control.view)] = (control, nil, slot.pose, tracks, CGPoint(x: anchor.x, y: anchor.y + slideShift(slot.element))) }
        }
        playTracks(playing, in: &mediaTracks)
    }

    private let fieldPlaces = NSHashTable<CALayer>.weakObjects(), looseFields = NSHashTable<Element>.weakObjects()
    private let placedFields = NSMapTable<Element, CALayer>.weakToWeakObjects()
    let selectionMark = LoomShapeLayer()
    private(set) lazy var scrollBars = LoomRustScrollBars(self, in: view, over: root)
    private var hasStepped = false

    init(_ view: LoomView) {
        self.view = view
        root.anchorPoint = .zero
        root.actions = ["bounds": NSNull(), "position": NSNull(), "sublayers": NSNull(), "backgroundColor": NSNull()]
        display = LoomMacDisplay(root: root, enabled: Self.isOn)
        finishShaders = display.bindPageLayers()
        display.loopChanged = { [weak view] layer, playing in
            guard let view, view.inactivePaused else { return }
            if playing { view.renderer.createdSincePause.append(layer) }
            else if view.inactivePausedLayers.contains(layer) {
                view.inactivePausedLayers.remove(layer)
                layer.resetAnimations()
            }
        }
        display.bindGradients(to: view.renderer.gradientSpaces)
        display.providesTextFields = view.nativeKinds.contains(.textField)
        display.maskImage = { [weak self] name, use in
            if let image = self?.view.appliedTheme.images?(name) { use(image) }
            else if LoomImageNames.isWatched(name) { self?.pendingImages.insert(name) }
        }
        display.wallpaperImage = { [weak self] name, kept, size, use in
            guard let self else { return nil }
            let view = self.view, theme = view.appliedTheme
            if name.isEmpty {
                let paper = view.renderer.suppliedWallpaper ?? (mode: theme.wallpaper, phase: theme.wallpaperPhase)
                if case let .pattern(image, _, _, _, _)? = paper.mode { use(image) }
            } else if let source = view.images, source.handles(name) {
                return LoomWallpaperPattern.show(name, from: source, kept: kept, size: size, scale: view.themeScale, use) { [weak self] in
                    self?.resources += 1
                    self?.sync(.update)
                }
            } else if let image = theme.images?(name) { use(image) }
            return nil
        }
        thumbLenses.show(on: display)
        display.glassPress = LoomPageLayers.pressPane
        display.resourceContent = { [weak self] kind, identity, instance, frame, textFlags, shader in self?.resource(kind, identity, instance, frame, textFlags, shader) }
        display.resourceLayer = { [weak self] _, _, _, name, _, _, _ in self?.view.rowIcons[name]?.holder ?? CALayer() }
        display.mediaOpacity = { [weak self] layer, own, shown, sampled in
            guard let self, let field = layer as? FieldLayer, field.hosted == nil, let element = field.owner,
                  field.mediaLevel != shown || element.style.opacity != own || sampled != own else { return }
            let follower = self.view.nativeControl(for: element).flatMap { $0.followsAncestorOpacity ? $0 : nil }
            let level = follower == nil ? own : sampled
            field.mediaLevel = shown
            if element.style.opacity != level {
                element.setMediaOpacity(level)
                inputsChanged = true
            } else if let follower {
                self.view.followStaticOpacity(follower, element, level: shown)
            }
        }
    }

    deinit { if let commitObserver { CFRunLoopObserverInvalidate(commitObserver) }; cleanup?.invalidate(); stopFrames?() }

    fileprivate var textSystem: TextSystem { view.textSystem }
    func prepareTail(spans: [Value]) { textSystem.prepareTail(spans: spans) }

    func answer(_ kind: UInt32, _ request: LoomRustReader) -> [UInt8]? {
        var request = request
        switch kind {
        case 0, 1, 10, 25, 31: return textSystem.measurement(kind, request, keeping: keptSpans)
        case 14, 17, 18, 19: return textSystem.measurement(kind, request)
        case 5:
            guard let width = request.double(), let height = request.double(), let id = request.integer(8), let leaf = request.hostedLeaf() else { return nil }
            let offered = CGSize(width: width.isFinite ? CGFloat(width) : .infinity, height: height.isFinite ? CGFloat(height) : .infinity)
            if view.childDocuments[leaf.style.image] == nil { return view.textSystem.mediaSize(leaf, offered: offered).map(LoomRustPacket.size) }
            let slot = view.pendingChildViews.target(id, media, leaf)
            return view.measureChildDocument(leaf, maxWidth: offered.width, slot: slot).map(LoomRustPacket.size)
        case 6, 27:
            guard let width = request.double() else { return nil }
            let maxWidth: CGFloat = width.isFinite ? CGFloat(width) : .greatestFiniteMagnitude
            var tag = request, field = request
            if tag.byte() == NodeKind.textField.rawValue, let leaf = field.hostedLeaf(), leaf.kind == .textField, !leaf.style.secure, leaf.style.secretField.isEmpty {
                return view.textSystem.measureControl(leaf, maxWidth: maxWidth).map(LoomRustPacket.size)
            }
            guard let rows = request.rows(), let made = Element.detached(rows, vectors: view.runtime.document.vectors, contentOnly: true), view.nativeKinds.contains(made.element.kind) else { return nil }
            return withExtendedLifetime(made.ancestors) { view.textSystem.measureControl(made.element, maxWidth: maxWidth).map(LoomRustPacket.size) }
        case 8:
            guard let count = request.count() else { return nil }
            let ts = view.textSystem, mainOnly = ts.requiresMainThreadHostText
            var results: [(TextKey?, OpeningText?, CGFloat)] = [], jobs: [(key: TextKey, widths: [CGFloat])] = [], exact: Set<Int> = []
            swap(&results, &batchResults); swap(&jobs, &batchJobs); swap(&exact, &batchExact)
            defer {
                if batchResults.isEmpty { results.removeAll(keepingCapacity: results.capacity <= 128); batchResults = results }
                if batchJobs.isEmpty { jobs.removeAll(keepingCapacity: jobs.capacity <= 128); batchJobs = jobs }
                if batchExact.isEmpty { exact.removeAll(keepingCapacity: exact.capacity <= 128); batchExact = exact }
            }
            results.reserveCapacity(count); jobs.reserveCapacity(count)
            for _ in 0 ..< count {
                guard let wc = request.byte(), wc <= 1, let ideal = request.byte() else { return nil }
                let width = wc == 1 ? request.double().map { $0.isFinite ? max(0, CGFloat($0).rounded(.down)) : .greatestFiniteMagnitude } : nil
                guard wc == 0 || width != nil, let len = request.count(), var sub = request.slice(len) else { return nil }
                var style = Style()
                var key = sub.readLeaf(into: &style).flatMap { style.hasCounter ? nil : ts.key(style, font: $0.font, foreground: $0.foreground) }
                if mainOnly, let k = key, k.host != nil || LoomHostText.id(k.spans) != nil { key = nil }
                let entry = isLive ? nil : key.flatMap(openingText)
                if ideal != 0 { results.append((key, entry, .greatestFiniteMagnitude)) }
                if let width { results.append((key, entry, width)) }
                guard let key, entry == nil || (ideal != 0 && entry?.metrics[.greatestFiniteMagnitude] == nil) || width.map({ entry?.metrics[$0] == nil }) == true else { continue }
                if ideal == 0 && width != nil { exact.insert(jobs.count) }
                jobs.append((key, width.map { [$0] } ?? []))
            }
            if !jobs.isEmpty { ts.prepare(jobs, exact: exact) }
            var out: [UInt8] = []; out.reserveCapacity(results.count * 25)
            for (key, entry, width) in results {
                var metric = entry?.metrics[width]
                if metric == nil, let key, let box = ts.cachedBox(key, width: width) {
                    metric = (box.size, ts.textBrokeLines(box), box.origins.first?.y)
                    entry?.keep(box)
                    if let entry, entry.metrics.count < 4 { entry.metrics[width] = metric }
                }
                let fields: [CGFloat] = [metric?.0.width ?? -1, metric?.0.height ?? -1, metric?.2 ?? -1]
                for value in fields {
                    for shift in stride(from: 0, to: 64, by: 8) { out.append(UInt8(truncatingIfNeeded: Double(value).bitPattern &>> shift)) }
                }
                out.append(metric?.1 == true ? 2 : metric?.1 == false ? 1 : 0)
            }
            return out
        default: return nil
        }
    }

    private let keptSpans = LoomRustSpans()
    static func directLeaf(_ text: TextSystem, _ renderer: LoomPageLayers, page: LoomRustPage? = nil, _ kind: LoomMacResource, _ s: borrowing Style, _ font: FontSpec, _ foreground: ColorRef?, _ size: CGSize, _ textFlags: UInt32, always: Bool = false) -> Any? {
        let scale = text.scale, theme = text.theme
        if kind == .text {
            guard always || s.isDirectText else { return nil }
            let color = theme.color(foreground, default: "text"), revealed = textFlags & 1 != 0, space = renderer.space
            let entry = page?.isLive != false || s.pushesContent || s.keepsShownText || s.glyphRange != .null ? nil : page?.openingText(text.key(s, font: font, foreground: foreground))
            func paint(_ image: CGImage?, _ gravity: CALayerContentsGravity) -> Any { LoomMacPaintImage(image, scale, gravity, false, ImageLayer.fullCenter, true) }
            if textFlags & 16 == 0, let hit = entry?.raster, hit.size == size, hit.scale == scale, hit.color == color, hit.image.colorSpace == space, (!TextLayer.drawsIntoStores || renderer.prefersSharedTextRasters), !LoomRasterSpace.isChromatic(color) { return paint(hit.image, hit.gravity) }
            let box = entry.flatMap { text.reuse($0.boxes, maxWidth: size.width) } ?? text.box(s, font: font, foreground: foreground, maxWidth: size.width)
            entry?.keep(box)
            guard TextRasterizer.tallBitmap(size: size, scale: scale, outset: box.outset) == nil else { return nil }
            let keepsText = s.keepsShownText, morphs = s.morphsText, slides = morphs && textFlags & 32 != 0, align = s.pageTextFlow.align, curve = s.motionCurve
            func attached(_ paint: Any, isLive: Bool = false) -> Any {
                let ink: Any
                if textFlags & 16 != 0 {
                    let bounds = CGRect(origin: .zero, size: size)
                    let origin = TextLayer.origin(box, bounds: bounds, inset: Insets(), align: align)
                    ink = LoomMacRevealText(paint, LoomRevealMask()) { counts in
                        box.revealPaths(counts.map(\.intValue), origin: origin, bounds: bounds)
                    }
                } else { ink = paint }
                guard keepsText || !box.emojis.isEmpty || !box.spoilers.isEmpty && !revealed else { return ink }
                return LoomMacTextMedia(ink, box.size, box.key.smooth && box.key.host == nil) { [weak renderer] layer, kept, origin in
                    if !isLive { LiveTextLayer.removeAll(from: layer) }
                    var media = kept as? LoomInlineEmoji ?? (keepsText ? LoomMorphingText() : LoomInlineEmoji())
                    if keepsText != (media is LoomMorphingText) { media.removeAll(); media = keepsText ? LoomMorphingText() : LoomInlineEmoji() }
                    let plain = media.isEmpty
                    if !plain || !box.emojis.isEmpty || !keepsText { media.host(box, in: layer, at: origin, renderer: renderer, tint: color, revealed: revealed) }
                    if !revealed && !box.spoilers.isEmpty { TextLayer.placeDust(&media.covers, in: layer, box: box, at: origin, color: color, frozen: renderer?.dustFrozen == true) }
                    else { media.covers.forEach { $0.removeFromSuperlayer() }; media.covers = [] }
                    (media as? LoomMorphingText)?.show(TextMorph.Side(box: box, color: color, bounds: CGRect(origin: .zero, size: size), inset: Insets(), align: align), in: layer, scale: scale, space: space, curve: curve, morphs: morphs, slides: slides, plain: plain && textFlags & 16 == 0)
                    return media
                }
            }
            guard size.width > 0, size.height > 0, !(s.pushesContent && box.string.length == 0) else { return keepsText ? attached(paint(nil, .center)) : paint(nil, .center) }
            let liveSpoiler = !revealed && !box.spoilers.isEmpty && box.hostDecoration?.drawsLiveWithConcealedSpoilers == true
            if !box.spoilers.isEmpty && !liveSpoiler {
                let concealed = !revealed && box.spoilers.contains(NSRange(location: 0, length: box.string.length))
                return attached(paint(concealed ? nil : TextRasterizer.draw(box, color: color, size: size, scale: scale, inset: Insets(), align: align, space: space, spoiler: revealed ? .shown : .hidden), .center))
            }
            let plan = TextRasterizer.plan(box, color: color, size: size, scale: scale, inset: Insets(), align: align, space: space, fitWrapped: PaintedText.canFit(box))
            let gravity = TextRasterizer.Plan.gravity(plan.mode), cached = TextRasterizer.shared.hit(plan.key, box: box)
            let host = box.key.host != nil, small = entry != nil || plan.size.width * plan.size.height <= 2048
            let grows = box.emojis.isEmpty && StreamedText.fillsBands(box, plan), keeps = host || !grows && !small && plan.mode != 0
            let nativeInk = liveSpoiler || TextLayer.drawsLive(box, color: color, space: space)
            if textFlags & 2 == 0, page?.view.suppressesRowMotion != true, nativeInk || (!host && !grows && textFlags & 8 == 0 && !renderer.prefersSharedTextRasters && TextLayer.storable(box)) {
                return attached(LoomMacPaintGrown(scale, gravity, false) { [weak renderer] layer, kept in
                    let old = (kept as? (LiveTextLayer, TextBox))?.0
                    let spec = LiveTextLayer.spec(box, bounds: CGRect(origin: .zero, size: size), inset: Insets(), align: align, color: color, scale: scale, space: space)
                    if !nativeInk, let first = box.pageInk, first !== old, first.superlayer != nil, first.key == spec.key {
                        LiveTextLayer.removeAll(from: layer)
                        if let hit = TextRasterizer.shared.hit(plan.key, box: box) { layer.contents = hit }
                        else { TextRasterizer.shared.draw(plan, box: box, color: color, scale: scale, async: false) { if case let .image(image) = $0 { layer.contents = image } } }
                        return box
                    }
                    let ink = old ?? LiveTextLayer()
                    if !nativeInk { box.pageInk = ink }
                    layer.contents = nil
                    if ink.superlayer !== layer { layer.insertSublayer(ink, at: 0) }
                    ink.contentsScale = scale; ink.align = align
                    if ink.install(box, spec) { renderer?.didDrawLiveText() }
                    return (ink, box)
                }, isLive: true)
            }
            if keeps || grows {
                return attached(LoomMacPaintGrown(scale, gravity, false) { [palette = theme.identity] layer, kept in
                    let old = kept as? PaintedText
                    let grown = PaintedText(box, plan.key, palette: palette, after: keeps ? nil : old)
                    if keeps, old?.matches(grown) == true, layer.contents != nil { return grown }
                    if let cached { grown.bands = []; layer.contents = cached; return grown }
                    let origin = grown.streamed == nil ? nil : StreamedText.origin(box, plan, in: size)
                    TextRasterizer.shared.draw(plan, box: box, color: color, scale: scale, async: false, streamed: origin == nil ? nil : grown.streamed, banded: origin != nil, store: host && small || !TextLayer.storable(box), direct: keeps) { drawing in
                        if case let .bands(bands) = drawing, let origin { StreamedText.show(bands, on: layer, layers: &grown.bands, at: origin, scale: scale); return }
                        grown.bands = []
                        if case let .image(image) = drawing { layer.contents = image } else { layer.contents = nil }
                    }
                    return grown
                })
            }
            if let cached { return attached(paint(cached, gravity)) }
            if let page, let entry, box.emojis.isEmpty, page.pendingTextRasters.count < Self.textAnswers.countLimit {
                page.pendingTextRasters.append {
                    guard let image = TextRasterizer.shared.hit(plan.key, box: box) else { return }
                    entry.raster = (size, scale, color, gravity, image)
                    Self.textAnswers.setObject(entry, forKey: NSNumber(value: entry.key.hashValue), cost: image.rasterByteCount)
                }
            }
            let store = small || !TextLayer.storable(box)
            if let job = TextRasterizer.shared.deferDirect(plan, box: box, color: color, scale: scale, store: store) { return attached(LoomMacPaintDeferred(job, scale, gravity)) }
            let image = TextRasterizer.raster(plan, box: box, color: color, scale: scale, direct: true)
            if store, let image { TextRasterizer.shared.store(plan.key, image, box: box) }
            return attached(paint(image, gravity))
        }
        guard kind == .picture, s.isPlainLeaf else { return nil }
        let img = s.leafImage
        if !img.checkmark.isEmpty { return ImageLayer.checkboxPaint(s, font, foreground, size, theme, scale) }
        if s.image.hasPrefix(LoomFlights.ghostPrefix) { return LoomMacPaintImage(LoomFlights.ghost(named: s.image), scale, .resize, false, ImageLayer.fullCenter, false) }
        let mode = img.mode, clips = ImageLayer.clips(mode) || s.clip
        if let source = text.images, source.handles(s.image) {
            guard size.width > 0, size.height > 0, !source.appliesTransforms(s.image) else { return nil }
            let tint = ImageLayer.ownTint(s, theme: theme), grey = img.greyTint, linear = img.linearGray, name = s.image
            let shade = { [weak page] (original: CGImage) -> CGImage? in
                guard let tint else { return linear ? LoomLinearGray.image(original) : original }
                if !grey, let hit = page?.tints.get(tint, owner: original) { return hit }
                let image = ImageLayer.tinted(original, tint, grey: grey); if !grey, let image { page?.tints.set(tint, image, owner: original) }; return image
            }
            guard page == nil || LoomSwiftTrial.enabled && s.width != nil && s.height != nil || source.hasReadyImage(name, size: size, scale: scale, options: LoomImageOptions()) else { return nil }
            return LoomMacPaintGrown(scale, ImageLayer.ordinaryGravity(mode), clips) { layer, kept in
                let old = kept as? ArrivingPicture, key = LoomSourceImageKey(name: name, width: size.width, height: size.height, scale: scale, options: nil, tint: tint.map(ImageLayer.colorKey), gray: linear, greyTint: grey)
                if old?.source === source, old?.key == key { return old }
                old?.request.cancel()
                let compatible = old?.source === source && old?.key.gray == linear && old?.key.greyTint == grey && old?.key.tint == key.tint
                return ArrivingPicture(key, from: source, on: layer, showing: compatible ? old?.shown : nil, shade: shade)
            }
        }
        let symbolFallback = LoomSymbolStyle.fallback(img.symbol, name: s.image), name = symbolFallback ?? s.image
        guard theme.symbolsOnly || LoomImageNames.watched.isEmpty || LoomImageNames.watched[name] == nil else { return nil }
        let r = name.isEmpty ? nil : ImageLayer.resolvePlain(s, font: font, foreground: foreground, name: name, symbolFallback: symbolFallback, size: size, scale: scale, theme: theme, space: nil, tint: ImageLayer.ownTint(s, theme: theme))
        return LoomMacPaintImage(r?.image, scale, ImageLayer.gravity(mode), clips, r?.center ?? ImageLayer.fullCenter, false)
    }

    private func resource(_ kind: LoomMacResource, _ identity: UInt64, _ instance: UInt32, _ frame: CGRect, _ textFlags: UInt32, _ shader: LoomShaderList?) -> Any? {
        guard let page else { return nil }
        let answer = loom_page_element_into(page.id, instance, &elementBytes, elementBytes.count)
        guard answer.state == 0, let raw = answer.id == 0 ? elementBytes : (try? answer.bytes()) else { return nil }
        let count = answer.length, id = identity << 8 | UInt64(kind.rawValue), theme = view.appliedTheme.identity
        var reader = LoomRustReader(raw, count: count)
        let old = drawn[id], sameRequest = old?.theme == theme && old?.request.elementsEqual(raw[..<count]) == true
        let matches = sameRequest && old?.scale == view.themeScale, cached = matches && old?.size == frame.size ? old?.layer : nil
        func request() -> [UInt8] { answer.id == 0 ? Array(raw[..<count]) : raw }
        func keep(_ layer: CALayer, _ elements: [Element]) -> CALayer {
            drawn[id] = Drawn(request: (matches ? old?.request : nil) ?? request(), size: frame.size, theme: theme, scale: view.themeScale, elements: elements, layer: layer)
            return layer
        }
        func host(_ e: Element, _ layer: FieldLayer) -> CALayer {
            if (e.kind == .codeField || e.kind == .timePicker || e.kind == .keyEntry) && e.renderObject == nil {
                let ink: LoomKeyFieldLayer
                if e.kind == .codeField { ink = CodeFieldLayer(); view.renderer.codeFieldsCount += 1 }
                else if e.kind == .keyEntry { ink = KeyEntryLayer(); view.renderer.keyEntriesCount += 1 }
                else { ink = TimePickerLayer(); view.renderer.timePickersCount += 1 }
                ink.view = view; ink.owner = e; ink.rasterSpace = view.renderSpace
                e.renderObject = ink
                layer.addSublayer(ink)
            }
            layer.editor = .list([.int(Int(truncatingIfNeeded: page.id)), .int(Int(truncatingIfNeeded: identity))])
            layer.owner = e; fieldLayers[ObjectIdentifier(e)] = layer; inputsChanged = true
            if let ink = e.renderObject as? LoomKeyFieldLayer {
                if ink.superlayer === layer { ink.frame = layer.bounds; ink.contentsScale = view.themeScale; ink.configure(e, theme: view.appliedTheme) }
            } else if e.renderObject == nil, !view.isAttached(e) { e.renderObject = layer }
            if e.kind.isInkedField && e.kind != .textField { placedFields.setObject(layer, forKey: e) }
            return keep(layer, [e])
        }
        if kind == .control, let tag = raw.first.flatMap(NodeKind.init(rawValue:)), NodeKind.pageEditors.contains(tag) {
            guard var meta = observe([.string("field"), .int(Int(instance))]), let index = meta.count(),
                  let locals = meta.values() else { return nil }
            let layer = old?.layer as? FieldLayer ?? FieldLayer()
            layer.bounds.size = frame.size
            guard view.rustDeferredLayout, view.rustNativeBlocker == nil else {
                if lentElement(layer) != nil { return layer }
                if let old { drawn[id] = nil; clear(old) }
                fieldPlaces.add(layer); return layer
            }
            if cached === layer, layer.owner?.locals.elementsEqual(locals) == true { return layer }
            var style = Style(), wires: [Prop] = []
            guard let leaf = reader.readLeaf(into: &style, wire: { wires.append($0) }) else { return nil }
            let isFree: (Element) -> Bool = { $0.kind == tag && $0.node == Int32(index) && $0.locals.elementsEqual(locals) && !self.ownsField(ObjectIdentifier($0)) }
            let previous = layer.owner ?? view.controlElements.values.first(where: isFree) ?? view.runtime.elements(isFree)[Int32(index)]?.first
            if let previous, !borrowedSlots.contains(where: { $0.element === previous }) { borrowedSlots.append((previous, previous.lendSlot())) }
            return host(Element.hostedTarget(previous, node: Int32(index), props: wires, locals: locals, style: style, font: leaf.font, foreground: leaf.foreground, kind: tag), layer)
        }
        if let cached, kind != .shader || (cached as? LoomLayer)?.shader?.list == shader { return cached }
        if kind == .shader, raw.first == 255 {
            guard let layer = view.pipeline.renderer.pageShader(&reader, shader, size: frame.size, reusing: old?.layer as? LoomLayer) else { return nil }
            return keep(layer, [])
        }
        var leaf = reader
        if kind == .control, raw.first == NodeKind.particles.rawValue, let tail = leaf.splitTail(), let element = leaf.hostedLeaf(size: frame.size), let made = LoomHostedEmitter.read(tail) {
            let layer = old?.layer as? LoomLayer ?? LoomLayer(), sprite = view.effectBudget == nil && made.isSprite
            layer.bounds.size = frame.size; layer.owner = element; element.renderObject = layer
            sprites[ObjectIdentifier(layer)] = sprite ? element : nil
            view.renderer.applyEmitter(layer, element, sprite ? nil : made.emitter)
            return keep(layer, [element])
        }
        if kind == .media {
            guard var element = reader.hostedLeaf(size: frame.size), element.kind == .media else { return nil }
            let native = view.rustDeferredLayout && view.hostsPageMedia && !element.style.image.hasPrefix("layer:")
            guard native || view.hostedLayers != nil || element.style.image.hasPrefix("frames:") else {
                return view.rustMediaSlots && view.runtime.hasOpacity ? cached ?? keep(CALayer(), []) : CALayer()
            }
            if let old, let field = old.layer as? FieldLayer, field.hosted == nil {
                if native, sameRequest, old.size == frame.size { return field }
                if native, let current = field.owner { current.take(element); current.place(frame.size); element = current }
                clear(old)
            }
            let layer = old?.layer as? LoomLayer ?? (native ? FieldLayer() : LoomLayer()), renderer = view.renderer
            layer.owner = element; layer.bounds.size = frame.size; renderer.hostMedia(element, layer)
            if !native { (layer.hosted as? LoomHostedPlaybackLayer)?.tell({ [weak view] in view?.runtime }, as: identity) }
            if let host = layer.hosted?.layer {
                if host.superlayer !== layer { layer.insertSublayer(host, at: 0) }
                let corners = LoomCornerRadii(element.style.corners, fallback: element.style.cornerRadius)
                layer.cornerRadius = min(corners?.uniform ?? element.style.cornerRadius, min(frame.width, frame.height) / 2)
                layer.setMaskedCorners(corners?.maskedCorners ?? LoomCornerRadii.all)
                if #available(macOS 10.15, *) { layer.cornerCurve = corners?.continuous == true ? .continuous : .circular }
                layer.masksToBounds = element.style.clip || layer.cornerRadius > 0
            }
            if native, layer.hosted == nil, let field = layer as? FieldLayer { return host(element, field) }
            return keep(layer, [element])
        }
        var fast = reader, style = Style()
        if kind == .text || kind == .picture, let leaf = fast.readLeaf(into: &style, keeping: keptSpans) {
            if let paint = Self.directLeaf(view.pipeline.textSystem, view.renderer, page: self, kind, style, leaf.font, leaf.foreground, frame.size, textFlags) {
                if let old { drawn[id] = nil; clear(old) }
                return paint
            }
            if kind == .text, style.followsPath {
                let e = Element.hostedLeaf(kind: .text, style: style, font: leaf.font, foreground: leaf.foreground, size: frame.size)
                let layer = old?.layer as? TextLayer ?? TextLayer()
                layer.renderer = view.renderer; layer.owner = e; e.renderObject = layer
                layer.contentsScale = view.themeScale; layer.rasterSpace = view.renderSpace
                _ = view.pipeline.textSystem.box(e, maxWidth: frame.width)
                layer.bounds.size = frame.size
                layer.configure(e, theme: view.appliedTheme)
                return keep(layer, [e])
            }
            if kind == .picture, leaf.kind == .image, style.isPlainLeaf, !view.nativeKinds.contains(.image), !style.image.hasPrefix(LoomFlights.ghostPrefix) {
                let renderer = view.renderer, source = view.images
                let held = old?.layer.superlayer != nil ? old?.elements.first?.renderObject as? ImageLayer : nil
                let kept = held?.source === source && held?.imageRenderer === renderer && held?.superlayer === old?.layer ? held : nil
                if kept == nil, let old { clear(old) }
                let e = (matches ? kept?.owner : nil) ?? Element.hostedLeaf(kind: .image, style: style, font: leaf.font, foreground: leaf.foreground, size: frame.size)
                let image = kept ?? ImageLayer(), layer = kept?.superlayer ?? CALayer()
                if kept == nil {
                    image.source = source; image.imageRenderer = renderer
                    layer.addSublayer(image)
                }
                if matches, kept != nil { e.place(frame.size) } else {
                    image.owner = e; e.renderObject = image
                    image.contentsScale = renderer.scale
                    if kept != nil, image.masksToBounds { image.masksToBounds = false }
                }
                image.frame = CGRect(origin: .zero, size: frame.size)
                renderer.postponingImages { image.configure(e, theme: renderer.theme) }
                return keep(layer, [e])
            }
        }
        guard let rows = reader.rows() else { return nil }
        if kind == .glass || kind == .glassGroup {
            return view.renderer.pageSurface(rows, frame, group: kind == .glassGroup, scale: view.themeScale,
                                             reusing: drawn[id]?.layer as? LoomLayer).map { keep($0, []) }
        }
        guard let made = Element.detached(rows, vectors: view.runtime.document.vectors, contentOnly: true) else { return nil }
        let isPlace = made.element.kind == .scene3D
        if isPlace || view.nativeKinds.contains(made.element.kind) && view.hostedLayers?(made.element) == nil {
            let layer = CALayer()
            if made.element.kind.isInkedField { fieldPlaces.add(layer) }
            return layer
        }
        view.runtime.document.refused("draw.piece.\(made.element.kind)", #function, made.element.style.id)
        return nil
    }

    private var wallpaper: Value {
        LoomWallpaperMode.packet(view.renderer.suppliedWallpaper ?? (mode: view.appliedTheme.wallpaper, phase: view.appliedTheme.wallpaperPhase))
    }

    var leasedLists: [Int32] { view.runtime.pageResourceLists ?? [] }
    func finishPageRows() -> Bool { view.finishLazyRowRemovals([]) }

    private func hostRowWindows() -> Value? {
        let runtime = view.runtime
        guard runtime.hasLazyRowResources, !view.rustDeferredLayout || runtime.pageSession == nil else { return nil }
        return .list(runtime.lazyForEaches.compactMap { list in
            guard runtime.hasLazyRowResources(for: list) else { return nil }
            let node = Value.int(Int(list.node))
            if !list.hasPinnedHeaders, !list.isLazyGrid, let (scroll, top) = list.verticalListPlace,
               let rows = list.lazyRows, !rows.isEmpty, list.rowOffsets.count == rows.count {
                let visible = LoomRowWindow(top: scroll.scrollOffset.y - top, viewport: scroll.frame.height, padding: view.lazyViewportPadding)
                let start = list.row(before: visible.lower), end = max(start, list.rowOffsets.prefixEnd { $0 <= visible.upper })
                if rows[start..<end].allSatisfy({ $0 != nil }) { return .list([node, .int(start), .int(end)]) }
            }
            return .list([node, .list(list.children.compactMap { $0.locals.last })])
        })
    }

    static func hostFlags(_ document: Document, _ reducesMotion: Bool, frozen: Bool) -> Int {
        LoomPlatformView.buttonFeedbackFlags | (frozen ? 64 : 0) | (document.uses(.glassWave) && LoomPlatformView.appIsActive() ? 512 : 0)
            | (LoomControlLens.enabled() && LoomLensLayers.available ? 1048576 : 0)
            | (document.meta["tabGroup"] == nil ? 0 : (LoomTabGroup.lensEnabled() ? 0 : 2048) | (LoomTabGroup.reduceMotion() == reducesMotion ? 0 : 131072))
    }

    private func currentSurface() -> Surface {
        Surface(size: view.bounds.size, scale: view.themeScale, flags: (view.appliedTheme.isDark ? 1 : 0) | (view.isRightToLeftLayout ? 2 : 0)
                | (reducesMotion ? 4 : 0) | 16 | 16777216 | Self.hostFlags(view.runtime.document, reducesMotion, frozen: view.renderer.dustFrozen)
                | (view.liftsContentOverMedia && view.mediaFollowsScroll && view.media != nil && LoomOverMediaOrder.enabled ? 2097152 : 0),
                resources: (resources &+ view.appliedTheme.identity &+ view.layoutEngine.mediaGeneration) & Int.max, top: view.scrollInsets?.top ?? 0, bottom: view.scrollInsets?.bottom ?? 0, hasInsets: view.scrollInsets != nil,
                barTop: view.scrollerInsets.top, barBottom: view.scrollerInsets.bottom, indicator: LoomScrollIndicator.pageStyle(dark: view.appliedTheme.isDark))
    }

    var clock: (() -> TimeInterval)?
    private var frameTime: TimeInterval { clock?() ?? view.frameClock?.manualTarget ?? Date().timeIntervalSince1970 }
    private func surfaceValues(_ s: Surface) -> [Value] {
        var base: [Value] = [.double(Double(s.size.width)), .double(Double(s.size.height)), .double(frameTime), .double(1), .double(Double(s.scale)), .int(s.flags), .null, .int(s.resources)]
        base += s.hasInsets ? [.double(Double(s.top)), .double(Double(s.bottom))] : [.null, .null]
        base += [hostRowWindows() ?? .list([]), .null, .null, .null, s.indicator ?? .null, .double(0), .list([.double(Double(s.barTop)), .double(Double(s.barBottom))])]
        return base
    }

    private func open() -> Bool {
        page = nil; view.pendingChildViews = .init(); mediaStale = true
        display.sceneModel = view.sceneModel
        display.sceneChanged = { [weak self] in self?.resources += 1; self?.sync(.update) }
        let runtime = view.runtime, theme = view.appliedTheme
        spokenItems.removeAll(); spokenRowName = ""
        let colors = LoomRustSession.colors(theme)
        let current = currentSurface(); surface = current
        guard let session = runtime.pageSession else { return false }
        session.owner = self
        page = session.handle
        let budget = view.effectBudget.map { [$0.emitterSeconds, $0.emitterLifetime, Double($0.emitterParticles)] } ?? []
        _ = page?.observe([.string("hostsEmitters")] + budget.map(Value.double))
        if view.structuralAnimation > 0 { session.setStructuralAnimation(view.structuralAnimation) }
        if view.listMoveBackdrop != nil || view.rigidListRows { view.configureRowMoves() }
        return session.render(surfaceValues(current), [], theme: (colors, wallpaper), pins: view.plugin(LoomRowPins.self)?.prepare())
    }

    private var spokenRowName = ""
    private func step(_ scrolls: [Value], theme: (Value, Value)? = nil) -> Bool {
        guard let session = view.runtime.pageSession, session.handle === page, let surface else { return false }
        let spoken = view.spokenRowName
        if spoken != spokenRowName, observe([.string("keepSpokenRow"), .string(spoken)]) != nil { spokenRowName = spoken }
        mediaStale = true
        return session.render(surfaceValues(surface), scrolls, theme: theme, pins: view.plugin(LoomRowPins.self)?.prepare())
    }

    private(set) var scrollingToRow = false
    private var flashRequest: String?
    private(set) weak var pendingRevealFlash: CALayer?
    struct RevealMotion {
        let id: String
        let target, from, residual, endResidual: CGFloat
        let duration, springDuration: Double
    }
    func revealMotions() -> [RevealMotion]? {
        guard var r = observe([.string("revealMotions")]), let count = r.count() else { return nil }
        var motions: [RevealMotion] = []
        for _ in 0..<count {
            guard let id = r.text(), let to = r.double(), let from = r.double(), let residual = r.double(),
                  let end = r.double(), let duration = r.double(), let spring = r.double() else { return nil }
            motions.append(.init(id: id, target: to, from: from, residual: residual, endResidual: end, duration: duration, springDuration: spring))
        }
        return motions
    }
    func cancelRevealFlash() {
        pendingRevealFlash?.removeFromSuperlayer()
        pendingRevealFlash = nil
        flashRequest = nil
    }
    var hostedPaths: [LoomScrollPathContent] { drawn.values.compactMap { ($0.layer as? LoomLayer)?.hosted as? LoomScrollPathContent } }
    func revealLists() -> [UInt64] {
        var r = observe([.string("revealLists")]), stamps: [UInt64] = []
        while let word = r?.integer(8) { stamps.append(word) }
        return stamps
    }
    func revealReady(_ id: String) -> Bool? { isLive ? page.map { $0.observe([.string("revealReady"), .string(id)])?.firstFlag == true } : nil }
    func revealLocation(_ id: String, in scroll: Element? = nil) -> (offset: Double, node: UInt32, ordinal: UInt32)? {
        guard isLive, let page, var r = page.observe([.string("revealLocation"), .string(id), scroll.flatMap { e in places.first { $0.element === e }?.instance }.map(Value.int) ?? .null]),
              r.rect() != nil, let offset = r.double(), let node = r.integer(4), let ordinal = r.integer(4), r.isAtEnd else { return nil }
        return (offset, UInt32(node), UInt32(ordinal))
    }
    func pulse(_ id: String, _ since: TimeInterval) {
        guard let page, let row = revealLocation(id) else { return }
        for layer in display.layers(page: page.id, node: row.node, ordinal: row.ordinal) { LoomRevealMotion.pulse(layer, since: since) }
    }
    func reveal(_ id: String, _ edge: LoomRevealEdge?, _ previous: String, _ animated: Bool, _ flash: Bool) -> Bool {
        guard jump(id, edge == nil ? 4 : edge == .top ? 5 : 6, previous, view.themeScale, animated, .nan) else { return false }
        cancelRevealFlash()
        flashRequest = flash ? id : nil
        sync(.scroll); flushPendingSync(); return revealLocation(id) != nil
    }
    private func flashArrival() {
        if !scrollingToRow { pendingRevealFlash = nil }
        guard let id = flashRequest else { return }
        flashRequest = nil
        guard let page, var r = observe([.string("revealFlash"), .string(id)]), var frame = r.rect() else { return }
        var host: CALayer = root
        if let node = r.integer(4), let ordinal = r.integer(4), let x = r.double(), let y = r.double(),
           let card = display.layers(page: page.id, node: UInt32(node), ordinal: UInt32(ordinal)).first(where: { $0.masksToBounds && $0.cornerRadius > 0 }) {
            host = card
            frame = frame.offsetBy(dx: -x, dy: -y)
        }
        let delay = revealMotions()?.first { $0.id == id && $0.springDuration == 0 }?.duration ?? 0
        let flash = LoomRevealMotion.flash(frame: frame, color: LoomRevealRuntimePlan.lightColor(view.theme), delay: delay, in: host)
        if delay > 0 { pendingRevealFlash = flash }
    }
    private func indexedScroll(_ name: String?) -> Element? {
        guard let page, !places.isEmpty, var reply = page.observe([.string("scrollInstance"), name.map(Value.string) ?? .null]), let i = reply.count(), reply.isAtEnd else { return nil }
        return places.first { $0.instance == i }?.element
    }
    func enqueue(_ request: LoomScrollRequest) -> Bool { request.enqueue(jump) }
    private func jump(_ id: String, _ kind: UInt8, _ anchor: String, _ value: CGFloat, _ animated: Bool, _ duration: Double) -> Bool {
        let moving = isLive ? view.layerScroll?.moving : nil
        if moving != nil { flushPendingSync() }
        guard isLive, let page else { return false }
        if let e = moving, let jump = page.previewScroll(id, kind: kind, anchor: anchor, value: value, animated: animated, duration: duration), places.contains(where: { $0.element === e && $0.instance == jump.scroll }) { view.layerScroll?.yield(e, toEdge: jump.edge) }
        guard page.enqueueScroll(id, kind: kind, anchor: anchor, value: value, animated: animated, duration: duration) else { return false }
        scrollingToRow = true; return true
    }
    private func readMotion() -> [LoomRustScroll]? {
        guard let motion = page?.motion else { return nil }
        hasRowDrag = motion.flags & 32 != 0
        (isMoving, hasBusy, scrollingToRow, deadline, drawnRevision) = (motion.flags & 1 != 0, motion.flags & 2 != 0, motion.flags & 4 != 0, motion.deadline, motion.revision)
        cleanup = motion.flags & 128 != 0 && clock == nil ? cleanupTimer(deadline) { [weak self] in self?.tick() } : nil
        return motion.scrolls
    }

    private var pageStrips: [Int32: Element] = [:], contentResized = false, slipped: [Element] = [], drawnRevision: UInt64 = 0
    private func distances(_ elements: inout [Int32: [Element]]?, adoptOffset: Bool = false) -> [Value]? {
        guard let scrolls = readMotion() else { return nil }
        if adoptOffset || view.rustDeferredLayout, lostScroll(from: places, to: scrolls) {
            view.wakeSwiftLayout(); elements = nil
        }
        places.removeAll(keepingCapacity: true); guard !scrolls.isEmpty else { return [] }
        var known = elements ?? view.runtime.scrollElements(), counts: [Int32: Int] = [:]
        if !adoptOffset, view.rustDeferredLayout { known.merge(pageStrips.mapValues { [$0] }) { built, _ in built } }
        if adoptOffset, view.rustDeferredLayout, !view.runtime.hasPagers, let page {
            for s in scrolls where known[s.node] == nil {
                let answer = loom_page_element_into(page.id, UInt32(s.instance), &elementBytes, elementBytes.count)
                guard answer.state == 0, let bytes = answer.id == 0 ? elementBytes : (try? answer.bytes()) else { continue }
                var reader = LoomRustReader(bytes, count: answer.length), style = Style(), wires: [Prop] = []
                guard let leaf = reader.readLeaf(into: &style, wire: { wires.append($0) }), leaf.kind.isScroll else { continue }
                let strip = Element.hostedTarget(pageStrips[s.node], node: s.node, props: wires, locals: [], style: style, font: leaf.font, foreground: leaf.foreground, kind: leaf.kind)
                (pageStrips[s.node], known[s.node]) = (strip, [strip])
            }
        }
        if adoptOffset, scrolls.contains(where: { let i = counts[$0.node, default: 0]; counts[$0.node] = i + 1; return i >= (known[$0.node]?.count ?? 0) }) {
            view.wakeSwiftLayout(); known = view.runtime.scrollElements()
        }
        elements = known
        var seen: [Int32: Int] = [:], result: [Value] = []
        let deferred = view.rustDeferredLayout
        for scroll in scrolls {
            let index = seen[scroll.node, default: 0]; seen[scroll.node] = index + 1
            guard let same = known[scroll.node], index < same.count, case let element = same[index] else { continue }
            let isBuilt = pageStrips[scroll.node].map { $0 !== element } == true
            if isBuilt { pageStrips[scroll.node] = nil }
            if adoptOffset || isBuilt, case let (moved, resized) = element.adoptRustScroll(content: scroll.content, size: scroll.size, offset: scroll.offset, lead: scroll.lead) {
                contentResized = contentResized || resized
                if moved, !deferred, !view.natives.isEmpty { slipped.append(element) }
                else if moved, scroll.row != nil { deferRowReport(element) }
            }
            let place = LoomRustPlace(element, scroll, in: view.runtime, deferred: deferred)
            places.append(place)
            let stretched = element.kind == .scroll && element.scrollPosition != scroll.offset.y
            if !isBuilt, !adoptOffset || stretched, let request = place.request(deferred: deferred) { result.append(request) }
        }
        if adoptOffset, deferred, view.runtime.hasPagers { places.forEach(adoptPager) }
        return result
    }

    private func lostScroll(from places: [LoomRustPlace], to scrolls: [LoomRustScroll]) -> Bool {
        var left = places.reduce(into: [Int32: Int]()) { if let element = $1.element, element.rendered { $0[element.node, default: 0] += 1 } }
        for scroll in scrolls { left[scroll.node]? -= 1 }
        if let pager = view.paging.pager, !scrolls.contains(where: { $0.node == pager.node }) { view.paging.reset() }
        return places.contains { place in
            guard let element = place.element, left[element.node, default: 0] > 0 else { return false }
            guard scrolls.contains(where: { $0.node == element.node }) else { element.rendered = false; return false }
            return element.kind == .scroll || element === view.paging.pager
        }
    }

    @discardableResult func deferRowReport(_ scroll: Element) -> Bool {
        guard view.onScroll != nil || view.documentLiveScroll === scroll else { return false }
        if !slipped.contains(where: { $0 === scroll }) { slipped.append(scroll) }
        return true
    }

    func adoptRustScrolls() {
        if view.runtime.document.hasRowPins, let pins = view.rowPins, !pins.layers.isEmpty { pins.show(on: display) }
        for place in places { place.adopt() }
    }

    func fill(_ element: Element, with color: CGColor?, duration: Double) {
        guard isLive, color != nil || fills[ObjectIdentifier(element)] != nil else { return }
        let fill = fills[ObjectIdentifier(element)] ?? Fill(element: element), layer = fill.layer
        if color == nil { fills[ObjectIdentifier(element)] = nil } else { fills[ObjectIdentifier(element)] = fill }
        let fade = CABasicAnimation(keyPath: "backgroundColor"), none = (color ?? layer.backgroundColor)?.copy(alpha: 0)
        (fade.fromValue, fade.duration) = (layer.presentation()?.backgroundColor ?? none, max(duration, 0.001))
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        CATransaction.begin(); CATransaction.setDisableActions(true); defer { CATransaction.commit() }
        if color == nil { CATransaction.setCompletionBlock { layer.removeFromSuperlayer() } } else if layer.superlayer == nil { place(fill) }
        layer.backgroundColor = color ?? none
        layer.add(fade, forKey: "loom.fill")
    }

    func rippleHost(of element: Element) -> CALayer? {
        guard isLive else { return nil }
        let host = Fill(element: element)
        CATransaction.begin(); CATransaction.setDisableActions(true); defer { CATransaction.commit() }
        dropFadedRipples()
        place(host)
        guard host.layer.superlayer != nil else { return nil }
        ripples.append(host)
        return host.layer
    }

    private func dropFadedRipples() {
        ripples.removeAll { host in
            guard host.element == nil || host.layer.sublayers?.isEmpty != false else { return false }
            host.layer.removeFromSuperlayer()
            return true
        }
    }

    private func place(_ fill: Fill) {
        if let element = fill.element, let color = fills[ObjectIdentifier(element)]?.layer, color !== fill.layer, let space = color.superlayer {
            space.insertSublayer(fill.layer, above: color)
            fill.layer.frame = color.frame
            fill.layer.cornerRadius = color.cornerRadius
            if #available(macOS 10.15, *) { fill.layer.cornerCurve = color.cornerCurve }
            fill.anchor = (color, .zero)
            return
        }
        guard let element = fill.element, let shown = layers(of: [element])[ObjectIdentifier(element)], let first = shown.first, let space = first.superlayer else { return }
        let layer = fill.layer, frame = view.rect(of: element), inner = first.convert(frame, from: view.content), holds = shown.count == 1 && first.sublayers?.isEmpty == false && first.bounds.insetBy(dx: -1, dy: -1).contains(inner)
        if holds { first.insertSublayer(layer, at: 0) } else if (view.appliedTheme.colorOrNil(element.style.background)?.alpha ?? 0) > 0 { space.insertSublayer(layer, above: first) } else { space.insertSublayer(layer, below: first) }
        layer.frame = holds ? inner : space.convert(frame, from: view.content)
        layer.cornerRadius = min(element.style.cornerRadius, layer.bounds.height / 2)
        if #available(macOS 10.15, *) { layer.cornerCurve = .continuous }
        fill.anchor = holds ? nil : (first, CGPoint(x: layer.position.x - first.position.x, y: layer.position.y - first.position.y))
        if selectionMark.superlayer === space { selectionMark.removeFromSuperlayer(); showSelection() }
    }

    var isColored: Bool { !fills.isEmpty || !ripples.isEmpty }
    private func placeFills() {
        guard isColored else { return }
        CATransaction.begin(); CATransaction.setDisableActions(true); defer { CATransaction.commit() }
        for (key, fill) in fills where fill.element == nil { fill.layer.removeFromSuperlayer(); fills[key] = nil }
        dropFadedRipples()
        for fill in Array(fills.values) + ripples {
            guard let space = fill.layer.superlayer, let (anchor, offset) = fill.anchor, anchor.superlayer === space else { place(fill); continue }
            fill.layer.position = CGPoint(x: anchor.position.x + offset.x, y: anchor.position.y + offset.y)
        }
    }

    func place(of field: Element) -> CALayer? {
        if view.rustDeferredLayout, let anchor = inputLayer(field) { return anchor }
        if let place = placedFields.object(forKey: field), isShown(place) { return place }
        guard isLive else { return nil }
        looseFields.add(field); return nil
    }

    func visiblePlayback(in rect: CGRect) -> Set<ObjectIdentifier>? {
        guard isLive else { return nil }
        let players: [Value] = drawn.compactMap { key, item in
            guard let name = (item.layer as? LoomLayer)?.hosted?.playbackVisibleAncestorID, isShown(item.layer) else { return nil }
            return .list([.int(Int(key >> 8)), .string(name)])
        }
        var visible = Set<ObjectIdentifier>()
        guard !players.isEmpty, !rect.isEmpty, var answer = observe([.string("visiblePlayback"), .list(players), .double(rect.minX), .double(rect.minY), .double(rect.width), .double(rect.height), .int(Int(slide.instance)), .double(slide.distance)]) else { return visible }
        while let key = answer.integer(8), let slot = drawn[key << 8 | UInt64(LoomMacResource.media.rawValue)] { visible.insert(ObjectIdentifier(slot.layer)) }
        return visible
    }

    func isShown(_ layer: CALayer) -> Bool {
        var top = layer, own: CALayer = root
        while let next = top.superlayer { if top === display.upperRoot, next === view.raisedView?.content.superlayer { return true }; top = next }
        while let next = own.superlayer { own = next }
        return top === own || top.delegate is LoomPresentationHost
    }

    private func placeHostedLayers() {
        if !sprites.isEmpty || !view.spriteViews.isEmpty { view.syncSprites() }
        if view.renderer.gradientSpaces.hasBindings { view.renderer.gradientSpaces.resample(in: view.renderer.root) }
        guard view.rustDeferredLayout else { return }
        for (key, layer) in fieldLayers {
            let frame = layer.convert(layer.bounds, to: view.content)
            if layer.inputFrame != frame || view.controlElements[key] == nil {
                layer.inputFrame = frame
                view.controlElements[key] = layer.owner
                inputsChanged = true
            }
        }
        guard inputsChanged || !view.editedKeyFields.isEmpty else { return }
        inputsChanged = false
        if hasUpperPlane { raisePlane() }
        view.syncFields(resizeOnly: true)
    }

    func placeLooseFields() { if looseFields.count > 0 { placeFields(looseFields.allObjects, inRust: true) } }

    func placeFields(_ fields: [Element]? = nil, inRust: Bool) {
        let places = inRust ? fieldPlaces.allObjects.filter { (fields == nil || $0.sublayers?.isEmpty != false) && isShown($0) } : []
        guard !inRust || !places.isEmpty else { return }
        for element in fields ?? Array(view.runtime.elements({ $0.kind.isInkedField }).values.joined()) {
            guard let own = element.renderObject as? CALayer else { continue }
            let control = view.natives[ObjectIdentifier(element)], inked = own as? LoomInkedField
            guard control != nil || inked != nil else { continue }
            let frame = own.convert(own.bounds, to: view.content), last = placedFields.object(forKey: element)
            let found = places.filter { place in
                let shown = place.convert(place.bounds, to: root)
                return abs(shown.minX - frame.minX) < 1 && abs(shown.minY - frame.minY) < 1 && abs(shown.width - frame.width) < 1 && abs(shown.height - frame.height) < 1
            }
            guard let place = !inRust ? own : found.first(where: { $0 === last }) ?? found.first else { continue }
            looseFields.remove(element)
            if inRust { placedFields.setObject(place, forKey: element) } else { placedFields.removeObject(forKey: element) }
            inked?.inkPlace = inRust ? place : nil
        }
    }

    var hasUpperPlane: Bool { display.hasUpperContent }
    func hitsForeground(_ point: CGPoint) -> Bool? {
        guard view.rustDeferredLayout, var reply = answer([.string("foreground"), .double(point.x), .double(point.y)], geometry: true) else { return nil }
        return reply.byte().map { $0 != 0 }
    }
    func shield(in bounds: CGRect) -> LoomDropShieldPlan? {
        guard view.rustDeferredLayout, var reply = answer([.string("dropShield"), .double(bounds.minX), .double(bounds.minY), .double(bounds.width), .double(bounds.height), .bool(display.raisesInScrolls)]) else { return nil }
        var plan = LoomDropShieldPlan()
        if let kinds = reply.byte(), let x = reply.double(), let y = reply.double(), let w = reply.double(), let h = reply.double() { plan.cover(CGRect(x: x, y: y, width: w, height: h), kinds: kinds) }
        return plan
    }

    private func raisePlane() { _ = view.raisedLayerHost(); attach(); view.raiseAboveNatives() }
    func attach() {
        guard let layer = view.content.superlayer else { return }
        if let raised = view.raisedView, let plane = raised.content.superlayer {
            if display.upperRoot.superlayer !== plane { plane.insertSublayer(display.upperRoot, above: raised.content) }
        } else if display.upperRoot.superlayer !== layer { layer.addSublayer(display.upperRoot) }
        root.zPosition = view.content.zPosition
        guard root.superlayer !== layer else { return }
        layer.insertSublayer(root, above: view.content)
        display.lowerRoot.actions = root.actions; display.upperRoot.actions = root.actions
        display.upperRoot.masksToBounds = true; display.lowerRoot.masksToBounds = true
        display.lowerRoot.zPosition = LoomRaisedPlane.belowZ
        layer.insertSublayer(display.lowerRoot, at: 0)
    }

    func flightSource(_ id: String, capture: Bool) -> (Element, CGRect, LoomHostLayer?, LoomPixelImage?)? {
        flushPendingSync()
        guard isLive, let page, var reply = observe([.string("flightSource"), .string(id)]),
              let node = reply.count(), let ordinal = reply.count(), let frame = reply.rect(),
              let source = view.readTarget(&reply, node: node, inspecting: true) else { return nil }
        let layers = display.layers(page: page.id, node: UInt32(node), ordinal: UInt32(ordinal))
        let image = capture ? LoomLayerSnapshot.image(of: layers, in: frame, relativeTo: root, scale: max(1, view.renderer.scale)) : nil
        return (source, view.viewRect(fromProjection: frame), layers.first, image)
    }

    var flightView: LoomPlatformView { view }
    var flightSession: LoomRustSession? { view.runtime.pageSession }
    var flightImages: LoomImageSource? { view.images }
    func pagePoint(_ point: CGPoint) -> CGPoint { view.projectedPoint(fromView: point) }
    func pageRect(_ rect: CGRect) -> CGRect { view.projectedRect(fromView: rect) }
    func shownRect(_ rect: CGRect) -> CGRect { view.viewRect(fromProjection: rect) }

    private func sendRoutes(_ page: UInt64, curve: LoomCurve?) -> [LoomFlightRoute] {
        routesChanged = false
        let routes = view.presentationRoutes
        guard !routes.isEmpty || !hosted.isEmpty || !LoomFlights.landings.isEmpty else { return [] }
        var found: [Hosted] = []
        forEachName(where: { routes[ObjectIdentifier($0)]?.element === $0 }) { element, name in
            guard let host = routes[ObjectIdentifier(element)]?.host else { return }
            let node = UInt32(bitPattern: element.node)
            display.route(page: page, index: UInt(found.count), node: node, ordinal: name)
            var reply = view.rustDeferredLayout ? observe([.string("rect"), .int(Int(node)), .int(Int(name))]) : nil
            let live = reply?.rect()
            if let live, host.followsElementFrame, host.superview === view, host.frame != live {
                if let curve { host.follow(to: live, curve) } else { host.frame = live }
            }
            found.append(Hosted(host: host, origin: live?.origin ?? element.layoutFrameInRoot.origin))
        }
        let (landings, lifted) = routeLandings(on: page, after: found.count)
        found += landings.map { Hosted(host: $0.0, origin: $0.1) }
        for index in found.count ..< max(found.count, hosted.count) { detachRoute(index) }
        hosted = found
        return lifted
    }

    func pane(_ id: String) -> LoomLayer? {
        flushPendingSync()
        guard var reply = observe([.string("namedGlass"), .string(id)]) else { return nil }
        while let key = reply.integer(8) {
            if let pane = drawn[key << 8 | UInt64(LoomMacResource.glass.rawValue)]?.layer as? LoomLayer { return pane }
        }
        return nil
    }

    func drawnText(_ id: String) -> TextBox? {
        layers(id: id).lazy.compactMap(LoomMacKeptPaint).compactMap { ($0 as? PaintedText)?.box ?? ($0 as? (LiveTextLayer, TextBox))?.1 }.first
    }
    func layers(id: String) -> [CALayer] { flushPendingSync(); return id.isEmpty ? [] : layers(.string(id)) }

    private func layers(_ target: Value) -> [CALayer] {
        guard let page, var reply = observe([.string("namedLayer"), target]), let key = reply.integer(8),
              let node = reply.integer(4), let name = reply.integer(4) else { return [] }
        if LoomFlights.landings.contains(where: { $0.page === self && $0.identity == key }) { return [] }
        if let layer = view.rowPins?.layers[key] { return [layer] }
        return display.layers(page: page.id, node: UInt32(node), ordinal: UInt32(name))
    }

    func pinnedLayer(of element: Element) -> CALayer? {
        guard element.style.rowPin != .null else { return nil }
        if let pair = view.rowPins?.layers.first(where: { view.runtime.projectedElement(instance: $0.key) === element }) { return pair.value }
        if !element.style.id.isEmpty, var reply = observe([.string("namedLayer"), .string(element.style.id)]),
           let id = reply.integer(8), let node = reply.integer(4), let ordinal = reply.integer(4) {
            return view.rowPins?.layers[id] ?? display.pinnedLayer(node: UInt32(node), ordinal: UInt32(ordinal))
        }
        var layer: CALayer?
        forEachName(where: { $0 === element }) { layer = display.pinnedLayer(node: UInt32(bitPattern: $0.node), ordinal: $1) }
        return layer
    }

    func layers(of rows: [Element]) -> [ObjectIdentifier: [CALayer]] {
        guard isLive, let page, !rows.isEmpty else { return [:] }
        flushPendingSync()
        var wanted = Set<ObjectIdentifier>(), layers: [ObjectIdentifier: [CALayer]] = [:]
        for row in rows {
            let key = ObjectIdentifier(row)
            if let borrowed = row.renderObject as? LoomRowReference {
                layers[key] = self.layers(.list(borrowed.handle))
            } else if row.parent == nil, row !== view.runtime.root, !row.style.id.isEmpty {
                layers[key] = self.layers(id: row.style.id)
            } else { wanted.insert(key) }
        }
        guard !wanted.isEmpty else { return layers }
        forEachName(where: { wanted.contains(ObjectIdentifier($0)) }) { element, name in
            layers[ObjectIdentifier(element)] = display.layers(page: page.id, node: UInt32(bitPattern: element.node), ordinal: name)
        }
        return layers
    }

    private var jumps: [ObjectIdentifier: (animation: CABasicAnimation, layers: [CALayer])] = [:]
    private var slide: LoomPageSlide { slid.map { .init(distance: shown, instance: UInt32($0)) } ?? .init() }
    private var slideArgs: [Value] { slid.flatMap { shown != 0 && shown.isFinite ? [.int($0), .double(shown)] : nil } ?? [.null, .double(0)] }
    func blocksWheel(_ p: CGPoint, paging: Bool) -> Bool { page?.observe([.string("wheelBlocked"), .double(p.x), .double(p.y), .bool(paging)] + slideArgs)?.firstFlag == true }
    var heldSegmentEvents: [NSEvent] = []
    private(set) weak var segmentHost: NSResponder?
    @objc private func segmentWindowClosed(_ note: Notification) { heldSegmentEvents.removeAll(); segmentHost = nil }
    func segmentsWheel(_ event: NSEvent, at p: CGPoint) -> (consumed: Bool, hold: Bool, release: Bool, first: Bool) {
        guard let page, isLive else { return (false, false, false, false) }
        let host = (view.window as NSResponder?) ?? view, continuing = segmentHost === host
        var reply = page.observe([.string("segmentTurn"), .double(p.x), .double(p.y)] + slideArgs + [
            .int(Int(bitPattern: event.phase.rawValue)), .int(Int(bitPattern: event.momentumPhase.rawValue)),
            .double(event.scrollingDeltaX), .double(event.scrollingDeltaY), .bool(event.modifierFlags.contains(.shift)), .bool(continuing)
        ])
        let bits = reply?.byte() ?? 0, consumed = bits & 1 != 0
        if !continuing, segmentHost != nil || consumed {
            let center = NotificationCenter.default
            center.removeObserver(self, name: NSWindow.willCloseNotification, object: nil)
            heldSegmentEvents.removeAll()
            segmentHost = host
            if let window = view.window { center.addObserver(self, selector: #selector(segmentWindowClosed(_:)), name: NSWindow.willCloseNotification, object: window) }
        }
        if bits & 2 != 0 { surface = nil; sync(.scroll); flushPendingSync() }
        return (consumed, bits & 4 != 0, bits & 8 != 0, bits & 16 != 0)
    }
    func stripTurn(_ event: NSEvent, at p: CGPoint, replayed: Bool) -> (strip: Element?, hold: Bool, clear: Bool, release: Bool, reset: Bool)? {
        guard !places.isEmpty, var reply = observe([.string("stripTurn"), .double(p.x), .double(p.y)] + slideArgs + [
            .int(Int(bitPattern: event.phase.rawValue)), .int(Int(bitPattern: event.momentumPhase.rawValue)),
            .double(event.scrollingDeltaX), .double(event.scrollingDeltaY), .bool(event.hasPreciseScrollingDeltas), .bool(replayed)
        ]), let bits = reply.byte() else { return nil }
        return (reply.count().flatMap(scrollElement), bits & 1 != 0, bits & 2 != 0, bits & 4 != 0, bits & 8 != 0)
    }
    func stripMove(_ question: [Value]) -> (offset: CGFloat, settling: Bool)? {
        guard isLive, var reply = observe(question), let offset = reply.double(), let settling = reply.byte() else { return nil }
        return (CGFloat(offset), settling == 1)
    }
    private struct LentRow { weak var row: Element?; var ordinal: Int? }
    private lazy var retiredSpoken = NSHashTable<Element>(options: [.weakMemory, .objectPointerPersonality])
    private var lentRows: [UInt64: LentRow] = [:], recentRows: [Element] = [], sweepAt = 32
    func target(of input: LoomPageInput, at p: CGPoint) -> Element? {
        guard let page else { return nil }
        let point = view.projectedPoint(fromView: p), query: [Value]? = switch input {
        case .scroll: [.string("wheelHandler"), .double(point.x), .double(point.y)] + slideArgs
        case .swipe, .reveal: nil
        case .magnify, .rotate: [.string("pinchHandler"), .double(point.x), .double(point.y), .bool(input == .rotate)] + slideArgs
        }
        var reply = query.flatMap { page.observe($0) }
        let target = query == nil ? loom_swipe_target(page.id, point.x, point.y, input == .reveal, slide) : reply?.integer(8) ?? .max
        guard target != .max else { return nil }
        if input != .reveal, let own = namedElement(target) { return own }
        return lendRow([.int(Int(target >> 32)), .int(Int(UInt32(truncatingIfNeeded: target)))])
    }
    func lentIdentity(_ e: Element) -> UInt64? { lentRows.first { $0.value.row === e }?.key }
    func lends(_ e: Element) -> Bool { isLive && lentIdentity(e).map { lendRow([.int(Int(truncatingIfNeeded: $0))], pointer: true) === e } == true }
    func lendRow(_ name: [Value], pointer: Bool = false) -> Element? {
        if let openingAnchor, name == [.string(openingAnchor.style.id)] { return openingAnchor }
        guard var reply = answer([.string(pointer ? "pointerRow" : "lentRow")] + name, geometry: true, allowsPending: true, awake: true), let identity = reply.integer(8),
              let node = reply.integer(4), let ordinal = reply.integer(4), let direction = reply.byte(), let frame = reply.rect(),
              let strip = direction & 8 == 0 ? CGRect.zero : reply.rect(),
              let size = direction & 4 == 0 ? 0 : reply.count(), var path = reply.slice(size) else { return nil }
        if let strip = pageStrips[Int32(truncatingIfNeeded: node)], ordinal == 0 { return strip }
        let known = lentRows[identity]?.row, row: Element
        if known == nil || known === view.runtime.root || known?.parent != nil, let own = namedElement(node << 32 | ordinal), view.usesAccessibilityRowProxy == nil || !retiredSpoken.contains(own) {
            if !path.isAtEnd { _ = own.adoptPageFrames(&path, ancestors: true) }
            row = name.first?.asString == nil ? own : view.readTarget(&reply, node: Int(node), keeping: own, inspecting: true) ?? own
        } else if let lent = reply.target(view.runtime.document, Int(node), known, name.first?.asString != nil, locals: pointer ? known?.locals ?? [] : nil) {
            lent.adoptRustFrame(frame, direction: direction, choice: 0)
            lent.rendered = true; row = lent
        } else { return nil }
        #if DEBUG
        if !pointer { lentValues += row.locals.count }
        #endif
        if direction & 8 != 0 { _ = row.adoptRustScroll(content: strip.size, size: frame.size, offset: strip.origin) }
        if lentRows.count >= sweepAt { lentRows = lentRows.filter { $0.value.row != nil }; sweepAt = max(32, lentRows.count * 2) }
        lentRows[identity] = LentRow(row: row, ordinal: Int(ordinal))
        recentRows = (recentRows.filter { $0 !== row } + [row]).suffix(3)
        return row
    }
    /// The page decides whom a wheel event belongs to and moves the row; what it can't know stays here.
    func wheelRows(_ event: LoomInputEvent, at p: CGPoint?) -> Bool {
        guard isLive, !isWorking, view.runtime.document.uses(.reveal) else { return false }
        flushPendingSync()
        let point = p.map { view.projectedPoint(fromView: $0) }, slide = liveSlide()
        let dx = Double(event.scrollingDeltaX), dy = Double(event.scrollingDeltaY)
        let sideways = event.eventMomentum.isEmpty && (event.eventPhase == .began || event.eventPhase == .changed && view.heldRowWheel != nil) && abs(dx) > abs(dy)
        func refused(_ side: CGFloat) -> Value { .bool(sideways && view.allowsRevealDirection?(side) == false) }
        let query: [Value] = [.string("rowWheel"), point.map { Value.double(Double($0.x)) } ?? .null, point.map { Value.double(Double($0.y)) } ?? .null,
            .double(dx), .double(dy), .int(Int(event.eventPhase.rawValue)), .int(Int(event.eventMomentum.rawValue)),
            .bool(view.requiresHorizontalRevealStart), .bool(view.isRevealScrollInverted), refused(-1), refused(1), .double(view.revealSampleClock()), slide.scroll, .double(slide.distance)]
        guard var reply = observe(query), let flags = reply.byte() else { return false }
        func has(_ bit: Int) -> Bool { flags & (1 << bit) != 0 }
        if has(3) { view.heldRowWheel = nil; view.revealScrollStarted() }
        if has(4), let p { view.heldRowWheel = LoomSwipeHeldEvent(event: event, point: p) }
        if has(5), let held = view.heldRowWheel { view.heldRowWheel = nil; view.replayRevealScroll(held) }
        if has(6) { view.heldRowWheel = nil }
        if has(1) { changeRows([.string("stepRows"), .double(frameTime)]) }
        if has(2) { view.claimRevealScroll(event) }
        return has(0)
    }
    func closeRows(animated: Bool, drops: Bool = false) {
        guard view.runtime.document.uses(.reveal) else { return }
        changeRows([.string("closeRows"), .double(frameTime), .bool(animated && !reducesMotion), .bool(drops)])
    }
    private func changeRows(_ command: [Value]) {
        guard !isWorking, let session = view.runtime.pageSession, session.handle === page, session.accept(command, reply: { _ in }) != nil else { return }
        surface = nil; noteRows(); view.updateIfPending(); sync(.update)
    }
    /// A press on the open row or its buttons is the page's to take, also while a field has the focus.
    func liesOnOpenRow(_ p: CGPoint) -> Bool {
        guard view.pageRow?.isActive == true else { return false }
        let point = view.projectedPoint(fromView: p), slide = liveSlide()
        var reply = answer([.string("onOpenRow"), .double(Double(point.x)), .double(Double(point.y)), slide.scroll, .double(slide.distance)], allowsPending: true, awake: true)
        return reply?.byte() == 1
    }
    private func noteRows() {
        guard var reply = observe([.string("openRow"), .bool(view.makeRevealIcon != nil)]), let flags = reply.byte(), flags & 1 != 0,
              let id = reply.text() else { view.pageRow = nil; view.dropRowIcons(); return }
        if flags & 16 != 0 { LoomSystemHapticPerformer().perform(.alignment, timing: .now) }
        if let session = view.runtime.pageSession, session.handle === page,
           let icons = LoomRevealIcon.buttons(&reply, view.makeRevealIcon, view.window?.loomRasterScale ?? 2, &view.rowIcons, &view.rowIconSerial),
           session.accept([.string("rowIcons"), .list(icons)]) != nil { surface = nil; sync(.update) }
        view.pageRow = (flags & 2 != 0, flags & 4 != 0, flags & 8 != 0, flags & 32 != 0, id)
    }
    /// The live views of a row follow its way to rest, which the page gives once, on the clock of its tracks.
    private func settleRowMedia() {
        guard !media.mounts.isEmpty || !settlingMedia.isEmpty else { return }
        var moving: [CALayer] = []
        if var reply = observe([.string("rowSettles")]) {
            while !reply.isAtEnd {
                guard let start = reply.double(), let duration = reply.double(), let count = reply.count() else { break }
                let offsets = (0..<count).compactMap { _ in reply.double() }
                guard offsets.count == count, let media = reply.count() else { break }
                for _ in 0..<media {
                    guard let key = reply.integer(8), let slot = mediaSlot(key), let native = view.nativeView(for: slot) else { continue }
                    native.wantsLayer = true
                    guard let layer = native.layer else { continue }
                    moving.append(layer)
                    if layer.animation(forKey: Self.settleKey)?.value(forKey: "loomStart") as? Double == start { continue }
                    let animation = CAKeyframeAnimation(keyPath: "position.x")
                    animation.values = offsets
                    animation.isAdditive = true
                    animation.duration = duration
                    animation.beginTime = layer.convertTime(CACurrentMediaTime() + start - Date().timeIntervalSince1970, from: nil)
                    animation.setValue(start, forKey: "loomStart")
                    layer.add(animation, forKey: Self.settleKey)
                }
            }
        }
        for layer in settlingMedia where !moving.contains(where: { $0 === layer }) { layer.removeAnimation(forKey: Self.settleKey) }
        settlingMedia = moving
    }
    private static let settleKey = "loom.reveal.nativePosition"
    private var settlingMedia: [CALayer] = []
    private func namedElement(_ target: UInt64) -> Element? {
        var found: Element?
        let node = Int32(truncatingIfNeeded: target >> 32), name = UInt32(truncatingIfNeeded: target)
        Self.forEachName(view.runtime.root, nodes: [node], where: { _ in true }) { if $1 == name { found = $0 } }
        return found
    }
    func slidePosition(_ pager: Element) -> LoomRustReader? { places.first { $0.element === pager }.flatMap { observe([.string("slidePosition"), .int($0.instance)]) } }
    func keepPage(_ index: Int, in pager: Element) {
        if let place = places.first(where: { $0.element === pager }), observe([.string("keepPage"), .int(place.instance), .int(index)]) != nil { surface = nil }
    }

    private(set) var pagerMeasures: Int?
    private func adoptPager(_ place: LoomRustPlace) {
        guard let pager = place.element, pager.isPager, var reader = observe([.string("pagerLayout"), .int(place.instance)]),
              let measures = reader.count(), let direction = reader.byte(), reader.count() == pager.pageCount,
              let selected = reader.count(), let kept = reader.count(), let frame = reader.rect() else { return }
        pagerMeasures = measures
        pager.adoptRustFrame(frame, direction: direction)
        pager.adoptPager(selected: selected - 1, keeping: kept - 1)
        for page in pager.layoutChildren {
            guard let flags = reader.byte(), let frame = reader.rect(), let proposal = reader.size() else { return }
            page.adoptRustFrame(frame, direction: flags, rendered: flags & 4 != 0, proposal: flags & 8 == 0 ? proposal : nil)
        }
    }

    func pager(at point: CGPoint) -> Element? {
        guard var reply = hits("hitPager", at: point), let hit = reply.count(),
              let pager = places.first(where: { $0.instance == hit })?.element, pager.isPager, pager.pageCount > 1 else { return nil }
        return pager
    }
    func wheelHit(_ p: CGPoint?, horizontal: Bool, bouncing: Bool) -> Element? {
        guard let page, !places.isEmpty, var reply = page.observe([.string("wheelHit"), p.map { .double($0.x) } ?? .null, p.map { .double($0.y) } ?? .null, .bool(horizontal), .bool(bouncing)] + slideArgs),
              let hit = reply.count(), reply.isAtEnd else { return nil }
        return places.first { $0.instance == hit }?.element
    }
    var hasScrolls: Bool { !places.isEmpty }
    func displayFrame(_ e: Element) -> CGRect? {
        if e === openingAnchor || e.renderObject is LoomRowReference { return e.frame }
        guard isLive, !isWorking, view.rustDeferredLayout else { return nil }
        if e.kind.isScroll { return shownFrame(of: e) }
        if e.parent == nil, let id = lentIdentity(e) {
            return page?.readFrame([.string("rect"), .int(Int(truncatingIfNeeded: id))])
        }
        return address(e).flatMap { page?.readFrame([.string("rect")] + $0) }
    }
    func shownFrame(of e: Element) -> CGRect? {
        guard let page, let place = places.first(where: { $0.element === e }) else { return nil }
        return page.readFrame([.string("scrollFrame"), .int(place.instance)] + slideArgs)
    }
    func jumpLayers(_ e: Element) -> [CALayer] {
        guard let page, let place = places.first(where: { $0.element === e }) else { return [] }
        return display.layers(page: page.id, node: .max, ordinal: UInt32(place.instance))
    }
    var hasJumps: Bool { !jumps.isEmpty }
    var handle: LoomRustHandle? { isWorking ? nil : page }
    var scrollSlide: (scroll: Int?, distance: Double) { (slid, Double(shown)) }
    func scrollElement(_ instance: Int) -> Element? { places.first { $0.instance == instance }?.element }
    func instance(of e: Element) -> Int? { places.first { $0.element === e }?.instance }
    func jumpLayer(_ e: Element) -> CALayer? { jumps[ObjectIdentifier(e)]?.layers.first }
    func jump(_ e: Element, stop: Bool = false) -> (value: Double, remaining: Double)? {
        let id = ObjectIdentifier(e)
        guard let (a, layers) = jumps[id] else { return nil }
        let residual = layers.first.flatMap { l in l.presentation().map { $0.position.y - l.position.y } } ?? (a.fromValue as? NSValue)?.pointValue.y ?? 0
        let remaining = a.beginTime + a.duration - CACurrentMediaTime(), active = remaining > 0 && residual.isFinite
        if stop || !active { clearJump(id) }
        return active ? (Double(view.restingScrollOffset(of: e) - residual), remaining) : nil
    }
    private func clearJump(_ id: ObjectIdentifier) { jumps.removeValue(forKey: id)?.layers.forEach { $0.removeAnimation(forKey: "loom.scroll.jump") } }
    func installJump(_ e: Element, _ displacement: CGFloat, _ duration: Double, _ timing: LoomTiming?) {
        let id = ObjectIdentifier(e), a = ScrollLayer.flight(displacement, CACurrentMediaTime(), duration, timing, LoomScrollMotionPlan.resolvedScreenRate(view.screenRate))
        jumps[id] = (a, []); flyScrolls(); view.notePinnedRowsRendered()
        view.scheduleScrollCompletion(duration) { [weak self, weak a] in if let self, let a, self.jumps[id]?.animation === a { self.clearJump(id) } }
    }
    private func flyScrolls() {
        guard isLive, !jumps.isEmpty, let page else { return }
        for place in places {
            guard let e = place.element, let (a, old) = jumps[ObjectIdentifier(e)] else { continue }
            let layers = display.layers(page: page.id, node: .max, ordinal: UInt32(place.instance))
            for layer in old where !layers.contains(layer) { layer.removeAnimation(forKey: "loom.scroll.jump") }
            for layer in layers where layer.animation(forKey: "loom.scroll.jump") == nil { layer.add(a, forKey: "loom.scroll.jump") }
            jumps[ObjectIdentifier(e)] = (a, layers)
        }
    }

    private func forEachName(where isWanted: (Element) -> Bool, _ body: (Element, UInt32) -> Void) {
        let wanted = Set(view.runtime.elements(isWanted).keys)
        if !wanted.isEmpty { Self.forEachName(view.runtime.root, nodes: wanted, where: isWanted, body) }
    }

    fileprivate static func forEachName(_ root: Element, nodes: Set<Int32>? = nil, where isWanted: (Element) -> Bool, _ body: (Element, UInt32) -> Void) {
        var seen: [UInt64: UInt32] = [:]
        func visit(_ element: Element, _ outer: UInt32) {
            let row = outer != 0 ? outer : element.parent?.kind == .forEach ? UInt32(truncatingIfNeeded: (element.locals.last?.asInt ?? -1) + 1) : 0
            if nodes?.contains(element.node) != false {
                let name = row << 12, key = UInt64(UInt32(bitPattern: element.node)) << 32 | UInt64(name)
                let place = seen[key, default: 0]
                seen[key] = place + 1
                if isWanted(element) { body(element, name | place & 4095) }
            }
            element.children.forEach { visit($0, row) }
        }
        visit(root, 0)
    }

    private(set) var questions = 0
    func observe(_ command: [Value]) -> LoomRustReader? { questions += 1; return page?.observe(command) }

    func pinScroll(_ selected: Int?) -> LoomRustPlace? {
        let target = selected ?? slid
        return places.first { $0.instance == target && $0.element?.kind == .scroll }
            ?? places.first { $0.element?.kind == .scroll && $0.element?.isInactiveAlternative == false }
    }

    func refreshPins(_ plugin: LoomRowPins) {
        guard isLive, !isWorking, let session = view.runtime.pageSession, session.handle === page else { return }
        if session.dirty { return show(.update, swift: 0) }
        guard let pins = plugin.prepare() else { return }
        guard session.render(surfaceValues(currentSurface()), [], pins: pins) else { return fail("pins", reason) }
        if pins.deadline < deadline {
            deadline = pins.deadline
            if clock == nil { cleanup = cleanupTimer(deadline) { [weak self] in self?.tick() } }
            schedule()
        }
        guard pins.changed || plugin.transition != nil || plugin.glide == nil && !plugin.follower.isEmpty else { return }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        plugin.show(on: display, rebind: pins.reset)
        CATransaction.commit()
        if !view.renderer.playingHosts.isEmpty { view.scheduleInlinePlayback() }
        if !mediaPins.isEmpty { mediaStale = true; _ = placeMediaSlots() }
        view.pluginMovedLayers()
    }

    private var moveLayers: [UInt64: [CALayer]] = [:]
    private var capturedMoves = false

    func captureMoves(_ event: [Value]) {
        guard isLive, view.rustDeferredLayout, view.fadesOffscreenListMoves || view.listMoveBackdrop != nil, view.structuralAnimation > 0, event.count == 5, case let .list(ops) = event[4], let page else { return }
        let keys = ops.compactMap { op -> Value? in
            if case let .list(fields) = op, fields.count >= 2, fields[0] == .int(4) { fields[1] } else { nil }
        }
        guard !keys.isEmpty else { return }
        if shown != 0 { surface = nil; sync(.scroll) }
        guard var reply = observe([.string("captureMoves"), event[1], event[2], .list(keys), .bool(false)]) else { return }
        while let index = reply.count(), let id = reply.integer(8) {
            if moveLayers[id] == nil { moveLayers[id] = display.layers(page: page.id, node: .max, ordinal: UInt32(index)) }
        }
        capturedMoves = true
    }

    private func prepareMoves() -> () -> Void {
        guard capturedMoves, let page else { return {} }
        capturedMoves = false
        defer { moveLayers.removeAll(keepingCapacity: true) }
        guard var reply = observe([.string("presentMoves"), .bool(false), .bool(view.fadesOffscreenListMoves)]) else { return {} }
        let duration = view.structuralAnimation
        guard duration > 0 else { return {} }
        let curve = LoomCurve(kind: .timing("easeOut"), duration: duration, delay: 0)
        var ghosts: [(CALayer, CGRect)] = [], motion: [(UInt8, UInt32, CGFloat)] = []
        while let flags = reply.byte(), let id = reply.integer(8), let next = reply.integer(4), let shift = reply.double(), let clip = reply.rect() {
            if flags & 1 != 0 {
                for layer in moveLayers[id] ?? [] where layer.superlayer != nil {
                    guard let ghost = LoomLayerCopy(layer, presentation: false, drawsMissingContents: false)?.make() else { continue }
                    ghost.frame = layer.convert(layer.bounds, to: root).offsetBy(dx: -clip.minX, dy: -clip.minY)
                    ghosts.append((ghost, clip))
                }
            }
            if next < UInt32.max { motion.append((flags, UInt32(next), shift)) }
        }
        return {
            var below: CALayer = self.root
            for (ghost, clip) in ghosts {
                let host = CALayer()
                host.frame = clip; host.masksToBounds = true; host.addSublayer(ghost)
                self.root.superlayer?.insertSublayer(host, above: below)
                below = host
                CATransaction.begin(); CATransaction.setCompletionBlock { host.removeFromSuperlayer() }
                host.opacity = 0; host.add(CABasicAnimation("opacity", from: Float(1), to: Float(0), seconds: duration), forKey: "retire"); CATransaction.commit()
            }
            for (flags, next, shift) in motion {
                let layers = self.display.layers(page: page.id, node: .max, ordinal: next)
                for layer in layers {
                    if flags & 2 != 0 { layer.fadeInListMove(curve: curve) }
                    if flags & 4 != 0 {
                        let position = layer.position
                        self.view.renderer.addResidual(layer, from: flags & 16 != 0 ? CGPoint(x: position.x + shift, y: position.y) : CGPoint(x: position.x, y: position.y + shift), to: position, oldSize: layer.bounds.size, newSize: layer.bounds.size, curve: curve)
                    }
                }
                if flags & 8 != 0 { self.view.liftListMoves(layers) }
            }
        }
    }

    func movePin(_ id: UInt64, _ move: LoomPinLayers.Movement, shift: CGFloat, plugin: LoomRowPins) {
        if !view.rustDeferredLayout, let element = view.runtime.projectedElement(instance: id) {
            view.refreshTransform(element)
            if !view.rustScrollSurface, let layer = element.renderObject as? CALayer { plugin.apply(move, to: layer, shift: shift) }
        }
        for (key, control) in view.natives where mediaPins[key] == id {
            if let layer = control.view.layer { plugin.apply(move, to: layer, shift: shift) }
        }
    }

    func ownsSpoken(_ item: LoomSpokenItem) -> Bool { isLive && view.ownsSpoken(item) }
    func spokenRect(_ item: LoomSpokenItem, clipped: Bool, part: CGRect? = nil) -> CGRect? {
        guard ownsSpoken(item), view.isCurrent(item) else { return nil }
        return item.rect(clipped: clipped, in: view.visibleRect, part: part)
    }
    func spokenBounds(_ item: LoomSpokenItem, clipped: Bool, part: CGRect? = nil) -> CGRect {
        guard let window = view.window, let r = spokenRect(item, clipped: clipped, part: part) else { return .zero }
        return window.convertToScreen(view.convert(r, to: nil))
    }

    private var spokenItems: [UInt64: Element] = [:]
    private func inputTarget(node: Int, index: Int, identity: UInt64, keeping previous: Element?) -> Element? {
        guard var reply = observe([.string("inputTarget"), .int(index), .int(Int(truncatingIfNeeded: identity))]) else { return nil }
        return view.readTarget(&reply, node: node, keeping: previous)
    }
    private var inspected: [UInt64: (container: String, target: LentRow)] = [:]
    func inspect(_ details: Bool, in container: String? = nil, _ visit: (Element, Int, String) -> Bool) {
        if view.runtime.hasPendingChanges { view.updateNow() }
        if container != nil { inspected = inspected.filter { $0.value.target.row != nil } }
        view.runtime.document.inspect(details, { answer($0 + (container.map { [.string($0)] } ?? []), geometry: true, allowsPending: true) },
                                      keeping: { inspected[$0].flatMap { $0.container == container ? $0.target.row : nil } }) { identity, element, depth, path in
            if let container { inspected[identity] = (container, LentRow(row: element)) }
            if let active = view.activeElement, active.node == element.node, !element.style.id.isEmpty, active.style.id == element.style.id { return visit(active, depth, path) }
            return visit(element, depth, path)
        }
    }

    typealias SpokenRow = (Element, Int, LoomAccessibilityInfo, LoomSpokenItem, [LoomSpokenSegment], [LoomAccessibilityElement.Link])
    func spokenRows(at point: CGPoint?, sensitive: Bool) -> (rows: [SpokenRow], hit: Int)? {
        flushPendingSync()
        guard isLive, let page else { return nil }
        var lent: [UInt64: Element] = [:]
        let tree = view.spokenRows(of: page, shown: shown, slide: slid, sensitive, at: point, focus: tabFocus) { node, index, identity in
            let placed = media.mounts[identity]?.element ?? drawn[identity << 8 | UInt64(LoomMacResource.media.rawValue)]?.elements.first ?? fieldOwner(identity) ?? places.first { $0.instance == index }?.element
            guard let item = placed ?? inputTarget(node: node, index: index, identity: identity, keeping: spokenItems[identity]) else { return nil }
            let needsBox = item.kind == .text && (item.style.onTextAction != nil || view.usesAccessibilityLinkFrames || LoomHostText.id(item.style.spans) != nil)
            let element = needsBox ? text(identity: identity) ?? item : item
            if element !== placed { lent[identity] = element }
            return element
        }
        if tree != nil { spokenItems = lent }
        return tree
    }

    func textMorph(of element: Element) -> TextMorph? {
        guard isLive, let page else { return nil }
        var ordinal = lentRows.values.first(where: { $0.row === element })?.ordinal
        if ordinal == nil {
            forEachName(where: { $0 === element }) { _, name in ordinal = Int(name) }
        }
        guard let ordinal, let layer = display.anchor(page: page.id, node: UInt32(bitPattern: element.node), ordinal: UInt32(ordinal)),
              let media = LoomMacKeptMedia(layer) as? LoomMorphingText else { return nil }
        return media.morph
    }

    func showSelection() {
        var found: CALayer?
        if isLive, let page, let element = view.activeTextSelection?.element {
            if let id = textTargets.first(where: { $0.value.element === element })?.key {
                guard text(identity: id) === element, let name = textTargets[id]?.ordinal else { view.clearTextSelection(); return }
                found = display.anchor(page: page.id, node: UInt32(bitPattern: element.node), ordinal: name)
            } else {
                forEachName(where: { $0 === element }) { found = display.anchor(page: page.id, node: UInt32(bitPattern: $0.node), ordinal: $1) }
            }
        }
        guard let letters = found, let parent = letters.superlayer, let (element, range) = view.activeTextSelection, let box = view.textBox(element), let path = box.selectionPath(range) else {
            selectionMark.removeFromSuperlayer()
            return
        }
        let origin = TextLayer.origin(box, bounds: CGRect(origin: .zero, size: letters.bounds.size), inset: Insets(), align: element.style.textAlign)
        LoomLayerTransaction.begin(animated: false); defer { LoomLayerTransaction.commit() }
        let content = letters.sublayers?.first { $0 !== selectionMark }, plane = content == nil ? parent : letters
        selectionMark.position = content == nil ? CGPoint(x: letters.position.x + origin.x, y: letters.position.y + origin.y) : origin
        selectionMark.contentsScale = view.themeScale
        selectionMark.path = path
        selectionMark.fillColor = view.selectionColor(for: element)
        if selectionMark.superlayer !== plane { plane.insertSublayer(selectionMark, below: content ?? letters) }
        let moves = (content == nil ? letters.animationKeys() ?? [] : []).filter { (letters.animation(forKey: $0) as? CAPropertyAnimation)?.isAdditive == true }
        for key in selectionMark.animationKeys() ?? [] where !moves.contains(key) { selectionMark.removeAnimation(forKey: key) }
        for key in moves where selectionMark.animation(forKey: key) == nil { letters.animation(forKey: key).map { selectionMark.add($0, forKey: key) } }
    }

    func isScrolling(_ element: Element) -> Bool { places.contains { $0.element === element } }

    func lastLayer(of element: Element) -> CALayer? {
        guard let page, let place = places.first(where: { $0.element === element }) else { return nil }
        return display.anchor(page: page.id, node: .max, ordinal: UInt32(place.instance))
    }

    private func detachRoute(_ index: Int) {
        for isForeground in [false, true] { display.root(route: UInt(index), isForeground: isForeground).removeFromSuperlayer() }
        hosted[index].host?.shownBySwift.forEach { $0.opacity = $0.opacityInSwift }
    }

    private func showRoutes() {
        for (index, route) in hosted.enumerated() {
            guard let host = route.host, let layer = host.layer else { continue }
            let shown = host.shownBySwift
            for isForeground in [false, true] {
                let root = display.root(route: UInt(index), isForeground: isForeground)
                if root.superlayer !== layer {
                    if let last = shown.last { layer.insertSublayer(root, above: last) } else { layer.insertSublayer(root, at: 0) }
                }
                root.position = CGPoint(x: -route.origin.x, y: -route.origin.y)
                root.zPosition = isForeground ? 1 : 0
            }
            shown.forEach { $0.opacity = 0 }
        }
    }

    private func fail(_ stage: String, _ detail: String?) {
        view.runtime.onPagePresentation?(false)
        LoomRustFallbacks.note(view.runtime.document.rustSignature, stage: stage, reason: detail ?? "unknown")
        if isLive, view.refuseSwift("page." + stage) { opening = nil; return }
        hasFailed = true; stop(); view.restRows(false)
    }

    func stop() {
        forgetMediaSlots()
        liftHost?.removeFromSuperview()
        liftHost = nil
        view.rowPins?.layers.removeAll()
        placeFields(inRust: false)
        moveLayers.removeAll(); capturedMoves = false
        hasRowDrag = false
        page = nil; isLive = false; view.scrollIndex.live = nil; view.pageRow = nil; view.heldRowWheel = nil; view.dropRowIcons()
        root.removeFromSuperlayer(); display.lowerRoot.removeFromSuperlayer(); display.upperRoot.removeFromSuperlayer()
        LoomLayerTransaction.still { hosted.indices.forEach(detachRoute); paintSwift(opacity: 1) }; hosted = []
        if observing, let commitObserver { observing = false; CFRunLoopRemoveObserver(CFRunLoopGetMain(), commitObserver, .commonModes) }
        cleanup = nil; stopFrames?(); stopFrames = nil
        drawn.values.forEach(clear); drawn.removeAll(); thumbLenses.drop(all: true)
        if !view.spriteViews.isEmpty { view.syncSprites() }
        returnHostedLayers()
        view.runtime.pageSession?.stopPageRows()
        showSelection()
        view.placeFocusRing()
        scrollBars.leave()
    }

    private func returnHostedLayers() {
        for element in view.runtime.elements({ $0.kind == .media }).values.joined() {
            guard let own = element.renderObject as? LoomLayer, let hosted = own.hosted?.layer, hosted.superlayer !== own else { continue }
            own.insertSublayer(hosted, at: 0)
        }
    }

    private func clear(_ old: Drawn) {
        if old.elements.first?.kind == .particles { sprites[ObjectIdentifier(old.layer)] = nil }
        if let image = old.elements.first?.renderObject as? ImageLayer { image.endRequest(); image.postponed = nil; return }
        if let layer = old.layer as? FieldLayer, let e = layer.owner, layer.hosted == nil {
            let key = ObjectIdentifier(e)
            if let ink = e.renderObject as? LoomKeyFieldLayer {
                if ink.superlayer === layer {
                    if let field = ink as? CodeFieldLayer { field.reset(); view.renderer.codeFieldsCount -= 1 }
                    if let field = ink as? KeyEntryLayer { field.reset(); view.renderer.keyEntriesCount -= 1 }
                    if let field = ink as? TimePickerLayer { field.reset(); view.renderer.timePickersCount -= 1 }
                    ink.removeFromSuperlayer(); ink.owner = nil; e.renderObject = nil
                }
            } else if e.renderObject === layer { e.renderObject = nil }
            fieldLayers[key] = nil; view.controlElements[key] = nil; layer.owner = nil; inputsChanged = true
            return
        }
        guard let layer = old.layer as? LoomLayer else { return }
        if layer.shader != nil { return layer.endShading() }
        if let group = layer.surface?.glassGroup { return view.renderer.recycleGlassGroup(group) }
        if old.elements.isEmpty { view.renderer.applyBackdropSurface(layer, LoomBackdropStyle(Style())) } else { view.renderer.unhost(layer) }
    }

    let thumbLenses = LoomThumbLenses()

    private func forgetRemoved() {
        thumbLenses.drop(all: false)
        for (id, old) in drawn {
            if old.layer.superlayer == nil { clear(old); drawn[id] = nil; continue }
            guard let layer = old.layer as? LoomLayer, let group = layer.surface?.glassGroup else { continue }
            view.renderer.reconcileGlassMembers(group)
            view.renderer.mountBlendingGlassTier(layer)
            view.renderer.placeGlassGroup(group)
        }
    }

    var laidOutSize: CGSize? { isLive ? surface?.size : nil }
    func backingChanged() { resources &+= 1 }
    func surfaceChanged() { if isLive && waiting == nil { sync(.surface) } }
    func flushPendingSync(retiring duration: Double = 0) {
        guard let waiting, waiting.reason != .surface || !view.runtime.hasPendingChanges else { return }
        if duration.isFinite && duration > 0 { display.removalDuration = duration }
        show(waiting.reason, swift: waiting.swift)
        if duration > 0 { display.removalDuration = 0 }
    }

    func sync(_ reason: LoomRustTimes.Reason, swift: Double = 0) {
        guard !isWorking, Thread.isMainThread else { return }
        let attached = view.window != nil
        guard isLive, reason != .open, reason != .theme, attached ? root.superlayer != nil : reason != .scroll else { return show(reason, swift: swift) }
        if attached, waiting == nil { showAfterCommit() }
        waiting = (reason, swift + (waiting?.swift ?? 0))
    }

    func showRoutesAgain() {
        guard isLive else { return }
        routesChanged = true; mediaStale = true; media.invalidate()
        let kept = Set(view.presentationRoutes.values.compactMap { $0.host.map(ObjectIdentifier.init) })
        let hasLanded = hosted.contains { route in route.host.map { !kept.contains(ObjectIdentifier($0)) } ?? true }
        if hasLanded, !isWorking, Thread.isMainThread, view.window != nil { show(.update, swift: 0) } else { sync(.update) }
    }

    func enterWindow() { if let waiting { self.waiting = nil; sync(waiting.reason, swift: waiting.swift) } }

    private func showAfterCommit() {
        let observer = commitObserver ?? CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity([.beforeWaiting, .exit]).rawValue, true, 1_999_950) { [weak self] _, _ in self?.flushPendingSync() }
        commitObserver = observer
        if let observer, !observing { observing = true; CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes) }
    }

    #if DEBUG
    private static let logsRows = ProcessInfo.processInfo.environment["TG_RUST_UI_LOG"] != nil
    private(set) var lentValues = 0
    private var emptyRows = Set<UInt64>()
    #endif
    private func show(_ reason: LoomRustTimes.Reason, swift: Double) {
        guard !isWorking, !view.bounds.isEmpty || reason == .input else { return }
        let raises = view.aboveNativesInScrolls && (view.mediaFollowsScroll || view.hostedViewsFollowScroll)
        if display.raisesInScrolls != raises { display.raisesInScrolls = raises; mediaStale = true; media.invalidate(); routesChanged = true }
        waiting = nil
        stepped = frameTime
        if observing, let commitObserver { observing = false; CFRunLoopRemoveObserver(CFRunLoopGetMain(), commitObserver, .commonModes) }
        isWorking = true
        defer {
            isWorking = false
            if isLive, let root = display.liftRoot {
                let host = liftHost ?? view.raisedLayerHost(forLift: true)
                if host !== liftHost { liftHost = host; view.addSubview(host) }
                if root.superlayer !== host.content { host.content.addSublayer(root) }
                host.fit(view.bounds); root.frame = view.bounds; mediaStale = true
            } else if let liftHost {
                liftHost.removeFromSuperview(); self.liftHost = nil; mediaStale = true
            }
            if isLive, view.runtime.hasLazyRowResources { view.runtime.pageSession?.retirePageRows() }
            if isLive, view.rustDeferredLayout {
                if let blocker = view.rustNativeBlocker ?? (placeMediaSlots() ? nil : "native.mediaFrame") { view.wakeSwiftLayout(reason: blocker) }
                playRowTracks()
            }
            let deferred = isLive && view.rustDeferredLayout
            if deferred, !view.keyframeMirrors.isEmpty, !view.runtime.hasPendingChanges { view.syncKeyframeMirrors(resolve: keyframes(of:)) }
            if deferred, pinTable == nil, !view.rowPinFollowers.isEmpty { view.notePinnedRowsRendered() }
            if isLive, view.runtime.document.uses(.onDrop, .onDropHover), var targets = observe([.string("takesDrops")]) {
                view.runtime.dropTargets = targets.byte() == 1
                if view.runtime.dropTargets { view.registerDropTypesIfNeeded() }
                if deferred { view.syncDropShield() }
            }
            if deferred, !view.interactionHidden.isEmpty { view.applyInteractionHidden() }
            if isLive, hasUpperPlane || deferred && view.dropShield != nil { raisePlane() }
            else if deferred, view.raisedView != nil, !view.runtime.dropTargets { view.syncRaisedView(animation: 0) }
            if isLive { view.refreshParticlePlayback() }
            if isLive, view.rustDeferredLayout, view.hasTooltips, !view.isLiveResizing { view.syncTooltips() }
            if let page, let physics = view.plugins.first(where: { $0 is LoomPage2D }) as? LoomPage2D, physics.usesPageScene,
               !physics.pagePhysicsEvents.isEmpty, case let .list(notes) = sceneCall("p2d.events", physics.pagePhysicsEvents, false) {
                for note in notes where self.page === page {
                    guard case let .list(args) = note, case let .string(name)? = args.first else { continue }
                    _ = view.handle(name, Array(args.dropFirst()))
                }
            }
            if sceneTick > 0 { let dt = sceneTick; sceneTick = 0; view.handleTick(dt) }
            if !slipped.isEmpty {
                let moved = slipped; slipped = []
                for scroll in moved {
                    if view.rustDeferredLayout || view.natives.isEmpty { view.reportScroll(scroll, now: false) } else { view.applyScroll(scroll) }
                }
            }
            if isLive, reason == .update, view.usesAccessibilityRowProxy != nil {
                for (id, ax) in view.accessibilityElements {
                    guard let item = ax.rustItem, let row = ax.element, view.wantsAccessibilityRowProxy(row), !item.sized || !view.ownsSpoken(item) || item.revision != drawnRevision else { continue }
                    view.accessibilityElements[id] = nil; spokenItems[item.identity] = nil
                    lentRows[item.identity] = nil; retiredSpoken.add(row)
                }
            }
            if isLive, let pending = view.pendingReveal {
                if pending.waitingForLazyRows, let previous = pending.listRevisions, previous != revealLists() { view.recheckPendingMinimalReveal() }
                view.schedulePendingReveal()
            }
            if isLive, reason != .scroll, view.pageRow != nil || !settlingMedia.isEmpty {
                noteRows()
                if !view.isTrackingReveal || reason == .motion || !settlingMedia.isEmpty { settleRowMedia() }
            }
            if contentResized { contentResized = false; if isLive, view.rustDeferredLayout, reason != .open { view.onUpdate?(view.metrics) } }
            if !afterWork.isEmpty { let after = afterWork; afterWork = []; after.forEach { $0() } }
            if isLive, view.lineFieldControls > 0, reason != .scroll, reason != .motion { view.syncLineFields() }
        }
        let opened = page != nil, start = CACurrentMediaTime()
        LoomMacDisplay.performFrame { TextRasterizer.shared.beginSync(); self.present(); self.flyScrolls(); self.placeFills(); self.showSelection(); self.view.placeFocusRing(); if self.isLive { self.scrollBars.show(afterStep: self.hasStepped); self.hasStepped = false }; TextRasterizer.shared.endSync() }
        finishShaders()
        if !pendingTextRasters.isEmpty { pendingTextRasters.forEach { $0() }; pendingTextRasters.removeAll() }
        let spent = (CACurrentMediaTime() - start) * 1000
        LoomRustTimes.spent += spent
        if isLive, view.rustDeferredLayout, view.runtime.hasBusy { view.syncBusyAnnouncement() }
        if isLive { LoomRustTimes.note(view.runtime.document, opened ? reason : .open, swift: swift, rust: spent) }
        #if DEBUG
        let runtime = view.runtime
        guard Self.logsRows, isLive, runtime.hasLazyRowResources, !isMoving, deadline > frameTime + 1.0 / 30, let page, let host = view.layer else { return }
        var gaps = Set<UInt64>()
        for list in runtime.lazyForEaches where !list.isLazyGrid && runtime.hasLazyRowResources(for: list) {
            guard let (scroll, top) = list.verticalListPlace, let rows = list.lazyRows, !rows.isEmpty, list.rowOffsets.count == rows.count else { continue }
            let area = view.rect(of: scroll), offset = scroll.scrollPosition - scroll.overscroll - top
            let first = list.row(before: offset), node = UInt32(bitPattern: list.node)
            for i in first ..< max(first, list.rowOffsets.prefixEnd { $0 < offset + area.height }) where list.rowHeightList.indices.contains(i) {
                let box = CGRect(x: area.minX, y: area.minY + list.rowOffsets[i] - offset, width: area.width, height: list.rowHeightList[i])
                guard !box.isEmpty, area.contains(box), view.bounds.contains(box) else { continue }
                func paints(_ layer: CALayer) -> Bool {
                    guard !layer.isHidden, layer.opacity > 0.01 else { return false }
                    if layer.contents != nil || (layer.backgroundColor?.alpha ?? 0) > 0 || layer is CAShapeLayer || layer is CAGradientLayer,
                       box.intersects(layer.convert(layer.bounds, to: host)) { return true }
                    return layer.sublayers?.contains(where: paints) == true
                }
                let ordinal = UInt32(truncatingIfNeeded: i + 1) << 12, layers = display.layers(page: page.id, node: node, ordinal: ordinal)
                let visible = layers.filter { sequence(first: $0, next: \.superlayer).allSatisfy { !$0.isHidden && $0.opacity > 0.01 } && isShown($0) }
                guard !visible.contains(where: paints) else { continue }
                let id = UInt64(node) << 32 | UInt64(ordinal)
                gaps.insert(id)
                guard !emptyRows.contains(id) else { continue }
                let kind: String
                switch rows[i].flatMap(runtime.rowKey(of:)) { case .int?: kind = "int"; case .string?: kind = "string"; case nil: kind = "none"; default: kind = "other" }
                let why = rows[i] == nil ? "unrealized" : layers.isEmpty ? "no layers" : visible.isEmpty ? "hidden" : "no paint in bounds"
                LoomRustFallbacks.write("empty-row", runtime.document.rustSignature, "key=\(kind) node=\(node) row=\(i)", why)
            }
        }
        emptyRows = gaps
        #endif
    }

    private func onlyScrolls(_ nextSurface: Surface) -> Bool {
        guard isLive, !routesChanged, !view.runtime.document.hasScrollPaths, nextSurface == surface else { return false }
        let deferred = view.rustDeferredLayout
        let moves = places.compactMap { place in
            deferred || place.element?.rendered != false || place.element?.isInactiveAlternative != true ? LoomMacSlideMove(distance: Double(place.distance(deferred: deferred) ?? .nan), bounce: Double(place.bounce),
                scroll: UInt32(place.instance), missing: !deferred && place.row != nil && place.rows == nil, vertical: place.element?.kind == .scroll) : nil
        }
        guard let turned = slide(moves, from: shown), !turned.render else { return false }
        let distance = CGFloat(turned.distance); drawnRevision = turned.revision
        if turned.slid {
            (slid, shown) = (Int(turned.scroll), distance)
            placeHostedLayers()
        }
        guard turned.due || deadline <= stepped else { return true }
        (self.surface, stepped) = (nextSurface, frameTime)
        guard step([]), let page, let scrolls = readMotion(), renumber(scrolls) else { return false }
        switch display.present(page: page.id, scale: view.themeScale) {
        case .fallback: return false
        case .changed:
            hasStepped = true
            if let slid, distance != 0, slide([LoomMacSlideMove(distance: turned.distance, bounce: 0, scroll: UInt32(slid), missing: false, vertical: true)], from: .nan)?.slid != true { return false }
            forgetRemoved(); placeHostedLayers(); view.invalidateRenderedText()
            if deferred { playRowTracks() }
            LoomShaders.refreshElementInputs(after: view.renderer)
        default: break
        }
        if !view.renderer.createdSincePause.isEmpty { view.syncInactivePause() }
        schedule(); return true
    }

    private func renumber(_ scrolls: [LoomRustScroll]) -> Bool {
        guard scrolls.count == places.count, zip(scrolls, places).allSatisfy({ $0.node == $1.element?.node && $0.content == $1.content && $0.size == $1.size }) else { return false }
        let index = slid.flatMap { slid in places.firstIndex { $0.instance == slid } }
        for (at, scroll) in scrolls.enumerated() { places[at].instance = scroll.instance }
        if let index { slid = places[index].instance }
        if view.rustDeferredLayout, view.runtime.hasPagers { places.forEach(adoptPager) }
        return true
    }

    private func showBounce() {
        guard let place = places.first(where: { abs($0.bounce) > 0.01 }),
              let turned = slide([LoomMacSlideMove(distance: Double(place.bounce), bounce: Double(place.bounce), scroll: UInt32(place.instance), missing: false, vertical: true)], from: .nan), turned.slid else { return }
        (slid, shown) = (place.instance, CGFloat(turned.distance))
    }

    private func slide(_ moves: [LoomMacSlideMove], from shown: CGFloat) -> LoomMacSlideTurn? { page.map { display.slide(page: $0.id, moves: moves, count: UInt(moves.count), slid: slid.map(UInt32.init) ?? .max, shown: Double(shown), scale: view.themeScale, now: frameTime) } }
    private func settleSlide() { if shown != 0 { surface = nil; sync(.scroll); flushPendingSync() } }
    func answer(_ request: [Value], geometry: Bool = false, allowsPending: Bool = false, awake: Bool = false) -> LoomRustReader? {
        guard isLive, !isWorking, Self.isOn, awake || view.rustDeferredLayout, allowsPending || !view.runtime.hasPendingChanges else { return nil }
        flushPendingSync(); if geometry { settleSlide() }
        return isLive && (!geometry || shown == 0) ? observe(request) : nil
    }

    func contextMenu(at point: CGPoint, event: NSEvent, tryText: Bool = true) -> Bool? {
        let p = view.projectedPoint(fromView: point), text = tryText && view.textMenu != nil, slide = liveSlide()
        guard isLive, !isWorking, var r = observe([.string("pageMenu"), .double(p.x), .double(p.y), .bool(text), slide.scroll, .double(slide.distance)]), let kind = r.byte() else { return nil }
        if kind == 0 { return false }
        if kind == 1, text {
            if let hit = self.text(at: p), !hit.element.opensMenu, view.openTextMenu(hit.element, event: event, at: point) { return true }
            return contextMenu(at: point, event: event, tryText: false)
        }
        if kind == 3 {
            view.menuEvent = event; defer { view.menuEvent = nil }
            return pointer(15, at: point, window: event.locationInWindow, flags: event.modifierFlags.rawValue, extra: []) != nil
        }
        guard kind == 2, let identity = r.integer(8), let node = r.count(), let x = r.double(), let y = r.double(), let frame = r.rect(),
              let segment = r.integer(8), let target = view.readTarget(&r, node: node), target.style.onMenu != nil else { return nil }
        target.adoptSlot(frame, under: nil)
        let previous = openingTarget
        openingTarget = (target.kind == .text ? self.text(identity: identity) ?? target : target, identity); defer { openingTarget = previous }
        return view.openMenu(target, event: event, local: CGPoint(x: x, y: y), segment: Int(truncatingIfNeeded: segment))
    }

    private func readSegments(_ query: [Value]) -> (frame: CGRect, slots: [CGRect])? {
        if view.runtime.hasPendingChanges { view.updateNow() }
        guard var r = answer(query, geometry: true), let frame = r.rect(), let slots = r.items(minimum: 32, { $0.rect() }), r.isAtEnd else { return nil }
        return (frame, slots)
    }
    func segmentFrames(id: String) -> [CGRect]? { readSegments([.string("segmentSlots"), .string(id)])?.slots }
    private func address(_ e: Element) -> [Value]? {
        var found: [Value]?
        Self.forEachName(view.runtime.root, nodes: [e.node], where: { $0 === e }) { found = [.int(Int($0.node)), .int(Int($1))] }
        return found
    }
    private(set) weak var tabTarget: Element?
    private(set) var tabFocus: UInt64?
    func trackFocus(_ target: Element?, identity: UInt64?) {
        guard let target, let id = identity ?? lentIdentity(target) else { (tabTarget, tabFocus) = (nil, nil); return }
        (tabTarget, tabFocus) = (target, id)
    }
    func tabRing() -> (frame: CGRect, radius: CGFloat)? {
        guard let tabTarget, let identity = keyIdentity(tabTarget) else { return nil }
        let offset = liveSlide()
        guard var r = observe([.string("tabRing"), identity, offset.scroll, .double(offset.distance)]), let index = r.count() else { return nil }
        guard index != UInt32.max else { view.focus(nil); return nil }
        guard let frame = r.rect(), let radius = r.double() else { return nil }
        return (frame, CGFloat(radius))
    }
    func keyIdentity(_ e: Element) -> Value? { (e === tabTarget ? tabFocus : mountKey(e)).map { .int(Int(truncatingIfNeeded: $0)) } }
    func actionStarts() { view.activeElement = lendRow([.bool(true)]) ?? openingAnchor }
    func identity(of e: Element) -> Value? { inputLayer(e)?.editor?.asList?.last }
    func code(of e: Element) -> (digits: [Int?], focused: Int?)? {
        guard let id = identity(of: e), var reply = observe([.string("codeField"), id]), let count = reply.count() else { return nil }
        let cells = (0...count).compactMap { _ in reply.byte() }.map { $0 == .max ? nil : Int($0) }
        return cells.count > count ? (Array(cells.prefix(count)), cells[count]) : nil
    }
    func editor(of e: Element) -> Value? {
        guard let page, let id = identity(of: e), var reply = observe([.string("editing")]), let lease = reply.integer(8), reply.count() != nil,
              let field = reply.integer(8), id == .int(Int(truncatingIfNeeded: field)) else { return nil }
        return .list([.int(Int(truncatingIfNeeded: page.id)), id, .int(Int(truncatingIfNeeded: lease))])
    }
    func holds(_ editor: Value) -> Bool { observe([.string("editing"), editor, .string("owner")]) != nil }
    func drawAgain() { whenIdle { [weak self] in self?.surface = nil; self?.sync(.update) } }
    func whenIdle(_ body: @escaping () -> Void) { if isWorking { afterWork.append(body) } else { body() } }
    func leave(_ editor: Value) { whenIdle { self.type([.int(16), .int(-1)], in: editor, settles: false) } }
    @discardableResult func type(_ event: [Value], in editor: Value? = nil, settles: Bool = true, documentAsked: Bool = false) -> LoomRustReader? {
        guard isLive, !isWorking, let page, let session = view.runtime.pageSession, session.handle === page else { return nil }
        if settles { flushPendingSync(); settleSlide() }
        guard session.handle === page else { return nil }
        return session.input(event, surface: surfaceValues(currentSurface()), editor: editor, copies: LoomHostPasteboard.copy, documentAsked: documentAsked)
    }
    func focusKey(_ name: String, repeats: Bool) {
        flushPendingSync(); settleSlide()
        guard let id = view.focusHandle, let session = view.runtime.pageSession, session.handle === page,
              session.accept([.string("focusKey"), id, .string(name), .bool(repeats)]) != nil else { return }
        if name == "escape" { view.focus(nil) }
        view.updateNow()
    }
    func fieldOwner(_ identity: UInt64) -> Element? {
        (drawn[identity << 8 | UInt64(LoomMacResource.control.rawValue)]?.layer as? FieldLayer)?.owner
    }
    func fieldIdentity(matching matches: (Element) -> Bool) -> UInt64? {
        drawn.first { ($0.value.layer as? FieldLayer)?.owner.map(matches) == true }.map { $0.key >> 8 }
    }
    func tab(forward: Bool) {
        flushPendingSync()
        settleSlide()
        guard let from = view.focusHandle, var next = view.nextTab(.bool(forward), from) else { return }
        while !next.scrolls.isAtEnd {
            guard let id = next.scrolls.count(), let delta = next.scrolls.double(), let scroll = places.first(where: { $0.instance == id })?.element else { return }
            if scroll.kind == .hscroll { view.scroll(scroll, byX: delta) } else { view.scroll(scroll, by: delta) }
        }
        view.applyFocus(next.element, identity: next.id)
        settleSlide()
    }
    private func segmentInfo(_ e: Element) -> (frame: CGRect, slots: [CGRect])? {
        let target = spokenItems.first { $0.value === e }.map { [Value.int(Int(truncatingIfNeeded: $0.key))] } ?? address(e)
        return target.flatMap { readSegments([.string("segmentSlots")] + $0) }
    }
    func segmentSlots(_ e: Element, at point: CGPoint) -> (x: CGFloat, slots: [CGRect])? {
        segmentInfo(e).map { (view.projectedPoint(fromView: point).x - $0.frame.minX, $0.slots) }
    }
    func segmentCenter(_ e: Element, index: Int) -> (point: CGPoint, local: CGPoint)? {
        guard let info = segmentInfo(e), info.slots.indices.contains(index) else { return nil }
        let slot = info.slots[index], frame = view.viewRect(fromProjection: slot.offsetBy(dx: info.frame.minX, dy: info.frame.minY))
        return (CGPoint(x: frame.midX, y: frame.midY), CGPoint(x: slot.midX, y: slot.midY))
    }
    func pagerBlocksSwipeBack() -> Bool? {
        if view.runtime.hasPendingChanges { view.updateNow() }
        guard var r = answer([.string("pagerBlocksSwipeBack")], geometry: true), let blocked = r.byte() else { return nil }
        return blocked != 0
    }

    func fieldID(_ kind: NodeKind, at point: CGPoint) -> UInt64? {
        let p = view.projectedPoint(fromView: point)
        var reader = answer([.string("fieldAt"), .int(Int(kind.rawValue)), .double(p.x), .double(p.y)], geometry: true)
        return reader?.integer(8)
    }

    func field(_ kind: NodeKind, at point: CGPoint) -> Element? { fieldID(kind, at: point).flatMap(fieldOwner) }

    func hits(_ kind: String, at point: CGPoint) -> LoomRustReader? { hitQuery(kind, view.projectedPoint(fromView: point), awake: true) }
    private func hitQuery(_ kind: String, _ point: CGPoint, awake: Bool = false) -> LoomRustReader? {
        var query: [Value] = [.string(kind), .double(point.x), .double(point.y)]
        if view.hitTransforms, !awake || kind == "hitRows" {
            _ = view.placesFromPage()
            Self.forEachName(view.runtime.root, where: { _ in true }) { e, ordinal in
                guard let t = view.pluginPose(e) else { return }
                let pose = [t.m11, t.m12, t.m14, t.m21, t.m22, t.m24, t.m41, t.m42, t.m44]
                query.append(.list([.int(Int(e.node)), .int(Int(ordinal))] + pose.map { .double($0) }))
            }
        }
        return answer(query, geometry: true, allowsPending: true, awake: awake)
    }

    private var openingTarget: (element: Element, identity: UInt64)?
    private var openingAnchor: Element? { openingTarget?.element }
    func openingIdentity(_ id: String) -> UInt64? { openingAnchor?.style.id == id ? openingTarget?.identity : nil }
    private func openingFrame(_ id: String) -> CGRect? { openingAnchor?.style.id == id && !id.isEmpty ? openingAnchor?.frame : nil }
    private func opening(_ event: NSEvent) -> (inout LoomRustReader, () -> [Int]?) -> [Int]? {
        { anchor, deliver in
            guard let (identity, target) = self.readPressHit(&anchor) else { return nil }
            return self.dispatchOpening(event, identity, target, deliver)
        }
    }
    private func dispatchOpening(_ event: NSEvent, _ identity: UInt64, _ target: Element, _ perform: () -> [Int]?) -> [Int]? {
        let previous = openingTarget
        view.activeElement = lendRow([.int(Int(truncatingIfNeeded: identity))]) ?? target
        var result: [Int]?
        LoomOpeningPress.dispatch(event, from: view) { openingTarget = (target, identity); showPress(); result = perform(); openingTarget = previous }
        return result
    }

    private func showPress() {
        guard isLive, let page else { return }
        var changed = false
        LoomMacDisplay.performFrame {
            changed = display.present(page: page.id, scale: view.themeScale) == .changed
            if changed { hasStepped = true; forgetRemoved(); placeHostedLayers() }
        }
        if changed { CATransaction.flush() }
    }

    func pressHit(_ point: CGPoint) -> (UInt64, Element)? {
        guard var r = hits("tap", at: point), let hit = readPressHit(&r), !hit.1.style.disabled else { return nil }
        return (hit.0, lentRows[hit.0]?.row ?? hit.1)
    }

    private func readPressHit(_ r: inout LoomRustReader) -> (UInt64, Element)? { view.readPressHit(&r) }

    func pressTarget(at point: CGPoint, includingTaps: Bool) -> (style: ElementStyle, layer: CALayer?)? {
        guard let page, var reply = hits(includingTaps ? "hitPressOrTap" : "hitPress", at: point),
              let name = reply.integer(4), let rows = reply.rows(),
              let item = Element.detached(rows, vectors: view.runtime.document.vectors, contentOnly: false)?.element else { return nil }
        let layers = display.layers(page: page.id, node: UInt32(bitPattern: item.node), ordinal: UInt32(name))
        return (item.style, layers.count == 1 ? layers.first : nil)
    }

    func cursor(at p: CGPoint, buttons: Bool, hidden: Bool, action: String?, link: Bool, field: Bool, selectable: Bool) -> String? {
        var reader = answer([.string("cursor"), .double(p.x), .double(p.y), .bool(buttons), .bool(hidden), action.map(Value.string) ?? .null, .bool(link), .bool(field), .bool(selectable)], geometry: true, awake: true)
        let name = reader?.text()
        barUnderPointer = .some(reader?.count())
        return name.flatMap { $0.isEmpty ? nil : $0 }
    }
    var barUnderPointer: Int??
    func bar(at p: CGPoint) -> Int? {
        if barUnderPointer == nil { _ = cursor(at: view.projectedPoint(fromView: p), buttons: false, hidden: false, action: nil, link: false, field: false, selectable: false) }
        return barUnderPointer ?? nil
    }
    func scroll(at instance: Int?) -> Element? { places.first { $0.instance == instance }?.element }
    func scrollBar(at instance: Int?) -> ScrollLayer? { scroll(at: instance).flatMap { view.scrollBar(of: $0) } }
    private var textTargets: [UInt64: (element: Element, ordinal: UInt32)] = [:]
    func textTarget(_ reader: inout LoomRustReader) -> Element? {
        guard let id = reader.integer(8), let node = reader.count(), let ordinal = reader.integer(4),
              let direction = reader.byte(), let frame = reader.rect() else { return nil }
        if let own = lentRows[id]?.row, own.parent != nil, own.frame.width > 0 { return own }
        guard let text = view.readTarget(&reader, node: node, keeping: textTargets[id]?.element ?? spokenItems[id] ?? lentRows[id]?.row.flatMap { $0.parent == nil ? $0 : nil }) else { return nil }
        text.adoptRustFrame(frame, direction: direction, choice: 0, rendered: true)
        textTargets = textTargets.filter { $0.value.element === view.textSelection.element || $0.value.element === view.textSelection.anchorElement }
        textTargets[id] = (text, UInt32(ordinal))
        return text
    }
    func selectionTarget(_ e: Element) -> Element { e.parent != nil && e.frame.width > 0 ? e : lentIdentity(e).flatMap { text(identity: $0) } ?? e }
    func ownsText(_ element: Element) -> Bool { textTargets.values.contains { $0.element === element } }
    func text(identity: UInt64) -> Element? {
        guard var reader = observe([.string("textTarget"), .int(Int(truncatingIfNeeded: identity))]) else { return nil }
        return textTarget(&reader)
    }
    func text(at point: CGPoint, query kind: String = "textTarget") -> (element: Element, local: CGPoint)? {
        guard var reader = hitQuery(kind, point),
              let x = reader.double(), let y = reader.double(), let text = textTarget(&reader) else { return nil }
        return (text, CGPoint(x: x + text.style.padding.leading, y: y + text.style.padding.top))
    }
    func letters(_ node: Int, _ ordinal: Int) -> CALayer? { page.flatMap { display.anchor(page: $0.id, node: UInt32(node), ordinal: UInt32(ordinal)) } }
    func drop(_ contents: LoomDropContents, phase: String, at point: CGPoint) -> Bool? {
        guard isLive, view.rustDeferredLayout, !isWorking, let session = view.runtime.pageSession else { return nil }
        flushPendingSync(); settleSlide()
        let taken = session.drop(contents, phase: phase, at: point)
        view.updateIfPending()
        return taken
    }

    private(set) var monitorsPinches = false
    private var visiblePointer: ((CGPoint?) -> CGPoint?)?
    func gesture(_ kind: LoomPageGesture, at p: CGPoint, time: Double?, extra: [Value]) -> Bool? {
        pointer(kind.rawValue, at: p, window: view.convert(p, to: nil), flags: 0, extra: extra, time: time)?.handled
    }

    private func missedLayers(at p: CGPoint) -> Value {
        .list(drawn.compactMap { key, item in
            guard let layer = item.layer as? LoomLayer, let shape = layer.hosted as? LoomHostedHitShape, isShown(layer),
                  !shape.takesPointer(at: layer.convert(p, from: view.layer)) else { return nil }
            return .int(Int(truncatingIfNeeded: key >> 8))
        })
    }

    func rowPress(at p: CGPoint, event: NSEvent) -> Value? {
        guard isLive, view.rustDeferredLayout, !isWorking, let session = view.runtime.pageSession else { return nil }
        flushPendingSync()
        settleSlide()
        let point = view.projectedPoint(fromView: p), missed = missedLayers(at: p)
        let input: [Value] = [.int(29), .double(point.x), .double(point.y), .int(event.clickCount), missed]
        guard let reply = session.pointer(input, window: point, flags: event.modifierFlags.rawValue, time: frameTime, opening: opening(event)),
              reply.flags & 4 != 0 else { return nil }
        return missed
    }

    func pointer(_ kind: Int, at p: CGPoint, window: CGPoint, flags: UInt, extra: [Value], age: Double = 0, down: NSEvent? = nil, time: Double? = nil, missed: Value? = nil) -> (focus: Bool, cursor: String, handled: Bool, selectable: Bool, editor: Bool)? {
        guard isLive, view.rustDeferredLayout || view.rustPress, !isWorking, let session = view.runtime.pageSession else { return nil }
        flushPendingSync(); settleSlide()
        if kind == 28 { visiblePointer = nil }
        let location = visiblePointer.flatMap { probe in kind == 1 || kind == 12 ? probe(kind == 1 ? window : nil) : p }
        if kind == 1, visiblePointer != nil, location == nil || NSEvent.ModifierFlags(rawValue: flags).contains(.control) { return pointer(7, at: p, window: window, flags: flags, extra: []) }
        let point = view.projectedPoint(fromView: location ?? p)
        var input: [Value] = kind == 7 ? [.int(kind)] : [.int(kind), .double(point.x), .double(point.y)] + extra
        if kind == 12 { input.append(.bool(visiblePointer == nil || location != nil)) }
        if kind == 0, view.usesWindowPointerForPressTarget != nil || view.requiresTopmostPressTarget != nil, let (id, hit) = pressHit(p) {
            let target = lentRows[id]?.row ?? hit
            input += [.bool(view.usesWindowPointerForPressTarget?(target) == true), .bool(view.requiresTopmostPressTarget?(target) == true)]
        }
        if kind == 0 { input.append(missed ?? missedLayers(at: p)) }
        guard let result = session.pointer(input, window: point, flags: flags, time: time ?? frameTime, threshold: view.dragThreshold, age: age, external: view.externalGlassPress != nil, opening: down.map(opening)) else { return nil }
        barUnderPointer = result.bar
        if (kind == 0 || kind == 1 || kind == 7), view.runtime.document.uses(.onMove) { _ = readMotion() }
        if result.changed { surface = nil; view.updateIfPending(); sync(.update) }
        if result.flags & 128 != 0 { view.layerScrollMotion.trackPageThumb(phase: kind) }
        var reply = result.glass
        if kind == 1, result.flags & 64 == 0, let name = reply.text() {
            textSystem.hostRegistry.entry(name)?.layout.onSpoilerReveal?()
        }
        if result.flags & 64 != 0, let pick = view.onSegmentPick {
            if let key = reply.integer(8), let index = reply.count(), let element = lendRow([.int(Int(truncatingIfNeeded: key))]) {
                requestSegment(key, index)
                view.activeElement = element
                pick(element, index)
            }
        }
        if kind == 0 {
            visiblePointer = result.flags & 16 == 0 ? nil : { [weak view, weak window = view.window, origin = view.window?.frame.origin] in
                window?.frame.origin == origin ? view?.windowPointerHit(nil, in: window, at: $0)?.local : nil
            }
        }
        if kind == 0, !view.reducesControlMotion { var answer = result.glass; view.glassPull = glassPull(&answer, at: p) }
        if result.hold >= 0 { view.schedulePageHold(result.hold, at: p, window: window, flags: flags) }
        if kind == 0 || kind == LoomPageGesture.dragBegin.rawValue || monitorsPinches && (kind == 1 || kind == 7 || kind == LoomPageGesture.pinch.rawValue || kind == LoomPageGesture.dragEnd.rawValue) {
            monitorsPinches = result.flags & 2 != 0
            if monitorsPinches || view.gestures.pinchMonitor != nil { view.updatePinchRouting() }
        }
        return (result.flags & 1 != 0, result.cursor, result.flags & 4 != 0, result.flags & 8 != 0, result.flags & 32 != 0)
    }

    func requestSegment(_ key: UInt64, _ index: Int) {
        _ = observe([.string("requestSegment"), .int(Int(truncatingIfNeeded: key)), .int(index)])
    }

    private func glassPull(_ reply: inout LoomRustReader, at start: CGPoint) -> LoomGlassPull? {
        guard let kind = reply.byte(), let node = reply.integer(4), let name = reply.integer(4), let rect = reply.rect(), let page else { return nil }
        let frame = view.viewRect(fromProjection: rect)
        if kind == 1 {
            flushPendingSync()
            let layers = display.layers(page: page.id, node: UInt32(node), ordinal: UInt32(name))
            return LoomGlassPull(at: start, size: { frame.size }) { [weak view] press, motion in
                view?.pressRustGlass(layers, target: .list([.int(Int(node)), .int(Int(name))]), frame: frame, press: press.map { CATransform3D($0) }, spring: motion.spring) == true
            }
        }
        guard kind == 2, let external = view.externalGlassPress, let rows = reply.rows(),
              let target = Element.detached(rows, vectors: view.runtime.document.vectors, contentOnly: false) else { return nil }
        target.element.adoptSlot(frame, under: target.ancestors.first)
        return LoomGlassPull(on: target.element, at: start) { _, press, motion in
            withExtendedLifetime(target.ancestors) { external(target.element, press.map { CATransform3D($0) }, motion) }
        }
    }

    var hearsHover: Bool { isLive && view.runtime.pageSession != nil }

    func liveSlide() -> (scroll: Value, distance: Double) {
        let deferred = view.rustDeferredLayout
        for place in places where place.element?.kind == .scroll {
            if let distance = place.distance(deferred: deferred), abs(distance) > 0.01 { return (.int(place.instance), Double(distance)) }
        }
        return (.null, 0)
    }

    func leaveLook(window: CGPoint) { hover(at: nil, window: window, scrolled: false, leaving: true) }
    func hover(at p: CGPoint?, window: CGPoint, scrolled: Bool, leaving: Bool = false) {
        guard !isWorking, let session = view.runtime.pageSession else { return }
        flushPendingSync()
        var place: [Value] = leaving ? [] : [.null]
        if let p {
            let point = view.projectedPoint(fromView: p), slide = liveSlide()
            place = [.double(point.x), .double(point.y), slide.scroll, .double(slide.distance)]
        }
        if scrolled, !view.runtime.hasPendingChanges, var reader = observe([.string("hoverMoves")] + place), reader.byte() == 0 { return }
        guard let result = session.pointer([.int(2)] + place, window: window, flags: 0, time: frameTime), result.changed else { return }
        surface = nil; view.updateIfPending(); sync(.update)
    }

    func tooltipRegions(in clip: CGRect) -> [LoomTooltipRegion]? {
        answer(LoomTooltipRegion.question(clip) + [slid.map(Value.int) ?? .null, .double(shown)]).flatMap(LoomTooltipRegion.read)
    }

    func excludesElement(_ id: String, built: Bool = false) -> Bool {
        var reader = built && !view.runtime.hasPendingChanges ? answer([.string("built"), .string(id)]) : answer([.string("contains"), .string(id), .bool(view.runtime.hasPendingChanges)], allowsPending: true)
        return reader?.byte() == 0
    }

    private var changesFromRender: Bool { view.runtime.pageSession?.changesFromRender == true && !view.runtime.hasPendingTreeChanges }
    func adoptOpeningFrames() -> Bool {
        guard var reader = answer([.string("openingFrames")], geometry: true, allowsPending: changesFromRender) else { return false }
        return Self.adoptFrame(view.runtime.root, &reader) && reader.isAtEnd
    }

    func frame(of id: String) -> CGRect? { id.isEmpty ? nil : openingFrame(id) ?? page?.pageRect(id, false, true) }
    func rect(of id: String, skipHidden: Bool) -> CGRect? {
        guard isLive, !isWorking, !id.isEmpty else { return nil }
        return openingFrame(id) ?? page?.pageRect(id, skipHidden, false, slide: liveSlide())
    }

    static func adoptFrame(_ element: Element, _ reader: inout LoomRustReader) -> Bool {
        element.adoptPageFrames(&reader) { LoomView.notePose($0, LoomView.localPose($0) != nil) }
    }

    func style(of id: String) -> ElementStyle? {
        guard !id.isEmpty, var reader = answer([.string("style"), .string(id)], allowsPending: true), let rows = reader.rows() else { return nil }
        return Element.detached(rows, vectors: view.runtime.document.vectors, contentOnly: false)?.element.style
    }

    func keyframes(of id: String) -> LoomKeyframes? {
        guard !id.isEmpty, var reader = answer([.string("keyframes"), .string(id)]), let value = reader.value() else { return nil }
        return LoomKeyframes.parse(value)
    }

    private var pinTable: (scroll: Int, rows: LoomPinRows)?
    func heldPosition(_ scroll: Element) -> LoomScrollPosition? {
        flushPendingSync()
        guard let p = places.first(where: { $0.element === scroll }), var r = observe([.string("heldRow"), .int(p.instance), .double(slid == p.instance ? shown : 0)]), let offset = r.double(), let key = r.value() else { return nil }
        return .init(key: key, offset: offset)
    }
    func holdPosition(_ position: LoomScrollPosition?, _ scroll: Element?, _ update: Bool, _ once: Bool) {
        let instance = scroll.flatMap { e in places.first { $0.element === e }?.instance }; guard scroll == nil || instance != nil else { return }
        let args = position.map { [$0.key, Value.double($0.offset), .bool(once)] } ?? []
        if position == nil, let scroll { view.layerScroll?.release(scroll) }
        guard view.runtime.pageSession?.request([.string("holdRow"), instance.map(Value.int) ?? .null] + args) != nil, position != nil else { return }
        scrollingToRow = true
        if update { sync(.scroll); flushPendingSync() }
    }
    func pinRows(_ scroll: Element) -> LoomPinRows? {
        flushPendingSync()
        guard view.rustDeferredLayout, let place = places.first(where: { $0.element === scroll }) else { return nil }
        if let pinTable, pinTable.scroll == place.instance { return pinTable.rows }
        guard let rows = LoomPinRows(observe([.string("pinRows"), .int(place.instance), .string("mounted")])) else { return nil }
        pinTable = (place.instance, rows)
        return rows
    }

    func visibleRows(in scroll: Element) -> (node: Int32, range: Range<Int>)? {
        flushPendingSync()
        guard let place = places.first(where: { $0.element === scroll }),
              var reader = answer([.string("rows"), .int(place.instance), .double(slid == place.instance ? shown : 0)]),
              let node = reader.count().flatMap(Int32.init(exactly:)), let start = reader.count(), let end = reader.count(), start <= end else { return nil }
        return (node, start ..< end)
    }

    func firstVisibleRow() -> (node: Int32, index: Int, place: CGFloat)? { flushPendingSync(); return places.first?.row.map { ($0.node, $0.index, $0.place - (slid == places.first?.instance ? shown : 0)) } }

    private func settleScrolls(_ elements: inout [Int32: [Element]]?) -> Bool {
        guard let moves = distances(&elements), moves.isEmpty || step(moves) else { return false }
        return distances(&elements, adoptOffset: true) != nil
    }

    private func present() {
        let runtime = view.runtime, theme = view.appliedTheme, deferred = view.rustDeferredLayout, curve = runtime.takeRustCurve()
        let next = Opening(document: ObjectIdentifier(runtime), trust: runtime.trust, theme: theme.identity, filter: theme.hostTextContentFilter?.id, isDark: theme.isDark, locale: runtime.environment?.localized("Language.Name") ?? "", wallpaper: theme.wallpaper, wallpaperPhase: theme.wallpaperPhase, generation: theme.wallpaperProvider == nil ? 0 : view.renderer.themeGeneration, segments: theme.compactSegmentStyle)
        reason = nil
        var elements: [Int32: [Element]]?
        if next != opening {
            let sameDocument = opening?.document == next.document; opening = next
            guard open() else { return fail("open", reason) }
            if !sameDocument { places = []; view.rowPins?.layers.removeAll(); pageStrips.removeAll() }
            if deferred, !sameDocument { guard distances(&elements, adoptOffset: true) != nil else { return fail("scroll", reason) } }
            else if !settleScrolls(&elements) { return fail("scroll", reason) }
        } else {
            guard page != nil else { return }
            let nextSurface = currentSurface()
            if !scrollingToRow, runtime.pageSession?.dirty != true, onlyScrolls(nextSurface) {
                if inputsChanged || !view.editedKeyFields.isEmpty { placeHostedLayers() }
                placeLooseFields(); return
            }
            (slid, shown) = (nil, 0)
            self.surface = nextSurface
            let moves = places.compactMap { $0.request(deferred: deferred || scrollingToRow) }
            guard let current = places.count > 1 && !moves.isEmpty ? distances(&elements) : moves, step(current) else { return fail("step", reason) }
            guard let absorbed = distances(&elements, adoptOffset: true),
                  absorbed.isEmpty || step(absorbed) && distances(&elements, adoptOffset: true) != nil else { return fail("scroll", reason) }
        }
        pinTable = nil
        guard let page else { return }
        if view.contextInk != nil, var reply = observe([.string("placedTree")]), let root = view.readPageTree(&reply) {
            view.contextInk?.prepare(root: root, theme: theme, font: view.textSystem.cachedFont)
            view.needsDisplay = true
        }
        if let provider = theme.wallpaperProvider, view.renderer.suppliedWallpaper == nil, runtime.document.uses(.gradient),
           observe([.string("needsWallpaper")])?.firstFlag == true {
            view.renderer.readsThemeWallpaper = true
            view.renderer.suppliedWallpaper = provider()
            guard step([], theme: (LoomRustSession.colors(theme), wallpaper)) else { return fail("wallpaper", reason) }
        }
        CATransaction.begin(); CATransaction.setDisableActions(true); defer { CATransaction.commit() }
        if catchFlights() {
            guard step([]), distances(&elements, adoptOffset: true) != nil else { return fail("flight", reason) }
        }
        attach()
        root.frame = view.content.frame; display.lowerRoot.frame = view.content.frame; display.upperRoot.frame = view.content.frame
        let lifted = sendRoutes(page.id, curve: curve)
        let moveRows = prepareMoves()
        switch display.present(page: page.id, scale: view.themeScale) {
        case .fallback: return fail("draw", display.fallbackReason)
        case .changed: hasStepped = true; forgetRemoved(); view.invalidateRenderedText()
        default: break
        }
        moveRows()
        for route in lifted { LoomRowMotion.cancelEntrance(in: view, shownBy: display.layers(page: page.id, node: route.node, ordinal: route.ordinal)) }
        coverLandings(lifted, on: page.id)
        flashArrival(); showBounce(); showRoutes(); view.rowPins?.show(on: display); placeFields(inRust: true); placeHostedLayers()
        paintSwift(opacity: 0); paintBackground(shown: true)
        if !isLive { LoomRustFallbacks.noteLive(runtime.document.rustSignature) }
        view.readNativeState(page)
        if view.scrollIndex.live == nil { view.scrollIndex.live = { [weak self] in self?.indexedScroll($0) } }
        view.applyScrollInsets()
        (isLive, hasFailed) = (true, false); schedule()
        runtime.onPagePresentation?(true)
        LoomShaders.refreshElementInputs(after: view.renderer)
        if !view.renderer.createdSincePause.isEmpty { view.syncInactivePause() }
        if runtime.document.hasScrollPaths, !drawn.isEmpty { view.plugin(LoomScrollPaths.self)?.didRender(view) }
    }

    private func paintSwift(opacity: Float) {
        [view.content, view.raisedView?.content].forEach { $0?.opacity = opacity }
    }

    func prepareSnapshot() {
        if waiting == nil, isLive, !view.frameClockRunning, !view.runtime.hasPendingChanges { tick() }
        flushPendingSync()
    }

    var snapshotPlanes: (lower: CALayer, main: CALayer, upper: CALayer)? { isLive ? (display.lowerRoot, root, display.upperRoot) : nil }
    func paintBackground(shown: Bool = false) { if shown || isLive { display.backgroundColor = view.content.backgroundColor } }

    func sceneCall(_ name: String, _ args: [Value], _ action: Bool) -> Value {
        guard let answer = page?.sceneCall(name, args, action) else { return .null }
        if action { resources += 1; if !isTicking { sync(.update) } }
        return answer
    }

    func scenePointer(_ phase: UInt32, _ point: CGPoint) -> [Value]? {
        guard let page, let bytes = LoomRustHandle.bytes(LoomRustScenePointer(page.id, phase, point.x, point.y)) else { return nil }
        var reader = LoomRustReader(bytes), args: [Value]?
        while let name = reader.text(), let values = reader.values() {
            if !name.isEmpty { _ = view.handle(name, values) }
            args = values
        }
        guard let args else { return nil }
        resources += 1
        sync(.update)
        return args
    }

    private var fixedScene = false, sceneTick = 0.0, pendingImages: Set<String> = []
    static func refreshSceneImages(_ names: Set<String>) {
        for page in LoomRustSession.pages where !page.pendingImages.isDisjoint(with: names) {
            page.pendingImages.subtract(names); page.display.sceneChanged?()
        }
    }
    private func schedule() {
        if view.runtime.document.uses(.scene3d, .physics), let page {
            let active = view.runtime.document.uses(.scene3d) || view.plugins.contains(where: { ($0 as? LoomPage2D)?.usesPageScene == true })
            let ticks = active && view.runtime.hasHandler("tick")
            fixedScene = active && view.runtime.hasHandler("fixedTick")
            if ticks || fixedScene { let clock = LoomRustSceneClock(page.id, ticks, fixedScene ? 0 : .nan); if ticks { sceneTick = clock.tick } }
            _ = readMotion()
        }
        let frames = isMoving || deadline.isFinite && cleanup == nil
        if frames, stopFrames == nil { stopFrames = view.loomFrames(maxFps: view.runtime.document.meta["framesPerSecond"]?.asFiniteDouble ?? 60) { [weak self] _ in self?.tick() } }
        else if !frames, let stop = stopFrames { stopFrames = nil; stop() }
    }
    private func tick() {
        let now = frameTime
        guard isMoving || deadline <= now else { return }
        isTicking = true; defer { isTicking = false }
        if fixedScene, let page {
            while self.page === page {
                let dt = LoomRustSceneClock(page.id, false, now).fixed
                guard dt > 0 else { break }
                _ = view.handle("fixedTick", [.double(dt)])
            }
        }
        sync(.motion)
    }
}

private func cleanupTimer(_ deadline: Double, _ fire: @escaping () -> Void) -> Timer {
    let timer = Timer(fire: Date(timeIntervalSince1970: deadline), interval: 0, repeats: false) { _ in fire() }
    RunLoop.main.add(timer, forMode: .common); return timer
}

private struct Hosted { weak var host: LoomPresentationHost?; let origin: CGPoint }
extension LoomPresentationHost { fileprivate var shownBySwift: [CALayer] { (layer?.sublayers ?? []).filter { ($0 as? LoomLayer)?.owner != nil } } }
extension CALayer { fileprivate var opacityInSwift: Float { Float((self as? LoomLayer)?.owner?.style.opacity ?? 1) } }
extension NodeKind {
    static let pageEditors: Set<NodeKind> = [.textField, .searchField, .tokenField, .codeField, .timePicker, .keyEntry]
    var isInkedField: Bool { Self.pageEditors.contains(self) }
}

enum LoomRustTimes {
    enum Reason: String { case open, update, theme, scroll, motion, surface, input }
    static var spent = 0.0
    private static let path = ProcessInfo.processInfo.environment["TG_RUST_UI_TIMES"], writer = DispatchQueue(label: "loom.rust.times", qos: .utility)
    private static var lines: [(Document, Reason, Double, Double)] = []
    static func note(_ document: Document, _ reason: Reason, swift: Double, rust: Double) {
        guard let path else { return }
        lines.append((document, reason, swift, rust)); guard lines.count == 1 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            let noted = lines; lines = []
            writer.async {
                guard let file = FileHandle(forWritingAtPath: path) else { return }
                file.seekToEndOfFile(); file.write(Data(noted.map { "\($0.0.rustSignature)\t\($0.1.rawValue)\t\($0.2)\t\($0.3)\n" }.joined().utf8)); file.closeFile()
            }
        }
    }
}

enum LoomRustFallbacks {
    private static var hasNames = false, live = Set<String>(), refused: [String: Int] = [:]
    private static func writeNames(beside path: String) {
        guard !hasNames, let resources = Bundle.main.resourceURL else { return }; hasNames = true
        DispatchQueue.global(qos: .utility).async {
            let files = FileManager.default; var lines = ""
            for bundle in (try? files.contentsOfDirectory(at: resources, includingPropertiesForKeys: nil)) ?? [] where bundle.pathExtension == "bundle" {
                for file in (try? files.contentsOfDirectory(at: bundle.appendingPathComponent("Contents/Resources/Loom"), includingPropertiesForKeys: nil)) ?? [] where file.pathExtension == "loomb" {
                    if let data = try? Data(contentsOf: file), let document = try? Document(data: data) { lines += document.rustSignature + "\t" + file.deletingPathExtension().lastPathComponent + "\n" }
                }
            }
            try? Data(lines.utf8).write(to: URL(fileURLWithPath: path + ".names"))
        }
    }
    static func noteLive(_ name: String) {
        let log = getenv("TG_RUST_UI_LOG").map { String(cString: $0) + "\t" } ?? ""
        if live.insert(log + name).inserted { write("live", name, "", "") }
    }
    static func note(_ name: String, stage: String, reason: String) { let key = [name, stage, reason].joined(separator: "\t"); refused[key, default: 0] += 1; if refused[key] == 1 { write("fallback", name, stage, reason) } }
    fileprivate static func write(_ state: String, _ name: String, _ stage: String, _ reason: String) {
        if let path = LoomSwiftTrial.write(state, name, stage, reason) { writeNames(beside: path) }
    }
}

final class LoomRustLayerPage {
    private unowned let host: LoomLayerHost
    private var cleanup: Timer? { didSet { oldValue?.invalidate() } }
    private var frames: LoomFrameLink?, deadline = Double.infinity
    private let root = LoomPlaneLayer.make(), display: LoomMacDisplay, finishShaders: () -> Void
    private var resources = 0, session: LoomRustSession?, parts: [UInt64: (LoomLayer, Element?)] = [:]
    private var bytes = [UInt8](repeating: 0, count: 4096)

    init(_ host: LoomLayerHost) {
        self.host = host
        display = LoomMacDisplay(root: root, enabled: true)
        finishShaders = display.bindPageLayers()
        display.resourceContent = { [weak self] in self?.resource($0, $1, $2, $3, $4, $5) }
        host.content.addSublayer(display.lowerRoot); host.content.addSublayer(root)
    }

    func reset() { session = nil; frames = nil; cleanup = nil; resources += 1 }

    func present(_ size: CGSize, layout: Bool) -> Bool {
        let runtime = host.runtime, text = host.textSystem, scale = text.scale
        func fail(_ detail: String) -> Bool { runtime.document.refused("draw.layer", "present", detail); reset(); return false }
        let flags = 16 | (text.theme.isDark ? 1 : 0) | (host.layoutEngine.rightToLeft ? 2 : 0)
        let values: [Value] = [.double(size.width), .double(size.height), .double(Date().timeIntervalSince1970), .int(1), .double(scale), .int(flags), .null, .int(resources)]
        guard let current = runtime.pageSession, let page = current.handle else { return fail("open") }
        guard current.render(values, [], theme: session === current ? nil : (LoomRustSession.colors(text.theme, layer: true), .null)) else { return fail("advance") }
        session = current
        if layout {
            guard var frames = page.observe([.string("openingFrames")]), LoomRustPage.adoptFrame(runtime.root, &frames), frames.isAtEnd else { return fail("openingFrames") }
        }
        LoomLayerTransaction.begin(animated: false); defer { LoomLayerTransaction.commit() }
        let upper = host.pipeline.renderer.raisedHost?() ?? host.content
        if display.upperRoot.superlayer !== upper { upper.addSublayer(display.upperRoot) }
        for plane in [host.content, display.lowerRoot, root, display.upperRoot] { plane.frame = CGRect(origin: .zero, size: size); plane.contentsScale = scale }
        let enclosing = TextRasterizer.shared.syncDepth
        TextRasterizer.shared.syncDepth = 0
        defer { TextRasterizer.shared.syncDepth = enclosing }
        if display.present(page: page.id, scale: scale) == .fallback { return fail(display.fallbackReason ?? "display") }
        finishShaders()
        let motion = page.motion
        deadline = motion.map { $0.flags & 1 == 0 ? $0.deadline : 0 } ?? .infinity
        let draw = { [weak self] in
            guard let self, self.deadline <= Date().timeIntervalSince1970, !self.host.hasPendingUpdate else { return }
            _ = self.present(self.host.size, layout: false)
        }
        cleanup = (motion?.flags ?? 0) & 128 != 0 ? cleanupTimer(deadline, draw) : nil
        if !deadline.isFinite || cleanup != nil { frames = nil }
        else if frames == nil { frames = LoomScreenFrames.shared.link { _ in draw() } }
        for (id, part) in parts where part.0.superlayer == nil {
            if part.1 == nil { part.0.endShading() } else { host.pipeline.renderer.unhost(part.0) }
            parts[id] = nil
        }
        if layout {
            LoomRustPage.forEachName(runtime.root, where: { !$0.style.id.isEmpty || $0.style.animation > 0 }) { element, ordinal in
                let layers = display.layers(page: page.id, node: UInt32(bitPattern: element.node), ordinal: ordinal)
                guard let plane = layers.first else { element.renderObject = nil; return }
                let mounts = element.kind == .media || element.kind == .particles
                element.renderObject = mounts ? sequence(first: plane, next: { $0.sublayers?.first }).first { $0 is LoomLayer } ?? plane : plane
                guard element.style.animation > 0, layers.count == 1, let parent = plane.superlayer, CATransform3DIsIdentity(plane.transform) else { return }
                let target = parent.convert(element.layoutFrameInRoot, from: root)
                guard target != plane.frame else { return }
                let curve = element.style.animationCurve ?? LoomCurve(kind: .timing("default"), duration: min(element.style.animation, LoomLimits.of(runtime.trust).duration), delay: 0)
                LoomCurve.place(plane, in: target, curve: curve)
            }
        }
        return true
    }

    private func resource(_ kind: LoomMacResource, _ id: UInt64, _ instance: UInt32, _ frame: CGRect, _ textFlags: UInt32, _ shader: LoomShaderList?) -> Any? {
        guard let page = session?.handle else { return nil }
        let result = loom_page_element_into(page.id, instance, &bytes, bytes.count)
        guard result.state == 0, let raw = result.id == 0 ? bytes : (try? result.bytes()) else { return nil }
        var reader = LoomRustReader(raw, count: result.length), style = Style()
        let pipeline = host.pipeline, key = id << 8 | UInt64(kind.rawValue), old = parts[key]?.0
        if kind == .shader, raw.first == 255, let layer = pipeline.renderer.pageShader(&reader, shader, size: frame.size, reusing: old) {
            parts[key] = (layer, nil); return layer
        }
        let isParticles = kind == .control && raw.first == NodeKind.particles.rawValue
        let tail = isParticles ? reader.splitTail() : nil
        if kind == .media || isParticles, let element = reader.hostedLeaf(size: frame.size) {
            let layer = old ?? LoomLayer()
            layer.owner = element; layer.bounds.size = frame.size
            if kind == .media { pipeline.renderer.hostMedia(element, layer); (layer.hosted as? LoomHostedPlaybackLayer)?.tell({ [weak host] in host?.runtime }, as: id) }
            else { pipeline.renderer.applyEmitter(layer, element, LoomHostedEmitter.read(tail)?.emitter) }
            parts[key] = (layer, element); return layer
        }
        if kind == .text || kind == .picture, let leaf = reader.readLeaf(into: &style),
           let paint = LoomRustPage.directLeaf(pipeline.textSystem, pipeline.renderer, kind, style, leaf.font, leaf.foreground, frame.size, textFlags) { return paint }
        host.runtime.document.refused("draw.layer.\(kind)", "resource", String(instance))
        return nil
    }
}

extension LoomView {
    func spokenTree(at point: CGPoint?, sensitive: Bool) -> (rows: [LoomRustPage.SpokenRow], hit: Int)? {
        if let page = rustPage, page.isLive { return page.spokenRows(at: point, sensitive: sensitive) }
        guard let page = runtime.pageSession?.handle else { return nil }
        var all: [Element] = [], held: [Int: Element] = [:]
        runtime.root.forEachInSubtree { all.append($0) }
        var focus: UInt64?
        for handle in runtime.handles(all, observe: page.observe) { held[handle.index] = handle.element; if handle.element === focused { focus = UInt64(truncatingIfNeeded: handle.id) } }
        return spokenRows(of: page, sensitive, at: point, focus: focus) { node, index, identity in
            held[index] ?? page.observe([.string("inputTarget"), .int(index), .int(Int(truncatingIfNeeded: identity))]).flatMap { found in
                var reply = found
                return readTarget(&reply, node: node)
            }
        }
    }

    func spokenRows(of page: LoomRustHandle, shown: CGFloat = 0, slide: Int? = nil, _ sensitive: Bool, at point: CGPoint?, focus: UInt64?, sending known: [Int: Value]? = nil,
                    element resolve: (_ node: Int, _ index: Int, _ identity: UInt64) -> Element?) -> (rows: [LoomRustPage.SpokenRow], hit: Int)? {
        var recital = LoomRecital(), found: [Element] = [], hosted: [Element] = []
        let readsSecrets = sensitive && textSystem.holdsSecrets && (rustPage?.isLive != true || natives.keys.contains(where: { controlElements[$0]?.kind != .media }))
        let readsHosted = textSystem.hostRegistry.count > 0, walksHosted = readsHosted && known == nil && rustPage?.isLive != true
        if readsSecrets || walksHosted {
            runtime.root.forEachInSubtree { e in
                if readsSecrets, secretText(e)?.isEmpty == false { found.append(e) }
                if walksHosted, isHostedText(e), !LoomFocusTraversal.isWithheld(e, readsSensitive: sensitive) { hosted.append(e) }
            }
        }
        for handle in runtime.handles(found, observe: page.observe) { recital.secrets[UInt32(truncatingIfNeeded: handle.index)] = secretText(handle.element)?.trimmingCharacters(in: .whitespacesAndNewlines) }
        let remembers = readsHosted && rustPage?.isLive == true
        var sent = known ?? [:], recalled: [UInt64: Element] = [:], recalledAt: UInt64?
        for handle in runtime.handles(hosted, observe: page.observe) { sent[handle.index] = shownText(handle.element, at: handle.index) }
        if known == nil, remembers, !runtime.hasPendingChanges, let kept = spokenHosted, !kept.rows.isEmpty, kept.page == page.id, kept.sensitive == sensitive, revision(of: page) == kept.revision {
            recalledAt = kept.revision
            for row in kept.rows {
                guard let element = resolve(row.node, row.index, row.identity), isHostedText(element), !LoomFocusTraversal.isWithheld(element, readsSensitive: sensitive) else { continue }
                recalled[row.identity] = element
                sent[row.index] = shownText(element, at: row.index)
            }
        }
        let box = visibleRect
        guard var reader = page.observe([.string("accessTree"), .bool(sensitive), .double(box.minX), .double(box.minY), .double(box.width), .double(box.height),
                                         .double(shown), slide.map { .int($0) } ?? .null, point.map { .double($0.x) } ?? .null, point.map { .double($0.y) } ?? .null,
                                         focus.map { .int(Int(truncatingIfNeeded: $0)) } ?? .null, .list(recital.listed), .list(Array(sent.values))]) else { return nil }
        var rows: [LoomRustPage.SpokenRow] = [], kept: [Int] = []
        guard let count = reader.count(), let hit = reader.count(), let revision = reader.integer(8) else { return nil }
        let moved = recalledAt.map { $0 != revision } ?? false
        var answered: [Int: Value] = [:], answeredRows: [(node: Int, index: Int, identity: UInt64)] = []
        for _ in 0..<count {
            guard let (node, parent, info, item, tabs, links) = LoomSpokenItem.read(&reader, page.id, revision, sensitive, recital) else { return nil }
            let identity = item.identity, index = Int(item.instance)
            let above = kept.indices.contains(parent) ? kept[parent] : -1
            guard let element = (moved ? nil : recalled[identity]) ?? resolve(Int(node), index, identity) else { kept.append(above); continue }
            if readsHosted, isHostedText(element), let text = (moved ? nil : sent[index]) ?? shownText(element, at: index) {
                answered[index] = text
                answeredRows.append((Int(node), index, identity))
            }
            kept.append(rows.count)
            rows.append((element, above, info, item, tabs, links))
        }
        guard reader.isAtEnd else { return nil }
        let misremembered = recalledAt != nil && (moved || sent.keys.contains { answered[$0] == nil })
        if known == nil, misremembered || answered.keys.contains(where: { sent[$0] == nil }) {
            var next: [Int: Value] = recalledAt == nil ? sent : [:]
            next.merge(answered) { $1 }
            return spokenRows(of: page, shown: shown, slide: slide, sensitive, at: point, focus: focus, sending: next, element: resolve)
        }
        if remembers { spokenHosted = (page: page.id, revision: revision, sensitive: sensitive, rows: answeredRows) }
        return (rows, kept.indices.contains(hit) ? kept[hit] : -1)
    }

    private func revision(of page: LoomRustHandle) -> UInt64? {
        var reply = page.observe([.string("revision")])
        return reply?.integer(8)
    }

    private func isHostedText(_ e: Element) -> Bool { e.kind == .text && e.style.secretText.isEmpty && LoomHostText.id(e.style.spans) != nil }

    private func shownText(_ e: Element, at index: Int) -> Value? {
        guard let box = textBox(e), box.key.host != nil else { return nil }
        let acts = offersTextActions(e)
        guard acts || !box.links.isEmpty else { return nil }
        let unused = box.links.isEmpty && !e.style.accessibilityLabel.isEmpty && e.style.accessibilityRole != "staticTextValue"
        let words: String = unused ? "" : box.string as String
        return .list([.int(index), .bool(acts), .string(words), box.spokenLinks])
    }
}
