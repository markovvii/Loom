import AppKit
import Carbon.HIToolbox
import CLoomBridge
import CLoomMacDisplay
import LoomApp
import LoomBridge
import LoomCore
import LoomCoreAnimationCA
import LoomNavigation

final class LoomWatchedPicture {
    typealias Leaf = (kind: NodeKind, font: FontSpec, foreground: ColorRef?)
    let name: String, style: Style, leaf: Leaf, size: CGSize

    init(name: String, style: borrowing Style, leaf: Leaf, size: CGSize) {
        self.name = name
        self.style = copy style
        self.leaf = leaf
        self.size = size
    }
}

package final class LoomMacPageView: LoomPageHostView, LoomRuntimeDelegate, LoomScaledDocument, LoomFlightPage, LoomChildHost, LoomRowPinSource, LoomPageHolder {
    package weak var page: Page?
    package var session: LoomRustSession
    package var windowAttachment: UInt64 = 0, windowOverlays: [LoomWindowOverlay] = []
    package var onUpdate: ((LoomMetrics) -> Void)?, onWindowChange: ((LoomWindowChange) -> Void)?
    package var onFrameSizeChange: ((CGSize, CGSize) -> Void)?
    package var onHostHide: (() -> Void)?, onHostUnhide: (() -> Void)?
    package var shouldScroll: ((LoomPlatformEvent) -> Bool)?
    package var acceptsFocus: Bool
    package var textFieldInset: CGFloat = 8 { didSet { if textFieldInset != oldValue { needsLayout = true } } }
    package var structuralAnimation = 0.0 { didSet { if opened { session.setStructuralAnimation(structuralAnimation) } } }
    package var rigidListRows = false { didSet { if rigidListRows != oldValue { configureRowMoves() } } }
    package var listMoveBackdrop: String? { didSet { if listMoveBackdrop != oldValue { configureRowMoves() } } }
    private func configureRowMoves() { _ = session.request([.string("rowMoves"), .int(rigidListRows ? 4 : 0), listMoveBackdrop.map { .string($0) } ?? .null]) }
    private var opened = false, presenting = false, placing = false, asked = false
    package override var needsLayout: Bool {
        get { super.needsLayout }
        set { super.needsLayout = newValue; if newValue, presenting { asked = true } }
    }
    package var held: (work: DispatchWorkItem, point: CGPoint)?, windowPress: CGPoint?, pressesEntry = false
    private var hoverPlace: NSPoint?
    static var switchSecureEntry: (Bool) -> Void = { _ = $0 ? EnableSecureEventInput() : DisableSecureEventInput() }
    static var readsSensitive: () -> Bool = { NSWorkspace.shared.isVoiceOverEnabled }
    private var guardsTyping = false
    private(set) var holdsSecureEntry = false
    package var secretInputs: [String: (field: LoomSecretField, input: LoomFieldSecretInput)] = [:]
    private var base: LoomTheme, tokens: LoomDocumentTokenState
    package var makeRevealIcon: LoomRevealIconFactory?
    package var allowsRevealDirection: ((CGFloat) -> Bool)?
    package var onRevealChange: ((String?) -> Void)?
    package var rowIcons: [String: (holder: CALayer, icon: LoomRevealIcon)] = [:]
    package var rowIconSerial = 0
    package var rowsRest = 0.0
    package var reveal: (flags: UInt8, id: String)?
    package let text: TextSystem
    private let content = CALayer()
    let display: LoomMacDisplay
    private var landed: [LoomPresentationHost] = [], routesFlights = false, presented: (id: String, host: LoomPresentationHost)?
    private(set) var pins: LoomRowPins?
    var rowPinFollowers: [LoomRowPinFollower] = []
    let renderer: LoomPageLayers
    private var imageSource: LoomImageSource?
    private var deliveredImages: LoomImageSource?
    private var mediaFactory: LoomNativeControlFactory?
    private let hostMedia: LoomNativeControlFactory?
    private var layerFactory: LoomHostedLayerFactory?
    package var trust: LoomTrust { session.trust }
    package var runtime: LoomRustSession { session }
    package var loomIsVisible: Bool { showsFrames(ignoringOcclusion: LoomFrameClock.assumeVisible) }
    var showsMotion: Bool { frameClock.isVisible }
    private var playing: Set<ObjectIdentifier> = [], shownLayers: [ObjectIdentifier: Bool] = [:]
    private var shaderGeneration = 0
    private var shaders: [UInt64: LoomLayer] = [:]
    private var finishShaders: () -> Void = {}
    package var sounds: LoomAudioAssetSource? {
        didSet {
            guard sounds !== oldValue else { return }
            session.stepFollower?.willStep()
            if page?.closed == false { needsLayout = true }
        }
    }
    package var slots = LoomPageSlots()
    private var artworks: [UInt64: Element] = [:], stillSlots = Set<UInt64>()
    package var placed: [UInt64: (stamp: LoomHostedStamp, style: Style?, frame: CGRect, clips: [ObjectIdentifier])] = [:]
    private var slotTracks: [ObjectIdentifier: LoomSlotPlay] = [:]
    package var reusableMedia: [String: [LoomNativeControl]] = [:]
    private let followedOpacity = LoomFollowedOpacity(), followedTargets = LoomFollowTargets()
    private let mediaPlaces = NSMapTable<NSNumber, CALayer>.strongToWeakObjects()
    private let panes = NSMapTable<NSNumber, LoomLayer>.strongToWeakObjects()
    package var overlayEffects: LoomOverlayEffectFactory?
    var overlayState: LoomOverlayEffects?
    var effectsHost: CALayer? { layer }
    private weak var projection: CALayer?
    func mountRenderedLayers(in host: CALayer?) {
        guard let destination = host ?? layer, content.superlayer !== destination else { return }
        projection = host
        LoomLayerTransaction.still { planes.forEach(destination.addSublayer) }
    }
    private var planes: [CALayer] { [display.lowerRoot, content, display.upperRoot, display.liftRoot].compactMap { $0 } }
    private var makeHostField: LoomNativeControlFactory?
    private var focusWatch: NSKeyValueObservation?
    private let releasedNatives = NSHashTable<Element>.weakObjects()
    private var tracking: [NSTrackingArea] = [], hovers = false
    private var owesAppearance = false
    package override var userInterfaceLayoutDirection: NSUserInterfaceLayoutDirection {
        didSet {
            guard userInterfaceLayoutDirection != oldValue else { return }
            session.set(LoomDisplaySettings.directionSlot, .bool(userInterfaceLayoutDirection == .rightToLeft))
            needsLayout = true
        }
    }
    package var reducedMotion = false { didSet { if reducedMotion != oldValue { needsLayout = true } } }
    private lazy var frameClock = LoomFrameClock(view: self)
    private var stopFrames: (() -> Void)?
    package var composition: LoomApp.Value?
    private var textMenu: LoomTextMenuPresenter?, copyText: LoomTextCopier?, copyAttributedText: LoomAttributedTextCopier?
    private(set) var tooltips: LoomTooltips?
    var hapticState: LoomHapticState?
    var spokenParts: [LoomSpokenPart: LoomAccessibilityElement] = [:], spokenRevision: UInt64?
    var busyAnnouncement = LoomBusyAnnouncement(), busyAnnouncer: ((String) -> Void)?
    var hasBusyElement: Bool { session.handle?.motion.map { $0.flags & 2 != 0 } == true }

    init(page: Page, document: Document, context: LoomUIContext, values: [String: LoomApp.Value], frame: CGRect, images: LoomImageSource?,
         media: LoomNativeControlFactory? = nil, mediaMeasure: LoomNativeControlMeasure? = nil, layers: LoomHostedLayerFactory? = nil, source: LoomImageSource? = nil, trust: LoomTrust = .app, texts: LoomHostText? = nil) {
        self.page = page
        (imageSource, deliveredImages) = (source, images)
        layerFactory = layers
        hostMedia = media
        mediaFactory = document.has(.media) ? media ?? context.makeNativeControl : nil
        acceptsFocus = document.meta["acceptsFocus"]?.isTruthy ?? true
        backgroundToken = document.meta["background"]?.asString ?? "background"
        (base, tokens) = (context.theme, LoomDocumentTokenState(document: document, initialState: values))
        let theme = base.applyingDocumentTokens(document.meta, state: tokens.value)
        text = TextSystem(theme: theme, hostTextRegistry: texts)
        (text.hostTextTrust, text.images) = (trust, source)
        text.measureMedia = mediaMeasure
        text.measureNativeControl = context.measureNativeControl
        _ = LoomHaptics.installed
        session = .holding(document, context, LoomAccessibilityDisplay.seeded(values, for: document), text, trust)
        display = LoomMacDisplay(root: content, enabled: true)
        renderer = LoomPageLayers(theme: theme, root: content)
        renderer.scale = text.scale
        renderer.trust = trust
        renderer.images = source
        renderer.hostedLayers = layers
        super.init(frame: frame)
        _ = (LoomScrollRequest.installed, LoomOverlayEffects.installed)
        clipsToBounds = false
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        for plane in planes {
            plane.prepareLoomContent()
            layer?.addSublayer(plane)
        }
        (display.lowerRoot.zPosition, display.upperRoot.zPosition) = (LoomRaisedPlane.belowZ, 1)
        renderer.hostView = self
        finishShaders = display.bindShaders(passthrough: true)
        display.bindCaptureMasks()
        display.afterPresent = { [weak self] in
            if let self, !slots.mounts.isEmpty {
                if updateSlots().map({ !$0 || self.mountSlots() }) != true { needsLayout = true }
                pins.map(placePinnedSlots)
                followFades()
            }
            if let self, !renderer.liveGlassGroups.isEmpty { renderer.placeGlassGroups() }
            self?.thumbLenses.drop(all: false)
            self?.loadPassedPictures()
            self?.finishPresentedShaders()
            self?.reportScroll()
            self?.playPictures()
            self?.tooltips?.wait()
        }
        display.wantsFrames = { [weak self] in self?.setFrames($0) }
        display.shaderLayer = { [weak self] identifier, instance, frame, list in
            guard let self, let page = session.handle else { return nil }
            var unused: UInt8 = 0
            guard let bytes = try? loom_page_element_into(page.id, instance, &unused, 0).bytes() else { return nil }
            var reader = LoomRustReader(bytes)
            guard let layer = renderer.pageShader(&reader, list, size: frame.size, reusing: shaders[identifier]) else { return nil }
            shaders[identifier] = layer
            return layer
        }
        display.glassPress = LoomPageLayers.pressPane
        display.bindGradients(to: renderer.gradientSpaces)
        thumbLenses.show(on: display)
        display.maskImage = { [weak self] name, use in
            if let image = self?.text.theme.images?(name) { use(image) }
            else if LoomImageNames.isWatched(name) { self?.awaitedMasks.insert(name) }
        }
        display.wallpaperImage = { [weak self] name, kept, size, use in
            guard let self else { return nil }
            let theme = text.theme
            if let source = imageSource, !name.isEmpty, source.handles(name) {
                return LoomWallpaperPattern.show(name, from: source, kept: kept, size: size, scale: text.scale, use) { [weak self] in
                    self?.shaderGeneration &+= 1
                    self?.resourcesChanged()
                }
            }
            if name.isEmpty, case let .pattern(image, _, _, _, _)? = theme.wallpaper { use(image) }
            else if let image = theme.images?(name) { use(image) }
            return nil
        }
        display.resourceLayer = { [weak self] resource, identity, instance, name, frame, paint, textFlags in
            guard let self else { return nil }
            if !rowIcons.isEmpty, let button = rowIcons[name] { return button.holder }
            if resource == .text || paint || resource == .glass || resource == .glassGroup || resource == .control {
                var unused: UInt8 = 0
                guard let page = session.handle, let bytes = try? loom_page_element_into(page.id, instance, &unused, 0).bytes() else { return nil }
                var reader = LoomRustReader(bytes)
                if resource == .control {
                    guard bytes.first == NodeKind.particles.rawValue, let tail = reader.splitTail(), let element = reader.hostedLeaf(size: frame.size) else { return nil }
                    let layer = LoomLayer()
                    layer.bounds.size = frame.size
                    renderer.applyEmitter(layer, element, LoomHostedEmitter.read(tail)?.emitter)
                    return layer
                }
                if resource == .glass || resource == .glassGroup {
                    guard let rows = reader.rows() else { return nil }
                    let key = NSNumber(value: identity << 8 | UInt64(resource.rawValue))
                    let pane = renderer.pageSurface(rows, frame, group: resource == .glassGroup, scale: text.scale, reusing: panes.object(forKey: key))
                    panes.setObject(pane, forKey: key)
                    pane?.surface?.page = renderer
                    return pane
                }
                if paint {
                    var style = Style()
                    guard let leaf = reader.readLeaf(into: &style) else { return nil }
                    if resource == .text, let spec = style.textPath {
                        let box = text.box(style, font: leaf.font, foreground: leaf.foreground, maxWidth: frame.width)
                        let color = text.theme.color(leaf.foreground, default: "text")
                        let space = LoomRasterSpace.of(window), scale = text.scale
                        let animate = !reducedMotion && !TextLayer.reducesMotion()
                        let align = style.textAlign, fallbackAlign = style.pageTextFlow.align
                        return LoomMacPaintGrown(scale, .center, false) { layer, kept in
                            let bounds = CGRect(origin: .zero, size: frame.size)
                            guard bounds.width > 0, bounds.height > 0 else {
                                (kept as? TextPathLetters)?.remove()
                                layer.contents = nil
                                return nil
                            }
                            var current = kept as? TextPathLetters
                            var carried: CGFloat = 0
                            if let old = current, !old.matches(box, color, frame.size, scale) || !old.builtFor(spec) || old.moves != animate {
                                carried = old.travelled(spec, on: layer) ?? 0
                                old.remove()
                                current = nil
                            }
                            if current == nil {
                                guard let made = TextPathLetters(box: box, spec: spec, color: color, bounds: bounds, scale: scale, inset: Insets(), align: align, space: space) else {
                                    layer.contents = TextRasterizer.raster(box, color: color, size: frame.size, scale: scale, inset: Insets(), align: fallbackAlign, space: space, direct: true)
                                    return box
                                }
                                current = made
                            }
                            guard let letters = current else { return nil }
                            layer.contents = nil
                            if letters.container.superlayer !== layer { layer.addSublayer(letters.container) }
                            letters.place(spec, bounds: bounds, animate: animate, carried: carried)
                            return letters
                        }
                    }
                    return LoomRustPage.directLeaf(text, renderer, resource, style, leaf.font, leaf.foreground, frame.size, textFlags, always: true)
                }
                return nil
            }
            if resource == .media, let element = slots.mounts[identity]?.element ?? artwork(identity, instance, name, frame.size) {
                let previous = element.renderObject as? LoomHostedLayer
                if let hosted = previous ?? (name.hasPrefix("frames:") ? LoomFramesLayer() : layerFactory?(element)) {
                    if previous == nil {
                        element.renderObject = hosted
                        hosted.mount(in: self)
                    }
                    LoomHostedLayersPlan.syncLayer(hosted, element: element, bounds: CGRect(origin: .zero, size: frame.size),
                        previousSize: previous?.layer.bounds.size, scale: text.scale, space: LoomRasterSpace.of(window), theme: text.theme)
                    (hosted as? LoomHostedPlaybackLayer)?.tell({ [weak self] in self?.session }, as: identity)
                    return hosted.layer
                }
            }
            let layer = CALayer()
            if resource == .media, self.media != nil || childDocuments[name] != nil {
                mediaPlaces.setObject(layer, forKey: NSNumber(value: identity))
                return layer
            }
            layer.contentsScale = text.scale
            layer.actions = ["contents": NSNull()]
            if resource == .picture, name.hasPrefix(LoomFlights.ghostPrefix) {
                layer.contents = LoomFlights.ghost(named: name)
                return layer
            }
            var style = Style(), leaf: (kind: NodeKind, font: FontSpec, foreground: ColorRef?)?
            if resource == .picture, !name.isEmpty, let page = session.handle {
                var unused: UInt8 = 0
                guard let bytes = try? loom_page_element_into(page.id, instance, &unused, 0).bytes() else { return layer }
                var reader = LoomRustReader(bytes)
                leaf = reader.readLeaf(into: &style)
                if leaf == nil { return layer }
            }
            let picture = style.leafImage, tint = ImageLayer.ownTint(style, theme: text.theme)
            if leaf != nil, ImageLayer.clips(picture.mode) { layer.masksToBounds = true }
            if let images = deliveredImages ?? imageSource, images.handles(name) {
                let transforms = imageSource?.appliesTransforms(name) == true
                if leaf != nil, !transforms { layer.contentsGravity = ImageLayer.ordinaryGravity(picture.mode) }
                let options = LoomImageOptions(contentMode: picture.mode.isEmpty ? "fill" : picture.mode), scale = text.scale
                let show: (CGImage?, Bool) -> Void = { [weak self, weak layer] image, animated in
                    guard let layer else { return }
                    if image != nil { self?.renderer.noteShown(imageNamed: name) }
                    let shade = picture.linearGray && tint == nil ? image.map(LoomLinearGray.image) : image
                    layer.contents = tint.flatMap { tint in shade.flatMap { ImageLayer.tinted($0, tint, grey: picture.greyTint) } } ?? shade
                    if animated, image != nil, self?.reducedMotion == false {
                        let fade = CABasicAnimation(keyPath: "contents")
                        fade.duration = LoomSourceImageState<CGImage>.arrivalFade
                        layer.add(fade, forKey: "contents")
                    }
                }
                let load = { [weak layer] in
                    guard let layer else { return }
                    layer.setValue(images.loadImage(name, size: frame.size, scale: scale, options: options, update: show), forKey: "loomMediaRequest")
                }
                if !renderer.hasShown(imageNamed: name), fliesPast(instance), !images.hasReadyImage(name, size: frame.size, scale: scale, options: options) {
                    passedPictures.append(load)
                } else {
                    load()
                }
            } else if let leaf {
                layer.contentsGravity = ImageLayer.gravity(picture.mode)
                let shown = LoomSymbolStyle.fallback(picture.symbol, name: name) ?? name
                paintPicture(shown, in: layer, style, leaf, frame.size)
                if LoomImageNames.isWatched(shown) {
                    watchedPictures.setObject(LoomWatchedPicture(name: shown, style: style, leaf: leaf, size: frame.size), forKey: layer)
                }
            } else {
                layer.contents = text.theme.images?(name)
            }
            return layer
        }
        show(document, on: page, context)
    }

    private var passedPictures: [() -> Void] = []
    private func fliesPast(_ instance: UInt32?) -> Bool {
        session.handle?.observe([.string("fliesPast"), instance.map { .int(Int($0)) } ?? .null])?.firstFlag == true
    }
    private func loadPassedPictures() {
        guard !passedPictures.isEmpty, !fliesPast(nil) else { return }
        let loads = passedPictures
        passedPictures = []
        loads.forEach { $0() }
    }
    private let watchedPictures = NSMapTable<CALayer, LoomWatchedPicture>.weakToStrongObjects()
    private var awaitedMasks: Set<String> = []
    private func paintPicture(_ name: String, in layer: CALayer, _ style: borrowing Style, _ leaf: LoomWatchedPicture.Leaf, _ size: CGSize) {
        let fallback = name == style.image ? nil : name, theme = text.theme
        let resolved = ImageLayer.resolvePlain(style, font: leaf.font, foreground: leaf.foreground, name: name, symbolFallback: fallback,
            size: size, scale: text.scale, theme: theme, space: nil, tint: ImageLayer.ownTint(style, theme: theme))
        layer.contentsCenter = resolved?.center ?? ImageLayer.fullCenter
        layer.contents = resolved?.image
    }
    func repaintPictures(_ names: Set<String>) {
        if !awaitedMasks.isDisjoint(with: names) {
            awaitedMasks.subtract(names)
            resourcesChanged()
        }
        guard watchedPictures.count > 0, let layers = watchedPictures.keyEnumerator().allObjects as? [CALayer] else { return }
        LoomLayerTransaction.still {
            for layer in layers {
                guard let picture = watchedPictures.object(forKey: layer), names.contains(picture.name) else { continue }
                paintPicture(picture.name, in: layer, picture.style, picture.leaf, picture.size)
            }
        }
    }

    private func show(_ document: Document, on page: Page, _ context: LoomUIContext) {
        watchMediaData()
        renderer.glassFactory = context.makeGlass
        renderer.glassGroupFactory = context.makeGlassGroup
        display.providesTextFields = context.makeNativeControl != nil && context.nativeControls.contains(.textField)
        makeHostField = display.providesTextFields && document.uses(.rich) ? context.makeNativeControl : nil
        (textMenu, copyText, copyAttributedText) = (context.textMenu, context.copyText, context.copyAttributedText)
        pins = document.hasRowPins ? LoomRowPins(view: self) : nil
        display.raisesInScrolls = document.meta["aboveNativesInScrolls"]?.isTruthy == true
        session.delegate = self
        LoomAccessibilityDisplay.adopt(session)
        tooltips?.show([])
        tooltips = document.uses(.tooltip) ? LoomTooltips(self) { [weak self] in self?.syncTooltips() } : nil
        spokenParts.values.forEach { $0.silence() }
        (spokenParts, spokenRevision) = ([:], nil)
        renderer.loadShaders(of: document) { [weak self] in
            self?.shaderGeneration &+= 1
            self?.needsLayout = true
        }
        if document.uses(.scene3d) {
            display.sceneModel = LoomPlugins.sceneModel
            display.sceneChanged = { [weak self] in self?.resourcesChanged() }
        }
        session.onPageRetired = { [weak self, weak page] in
            self?.setFrames(false)
            self?.awaitScroll(nil)
            self?.pinRows(to: nil)
            self?.dropReveal()
            self?.releaseFlights()
            self?.releaseSlots()
            self?.releaseShaders()
            self?.guardTyping(focused: false)
            self?.secretInputs.values.forEach { $0.field.follow(nil) }
            page?.close()
        }
        let types = session.dropTargets ? LoomDropContents.types : document.has(.textField) ? [.string] : []
        if types.isEmpty { unregisterDraggedTypes() } else { registerForDraggedTypes(types) }
        if document.has(.textField) { LoomTextKitEditor.registerServiceTypes() }
        guardsTyping = document.uses(.secure) || document.has(.codeField)
    }

    func replace(_ document: Document, on next: Page, context: LoomUIContext, values: [String: LoomApp.Value], images: LoomImageSource?) throws {
        guard !session.answering, !presenting else { throw PageFailure(.busy, .update) }
        let opening = LoomRustSession.holding(document, context, LoomAccessibilityDisplay.seeded(values, for: document), text, trust, replacing: session)
        guard opening.pageSession != nil else { throw PageFailure(opening.failure, operation: .update) }
        awaited = nil
        change(to: next, opening)
        (deliveredImages, opened) = (images, false)
        tokens = LoomDocumentTokenState(document: document, initialState: values)
        show(document, on: next, context)
        mediaFactory = document.has(.media) ? mediaFactory ?? hostMedia ?? context.makeNativeControl : mediaFactory
        if let name = document.meta["background"]?.asString { backgroundToken = name }
        if let focus = document.meta["acceptsFocus"] { acceptsFocus = focus.isTruthy }
        if scrollElasticity != .automatic { sendElasticity() }
        dress(context.theme)
        paintBackground()
        (owesAppearance, needsLayout) = (true, true)
        watchFocus()
    }

    func releaseReusableMedia() {
        for control in reusableMedia.values.joined() {
            (control as? LoomNativePlaybackControl)?.setPlayable(false)
            undress(control.view)
            control.mountHost.removeFromSuperview()
        }
        reusableMedia = [:]
    }

    package required init?(coder: NSCoder) { nil }
    deinit {
        releaseSlots()
        releaseReusableMedia()
        releaseShaders()
        holdSecureEntry(false)
        if session.keepsTimers { session.cancelScheduledActions() }
    }

    package override var isFlipped: Bool { true }
    package override func makeBackingLayer() -> CALayer { session.document.isBlank ? super.makeBackingLayer() : LoomRootLayer() }
    package var allowsHitTest: ((CGPoint) -> Bool)?, claimsHitBeforeSubviews: ((CGPoint) -> Bool)?, claimsUnhandledHit: ((CGPoint) -> Bool)?
    package var hitTestRegions: [CGRect]?, passesThroughNonInteractive = false, passesThroughUnpainted = false
    package override func hitTest(_ point: CGPoint) -> LoomPlatformView? { hostHitTest.map { $0(point) { routedHit(point) } } ?? routedHit(point) }
    private func artwork(_ identity: UInt64, _ instance: UInt32, _ name: String, _ size: CGSize) -> Element? {
        guard layerFactory != nil, name.hasPrefix("layer:"), let page = session.handle else { return nil }
        var unused: UInt8 = 0
        guard let bytes = try? loom_page_element_into(page.id, instance, &unused, 0).bytes() else { return nil }
        var reader = LoomRustReader(bytes)
        guard let element = reader.hostedLeaf(size: size) else { return nil }
        if let old = artworks.updateValue(element, forKey: identity) {
            if old.style.image == element.style.image { element.renderObject = old.renderObject } else { releaseSlot(old) }
        }
        return element
    }
    private func routedHit(_ point: CGPoint) -> LoomPlatformView? {
        routeHit(at: convert(point, from: superview), overflowing: {
            childDocuments.isEmpty ? nil : slots.mounts.values.lazy.compactMap { self.childDocumentControl(of: $0.element)?.overflowingHit(at: point, from: self.superview) }.first
        }, native: {
            let p = convert(point, from: superview)
            guard let hit = super.hitTest(point), hit !== self else { return super.hitTest(point) }
            let outer = superview, mounted = slots.mounts.compactMap { id, mount in (mount.element.renderObject as? LoomNativeControl).map { ($0, mount.element, placed[id]?.clips ?? []) } }
            let found = LoomNativeHitWalk(root: self, rootHit: self, owner: self, parent: { $0.superview }, children: { $0.subviews },
                                          passes: { view, isItself in
                                              guard let (control, element, clips) = mounted.first(where: { $0.0.view === view }) else { return nil }
                                              return control.hitPolicy.passes(isHitItself: isItself, isClipped: LoomHitClip.cuts(p, off: element, owners: clips) { $0.frame })
                                          },
                                          hit: { $0.hitTest($1.convert(point, from: outer)) }, raisedHit: { _ in nil }).resolve(hit)
            guard let found, found !== self, !mounted.contains(where: { ($0.0.view.layer?.zPosition ?? 0) > 0 && found.isDescendant(of: $0.0.view) }) else { return found }
            return session.handle?.observe([.string("foreground"), .double(p.x), .double(p.y)])?.firstFlag == true ? self : found
        })
    }
    package override var acceptsFirstResponder: Bool { acceptsFocus || isEditable }
    package override var mouseDownCanMoveWindow: Bool {
        guard let window else { return super.mouseDownCanMoveWindow }
        return !hitsControl(at: convert(window.mouseLocationOutsideOfEventStream, from: nil)) && super.mouseDownCanMoveWindow
    }
    package override weak var documentTextInput: LoomDocumentTextInput? {
        didSet { layerContentsRedrawPolicy = documentTextInput == nil ? .never : .duringViewResize }
    }
    package var loomCallOrigin: AnyObject { self }
    package func loomRuntime(_ runtime: LoomRustSession, emitted name: String, args: [LoomApp.Value]) { page?.emit(name, args) }
    package func loomRuntimeNeedsFlush(_ runtime: LoomRustSession) {
        needsLayout = true
        if window == nil { DispatchQueue.main.async { [weak self] in self?.updateNow() } }
    }
    package func loomRuntimeWillScheduleActions(_ runtime: LoomRustSession) {
        guard !endsTimersWithWindow else { return }
        endsTimersWithWindow = true
        NotificationCenter.default.addObserver(self, selector: #selector(windowWillClose(_:)), name: NSWindow.willCloseNotification, object: nil)
    }
    private var endsTimersWithWindow = false
    @objc private func windowWillClose(_ notification: Notification) {
        guard let window, notification.object as? NSWindow === window else { return }
        session.endTimers()
    }

    func apply(_ environment: LoomApp.Environment, context: LoomUIContext?) {
        userInterfaceLayoutDirection = environment.direction == .rightToLeft ? .rightToLeft : .leftToRight
        reducedMotion = environment.reducedMotion
        if let context {
            dress(context.theme)
            renderer.glassFactory = context.makeGlass
            renderer.glassGroupFactory = context.makeGlassGroup
            (textMenu, copyText, copyAttributedText) = (context.textMenu, context.copyText, context.copyAttributedText)
            (session.environment as? ContextEnvironment)?.refresh(context)
            session.refreshEnvironment()
        }
        session.set(LoomDisplaySettings.motionSlot, .bool(reducedMotion))
        paintBackground()
        present(appearance: true)
    }

    package var aboveNativesInScrolls: Bool {
        get { display.raisesInScrolls }
        set { if display.raisesInScrolls != newValue { display.raisesInScrolls = newValue; needsLayout = true } }
    }
    package var theme: LoomTheme { base }
    package func replaceTheme(_ next: LoomTheme) {
        dress(next)
        owesAppearance = true
        resourcesChanged()
    }
    package var backgroundToken: String { didSet { paintBackground() } }
    private func paintBackground() { display.backgroundColor = text.theme.colorOrNil(.token(backgroundToken)) }

    private let themeListeners = LoomThemeListeners()
    package var loomBackingScale: LoomApp.Value { .double(text.scale) }
    package func notifyThemeListeners() { themeListeners.notify() }
    package weak var scaleController: LoomWindowScale?
    package var isRescaling: Bool { get { renderer.rescaling } set { renderer.rescaling = newValue } }
    package var renderMargins: (create: CGFloat, keep: CGFloat) = (0, 0)
    package private(set) var renderPasses = 0
    package var isCommitted: Bool { renderPasses > 0 }
    package var hostedAccessibilityList: LoomHostedAccessibilityList?
    package func prepareScale(_ metrics: LoomInterfaceScale) -> Bool {
        renderer.interfaceScale = metrics.factor
        guard text.scale != metrics.density else { return false }
        text.scale = metrics.density
        renderer.scale = metrics.density
        return true
    }
    package func renderAtNewScale() {
        needsLayout = true
        updateNow()
    }
    package func loomObserveTheme(_ changed: @escaping () -> Void) -> () -> Void { themeListeners.add(changed) }
    private func dress(_ theme: LoomTheme) {
        let changes = base.identity != theme.identity || base.isDark != theme.isDark
        defer { if changes { themeListeners.notify() } }
        base = theme
        tokens.read(from: session)
        text.theme = theme.applyingDocumentTokens(session.document.meta, state: tokens.value)
        renderer.theme = text.theme
    }

    package var liftsContentOverMedia = false { didSet { if liftsContentOverMedia != oldValue { needsLayout = true } } }
    package var pagerBlocksSwipeBack: Bool {
        updateNow()
        return session.handle?.observe([.string("pagerBlocksSwipeBack")])?.firstFlag == true
    }
    package var pausesWhenInactive = false { didSet { if pausesWhenInactive != oldValue { syncInactivePause() } } }
    private weak var followedWindow: NSWindow?
    let thumbLenses = LoomThumbLenses()
    func windowStateChanged() {
        syncInactivePause()
        guardTyping()
        refreshInlinePlayback()
        renderer.setWindowInactive(loomWindowState(LoomMaterialTemplates.isInactiveWindow) ?? false)
        guard renderer.dustFrozen != freezesWindowParticles || session.document.uses(.glassWave) || selectedPageText != nil else { return }
        renderer.dustFrozen = freezesWindowParticles
        needsLayout = true
    }
    private func syncInactivePause() {
        if pausesWhenInactive, window?.isKeyWindow == false {
            for plane in planes { LoomInactivePauseTree.pauseRepeating(in: plane, store: renderer) }
        } else {
            for layer in renderer.pausedLayers.allObjects { layer.resumeAnimations() }
            renderer.pausedLayers.removeAllObjects()
        }
    }

    package override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        _ = LoomWindowActivity.shared.follow(window, insteadOf: followedWindow, for: self)
        followedWindow = window
        windowStateChanged()
        renderer.space = LoomRasterSpace.of(window)
        if let window { LoomWindowScale.shared.attach(self, to: window) }
        setFrames(false)
        if window != nil { needsLayout = true } else {
            closeWindowOverlays()
            endActionsOutsideAWindow()
        }
        watchFocus()
        windowAttachment &+= 1; onWindowChange?(.attachment(window))
    }
    private func watchFocus() {
        focusWatch = makeHostField == nil ? nil : window?.observe(\.firstResponder) { [weak self] _, _ in
            if Thread.isMainThread { self?.publishFocusedField() } else { DispatchQueue.main.async { self?.publishFocusedField() } }
        }
    }

    package override func viewDidHide() { super.viewDidHide(); setFrames(false); refreshInlinePlayback(); onHostHide?() }
    package override func viewDidUnhide() { super.viewDidUnhide(); needsLayout = true; refreshInlinePlayback(); onHostUnhide?() }
    package override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        renderer.space = LoomRasterSpace.of(window)
        needsLayout = true
        if let window { onWindowChange?(.backingProperties(window)) }
    }
    package var onHostLayout: (() -> Void)?, onWindowWillChange: ((NSWindow?) -> Void)?, onHostScrollWheel: ((LoomPlatformEvent) -> Bool)?, onUnconsumedScrollWheel: ((LoomPlatformEvent) -> Bool)?, onHostMagnify: ((LoomPlatformEvent) -> Bool)?
    package override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        guard content.bounds.size != newSize else { return }
        needsLayout = true
        if isCommitted, !bounds.isEmpty { resizePlanes() }
    }
    private func resizePlanes() {
        let previous = content.bounds.size
        for plane in planes { plane.bounds.size = bounds.size }
        onFrameSizeChange?(previous, bounds.size)
        session.publishViewSize(bounds.size)
    }
    package var onLiveResize: ((LoomLiveResizeEvent) -> Void)?
    package var isLiveResizing: Bool { inLiveResize || window?.inLiveResize == true }
    package override func viewWillStartLiveResize() { super.viewWillStartLiveResize(); onLiveResize?(.began) }
    package override func viewDidEndLiveResize() { super.viewDidEndLiveResize(); onLiveResize?(.ended) }

    package override func layout() {
        super.layout()
        presenting = true
        defer { presenting = false }
        for _ in 0 ..< 3 {
            asked = false
            present()
            if !asked, !session.hasPendingChanges { break }
        }
        guardTyping()
        if !secretInputs.isEmpty { followSecretFields() }
        placing = true
        onHostLayout?()
        placing = false
        guard asked else { return }
        asked = false
        DispatchQueue.main.async { [weak self] in self?.needsLayout = true }
    }
    private func syncTooltips() {
        guard page?.closed == false, let answer = session.handle?.observe(LoomTooltipRegion.question(bounds) + [.null, .double(0)]) else { return }
        tooltips?.show(LoomTooltipRegion.read(answer) ?? [])
    }
    package override func viewWillMove(toWindow next: NSWindow?) {
        if next !== window { onWindowWillChange?(next) }
        super.viewWillMove(toWindow: next)
    }
    private func setFrames(_ wanted: Bool) {
        if !wanted { stopFrames?(); stopFrames = nil }
        else if stopFrames != nil { frameClock.refresh() }
        else {
            stopFrames = frameClock.add(maxFps: 0) { [weak self] _ in
                guard let self else { return }
                if display.advance(to: Date().timeIntervalSince1970 + frameClock.frameTarget - CACurrentMediaTime()) { needsLayout = true }
                if landing != nil || !scrollFollowers.isEmpty { reportScroll() }
            }
        }
    }
    package func loomFrames(maxFps: Double, _ tick: @escaping (Double) -> Void) -> () -> Void { frameClock.add(maxFps: maxFps, untrusted: trust == .untrusted, tick) }
    package var hasPendingUpdate: Bool { needsLayout || session.hasPendingChanges }
    package var isUpdating: Bool { presenting }
    private var gathers = false, owesUpdate = false
    package func performPresentationUpdate(_ changes: () -> Void) {
        guard !gathers else { return changes() }
        (gathers, owesUpdate) = (true, false)
        changes()
        gathers = false
        if owesUpdate { updateNow() }
    }
    package func updateNow() {
        if gathers { return owesUpdate = true }
        if placing {
            guard asked || session.hasPendingChanges else { return }
            asked = false
            present()
            return
        }
        if session.hasPendingChanges { needsLayout = true }
        if needsLayout { layoutSubtreeIfNeeded() }
    }

    package func interactiveRegion(at point: CGPoint) -> (id: String, frame: CGRect)? {
        guard self.page?.closed == false, let page = session.handle, var hit = page.observe([.string("tap"), .double(point.x), .double(point.y)]),
              let key = hit.integer(8), hit.integer(4) != nil, hit.double() != nil, hit.double() != nil, let frame = hit.rect(),
              var name = page.observe([.string("elementName"), .int(Int(truncatingIfNeeded: key))]), let id = name.text(), !id.isEmpty else { return nil }
        return (id, frame)
    }

    package func shake(id: String, silent: Bool) {
        if let field = hostField(id: id) { return field.input.shake(silent: silent) }
        shakeLayers(id: id)
        if silent { send([.int(16), .string(id), .int(2)]) }
        else {
            if session.document.has(.textField) { _ = focusField(id: id, selectAll: true) }
            LoomModalMorph.beep()
        }
    }
    package func shakeWhole(id: String) {
        shakeLayers(id: id)
        LoomModalMorph.beep()
    }
    private func shakeLayers(id: String) {
        updateNow()
        namedLayers(id: id, captures: false)?.forEach { $0.shakeSideways() }
        guard !slots.mounts.isEmpty, var inside = session.handle?.observe([.string("mediaInside"), .string(id)]) else { return }
        while let key = inside.integer(8) {
            if let layer = (slots.mounts[key]?.element.renderObject as? LoomNativeControl)?.view.layer { layer.shakeSideways() }
        }
    }
    private func hostField(id: String) -> (element: Element, input: LoomNativeTextInput)? {
        guard makeHostField != nil, !id.isEmpty else { return nil }
        updateNow()
        guard var reply = session.handle?.observe([.string("firstEditor"), .string(id)]), let key = reply.integer(8),
              let element = slots.mounts[key]?.element, let input = element.renderObject as? LoomNativeTextInput else { return nil }
        return (element, input)
    }
    package func pulseFocus(id: String, since: TimeInterval) {
        updateNow()
        for layer in attachmentLayers(id: id) { LoomRevealMotion.pulse(layer, since: since) }
    }
    private var awaited: (id: String, flash: Bool)?
    package func revealWhenReady(id: String, flash: Bool) {
        awaited = (id, flash)
        DispatchQueue.main.async { [weak self] in self?.revealAwaited() }
    }
    private func revealAwaited() {
        guard let next = awaited else { return }
        awaited = nil
        updateNow()
        if !reveal(id: next.id, animated: true, flash: next.flash), awaited == nil { awaited = next }
    }
    package func measurePage(in size: CGSize) -> CGSize {
        let limits = [size.width, size.height].map { LoomApp.Value.double($0.isFinite ? $0 : -1) }
        var reply = session.handle?.observe([.string("measure")] + limits + [surface[7], .double(text.scale), .double(1), .bool(userInterfaceLayoutDirection == .rightToLeft)])
        return reply?.size() ?? .zero
    }
    package func revealMinimalWhenReady(id: String, edge: String, previous: String?) {
        guard let edge = LoomRevealEdge(rawValue: edge) else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, page?.closed == false else { return }
            updateNow()
            guard let handle = session.handle else { return }
            if handle.enqueueScroll(id, kind: edge == .top ? 5 : 6, anchor: previous ?? "", animated: !reducedMotion) { present() }
        }
    }

    private func namedLayers(id: String, captures: Bool = true) -> [LoomPlatformLayer]? {
        guard !id.isEmpty, self.page?.closed == false, let page = session.handle,
              !captures || page.observe([.string("captureAllowed"), .string(id), .bool(true)])?.firstFlag == true,
              var target = page.observe([.string("namedLayer"), .string(id)]), let key = target.integer(8),
              let node = target.integer(4), let ordinal = target.integer(4) else { return nil }
        if LoomFlights.landings.contains(where: { $0.page === self && $0.identity == key }) { return nil }
        if let layer = pins?.layers[key] { return [layer] }
        return display.layers(page: page.id, node: UInt32(node), ordinal: UInt32(ordinal))
    }

    package func attachmentLayer(id: String) -> LoomPlatformLayer? {
        let layers = attachmentLayers(id: id)
        return layers.count == 1 ? layers[0] : nil
    }
    package func attachmentLayers(id: String) -> [LoomPlatformLayer] { namedLayers(id: id) ?? [] }

    package func snapshot(id: String, scale: CGFloat?) -> LoomPixelImage? {
        let scale = scale ?? text.scale
        guard let layer, let frame = pageRect(id: id, skipHidden: true), LoomElementPicturePlan.fits(frame.size, scale: scale),
              let layers = namedLayers(id: id) else { return nil }
        let shaderFrames = LoomShaders.snapshotFrames(under: layers), held = concealed[id] ?? []
        defer { LoomLayerTransaction.still { shaderFrames.forEach { $0.removeFromSuperlayer() } } }
        return LoomInteractionRules.whileShown(!held.isEmpty, { hidden in LoomLayerTransaction.still { held.forEach { $0.isHidden = hidden } } }) {
            LoomLayerSnapshot.image(of: layers, in: frame, relativeTo: layer, scale: scale)
        }
    }

    private var proxies: [String: LoomInteractionView] = [:], concealed: [String: Set<CALayer>] = [:]
    package func interactionView(id: String) -> LoomPlatformView? {
        updateNow()
        guard let frame = pageRect(id: id), LoomInteractionRules.hasProxy(frame, in: bounds) else {
            if proxies[id]?.isHeld == false { proxies.removeValue(forKey: id)?.detach() }
            return nil
        }
        let proxy = proxies[id] ?? LoomInteractionView(host: self, elementId: id)
        proxies[id] = proxy
        proxy.place(frame, cornerRadius: attachmentLayers(id: id).roundness(of: frame.size) ?? 0)
        if proxy.superview !== self { addSubview(proxy) }
        return proxy
    }
    package func setInteractionHidden(_ hidden: Bool, id: String) {
        conceal(hidden, id: id)
        if !hidden { proxies.removeValue(forKey: id)?.detach() }
    }
    func conceal(_ hidden: Bool, id: String) {
        let previous = concealed[id] ?? [], layers = hidden ? Set(namedLayers(id: id, captures: false) ?? []) : []
        concealed[id] = hidden ? layers : nil
        LoomLayerTransaction.still {
            for layer in previous.subtracting(layers) { layer.isHidden = false }
            for layer in layers where !layer.isHidden { layer.isHidden = true }
        }
    }

    package var traceFrame: ((LoomMacPageView) -> Void)?

    package func snapshotImage(scale: CGFloat) -> LoomPixelImage? {
        updateNow()
        return layer.flatMap { LoomLayerSnapshot.image(of: $0.sublayers ?? [], in: bounds, relativeTo: $0, scale: scale) }
    }

    package func artworkImage(source: String, scale: CGFloat) -> LoomPixelImage? {
        updateNow()
        guard scale > 0, let layer, let frame = pageRect(id: source, skipHidden: false), let layers = namedLayers(id: source), let plane = layers.first?.superlayer else { return nil }
        return LoomLayerSnapshot.image(of: layers, in: plane.convert(frame, from: layer), relativeTo: plane, scale: scale)
    }

    package func reveal(id: String, animated: Bool, flash: Bool) -> Bool {
        guard !id.isEmpty, page?.closed == false, let handle = session.handle,
              handle.enqueueScroll(id, kind: 4, value: text.scale, animated: animated && !reducedMotion) else { return false }
        present()
        guard session.handle === handle, let frame = pageRect(id: id, skipHidden: true) else { return false }
        if flash { _ = LoomRevealMotion.flash(frame: frame, color: LoomRevealRuntimePlan.lightColor(text.theme), delay: 0, in: content) }
        return true
    }

    func requestScroll(_ request: LoomScrollRequest) {
        guard page?.closed == false, let handle = session.handle else { return }
        let taken = request.enqueue { handle.enqueueScroll($0, kind: $1, anchor: $2, value: $3, animated: $4 && !reducedMotion, duration: $5) }
        if taken { loomRuntimeNeedsFlush(session) }
    }

    private var scrollInsets: (top: CGFloat, bottom: CGFloat)?
    package func setScrollInsets(top: CGFloat, bottom: CGFloat) {
        guard scrollInsets.map({ $0 == (top, bottom) }) != true else { return }
        scrollInsets = (top, bottom)
        needsLayout = true
    }
    package var scrollElasticity = LoomScrollElasticity.automatic {
        didSet { if scrollElasticity != oldValue { sendElasticity() } }
    }
    private func sendElasticity() { session.pointer([.int(23), .bool(scrollElasticity != .none)], window: .zero, flags: 0, time: Date().timeIntervalSince1970) }
    private var onPageScroll: ((any LoomScrollMetrics) -> Void)?, shownScroll: CGPoint?
    package func followPageScroll(_ report: @escaping (any LoomScrollMetrics) -> Void) { (onPageScroll, shownScroll) = (report, pageScroll?.scrollOffset) }
    private var landing: (goal: CGFloat?, reply: (Bool) -> Void)?
    func awaitScroll(_ reply: ((Bool) -> Void)?) {
        let replaced = landing
        landing = reply.map { (nil, $0) }
        replaced?.reply(false)
    }
    private(set) var scrollFollowers = LoomThemeListeners()
    private func reportScroll() {
        scrollFollowers.notify()
        guard onPageScroll != nil || landing != nil, page?.closed == false, let scroll = LoomPageScroll(session.handle) else { return }
        defer { land(scroll) }
        guard let onPageScroll, scroll.scrollOffset != shownScroll else { return }
        let moved = shownScroll != nil
        shownScroll = scroll.scrollOffset
        if moved { onPageScroll(scroll) }
    }

    private func land(_ scroll: LoomPageScroll) {
        guard let landing else { return }
        if let goal = scroll.goal { self.landing?.goal = goal; return }
        self.landing = nil
        landing.reply(landing.goal.map { abs($0 - scroll.scrollOffset.y) < 0.5 } ?? true)
    }

    package var surface: [LoomApp.Value] {
        surface(flags: LoomRustPage.hostFlags(session.document, reducedMotion, frozen: renderer.dustFrozen) | (liftsContentOverMedia && media != nil ? 2097152 : 0),
                isRightToLeft: isRightToLeftLayout, insets: scrollInsets, resources: shaderGeneration, hostsFields: makeHostField != nil, showsFields: display.providesTextFields, fieldInset: textFieldInset)
    }

    private func present(appearance changed: Bool = false) {
        owesAppearance = owesAppearance || changed
        guard let handle = session.handle, page?.closed == false else { return }
        if bounds.isEmpty {
            if session.hasPendingChanges { session.deferFlushForRust(); onUpdate?(LoomMetrics()) }
            return
        }
        if let window, prepareScale((scaleController ?? .shared).metrics(for: window)) { notifyThemeListeners() }
        if content.bounds.size != bounds.size { resizePlanes() }
        let changed = session.hasPendingChanges || session.dirty
        session.deferFlushForRust()
        if tokens.isStale(in: session) { dress(base) }
        var theme = base
        let appearance = owesAppearance
        let applied = session.render(surface, [], theme: appearance ? (LoomRustSession.colors(theme), LoomWallpaperMode.packet((theme.wallpaper, theme.wallpaperPhase))) : nil, pins: pins?.prepare())
        guard applied, session.handle === handle else { session.onPagePresentation?(false); return }
        renderPasses += 1
        owesAppearance = false
        if let provider = theme.wallpaperProvider, session.document.uses(.gradient), handle.observe([.string("needsWallpaper")])?.firstFlag == true {
            let wallpaper = provider()
            (theme.wallpaper, theme.wallpaperPhase, theme.wallpaperProvider) = (wallpaper.mode, wallpaper.phase, nil)
            dress(theme)
            guard session.render(surface, [], theme: (LoomRustSession.colors(theme), LoomWallpaperMode.packet(wallpaper)), pins: pins?.prepare()), session.handle === handle else {
                session.onPagePresentation?(false)
                return
            }
        }
        if catchFlights() {
            guard session.render(surface, [], pins: pins?.prepare()), session.handle === handle else { session.onPagePresentation?(false); return }
        }
        let flying = routeFlights(on: handle.id)
        let changedSlots = session.document.has(.media) || makeHostField != nil ? updateSlots() : false
        let shown = changedSlots != nil && display.present(page: handle.id, scale: text.scale) != .fallback
        if shown, !renderer.liveGlassGroups.isEmpty { renderer.placeGlassGroups() }
        if !shown {
            releaseSlots()
            releaseShaders()
            _ = session.request([.string("mediaChanged"), .null])
        }
        let mounted = shown && (changedSlots != true && !appearance || mountSlots())
        if mounted {
            coverLandings(flying, on: handle.id)
            if let lifted = display.liftRoot, lifted.superlayer == nil {
                lifted.prepareLoomContent()
                (lifted.zPosition, lifted.bounds.size) = (3, bounds.size)
                (projection ?? layer)?.addSublayer(lifted)
            }
            for (id, element) in artworks where (element.renderObject as? LoomHostedLayer)?.layer.superlayer == nil {
                releaseSlot(element)
                artworks[id] = nil
            }
            pins?.show(on: display)
            notePinnedRowsRendered()
            followFades()
        }
        if mounted, !opened, window != nil {
            opened = true
            session.setStructuralAnimation(structuralAnimation)
            if rigidListRows || listMoveBackdrop != nil { configureRowMoves() }
        }
        thumbLenses.drop(all: false)
        if mounted {
            loadPassedPictures()
            finishPresentedShaders()
            reportScroll()
            playPictures()
            if reveal != nil { noteReveal() }
            tooltips?.wait()
            session.retirePageRows()
            if session.hasBusy { syncBusyAnnouncement() }
            if changed, !spokenParts.isEmpty { NSAccessibility.post(element: self, notification: .layoutChanged) }
            if pausesWhenInactive { syncInactivePause() }
        }
        session.onPagePresentation?(mounted)
        if mounted && changed && page?.closed == false {
            checkSpelling()
            if let awaited { revealWhenReady(id: awaited.id, flash: awaited.flash) }
            onUpdate?(LoomMetrics())
        }
        if mounted { traceFrame?(self) }
    }

    var isLive: Bool { page?.closed == false }
    var flightView: LoomPlatformView { self }
    var flightSession: LoomRustSession? { session }
    var flightImages: LoomImageSource? { deliveredImages ?? imageSource }
    func showRoutesAgain() { if routesFlights || window == nil { needsLayout = true } else { present() } }

    package func present(_ id: String, in host: LoomPresentationHost?) {
        guard presented?.host !== host || presented?.id != id else { return }
        presented?.host.page = nil
        presented = host.map { (id, $0) }
        host?.page = self
        slots.invalidate()
        resourcesChanged()
    }

    private func routePresented(on page: UInt64, _ curve: LoomCurve?) -> [(LoomPresentationHost, CGPoint)] {
        guard let (id, host) = presented, let handle = session.handle, let frame = handle.pageRect(id, false, false),
              var reply = handle.observe([.string("namedLayer"), .string(id)]), reply.integer(8) != nil, let node = reply.integer(4), let ordinal = reply.integer(4) else { return [] }
        display.route(page: page, index: 0, node: UInt32(node), ordinal: UInt32(ordinal))
        if host.followsElementFrame, host.superview === self, host.frame != frame {
            if let curve { host.follow(to: frame, curve) } else { host.frame = frame }
        }
        return [(host, frame.origin)]
    }

    private func routeFlights(on page: UInt64) -> [LoomFlightRoute] {
        let curve = session.takeRustCurve()
        guard presented != nil || !landed.isEmpty || !LoomFlights.landings.isEmpty else { return [] }
        routesFlights = true
        defer { routesFlights = false }
        let shown = routePresented(on: page, curve)
        let (landings, lifted) = routeLandings(on: page, after: shown.count), hosts = shown + landings
        LoomLayerTransaction.still {
            for index in 0 ..< max(hosts.count, landed.count) {
                for isForeground in [false, true] {
                    let root = display.root(route: UInt(index), isForeground: isForeground)
                    guard hosts.indices.contains(index), let layer = hosts[index].0.layer else { root.removeFromSuperlayer(); continue }
                    if root.superlayer !== layer { layer.insertSublayer(root, at: 0) }
                    root.position = CGPoint(x: -hosts[index].1.x, y: -hosts[index].1.y)
                    root.zPosition = isForeground ? 1 : 0
                }
            }
        }
        landed = hosts.map(\.0)
        return lifted
    }

    private func releaseFlights() {
        routesFlights = true
        LoomFlights.landings.filter { $0.page === self }.forEach(LoomFlights.land)
        for index in landed.indices { for isForeground in [false, true] { display.root(route: UInt(index), isForeground: isForeground).removeFromSuperlayer() } }
        landed = []
    }

    func refreshPins(_ pins: LoomRowPins) {
        guard page?.closed == false, session.handle != nil else { return }
        if session.dirty || session.hasPendingChanges { return present() }
        guard let changes = pins.prepare(), session.render(surface, [], pins: changes) else { return }
        if session.dirty || session.hasPendingChanges { return present() }
        if changes.changed || pins.transition != nil || pins.glide == nil && !pins.follower.isEmpty {
            LoomLayerTransaction.still { pins.show(on: display, rebind: changes.reset) }
        }
    }

    func placePinnedSlots(_ pins: LoomRowPins) {
        for mount in slots.mounts.values where mount.pin != 0 {
            guard let control = mount.element.renderObject as? LoomNativeControl else { continue }
            let shift = pins.changes.shift(mount.pin) ?? 0
            let frame = control.frame(for: mount.element.frame.offsetBy(dx: 0, dy: shift))
            if let framed = control as? LoomHostFramedControl { framed.slotChanged(frame) }
            else if control.view.frame != frame { control.view.frame = frame }
            if let move = pins.changes.movements[mount.pin], let layer = control.view.layer {
                pins.apply(move, to: layer, shift: shift)
            }
        }
    }

    package func setGradientSpace(_ name: String, offset: CGFloat, color: @escaping (CGFloat) -> LoomColor) {
        renderer.gradientSpaces.set(name, offset: offset, color: color)
        renderer.sampleGradients(only: name)
    }
    package func removeGradientSpace(_ name: String) {
        if renderer.gradientSpaces.remove(name) { renderer.sampleGradients(only: name) }
    }

    private func finishPresentedShaders() {
        renderer.sampleGradients()
        for id in concealed.keys { conceal(true, id: id) }
        finishShaders()
        for (id, layer) in shaders where layer.superlayer == nil {
            layer.endShading()
            shaders[id] = nil
        }
        LoomShaders.refreshElementInputs(after: renderer)
    }

    private func releaseShaders() {
        for layer in shaders.values { layer.endShading() }
        shaders.removeAll()
    }

    private func updateSlots() -> Bool? {
        guard let handle = session.handle else { return nil }
        stillSlots = Set(slots.mounts.filter { isStill($0.value) }.keys)
        defer { pendingChildViews.bind(slots) }
        return slots.update(handle, [.int(Int(NodeKind.media.rawValue))], session.document, childDocuments, still: stillSlots,
                            follows: { ($0.renderObject as? LoomNativeControl)?.followsAncestorOpacity == true }, remove: retireSlot)
    }
    private func isStill(_ mount: LoomPageSlots.Mount) -> Bool {
        (mount.element.renderObject as? LoomNativeControl).map { !$0.followsAncestorMotion && !$0.followsAncestorTransforms } == true
    }

    private func move(_ control: LoomNativeControl, of element: Element, to frame: CGRect, isStill: Bool) {
        let motion = isStill || isLiveResizing ? nil : element.style.hostedMotion
        LoomNativeMotion.move(control, to: frame, curve: control is LoomNativeMotionControl ? motion?.move : motion?.glide)
    }

    private func retireSlot(_ element: Element) {
        guard isCommitted, !isLiveResizing, let motion = element.style.hostedMotion, motion.exit != nil, let control = element.renderObject as? LoomNativeControl,
              !(control is LoomHostFramedControl), control.view.superview === self else { return releaseSlot(element) }
        element.renderObject = nil
        playing.remove(ObjectIdentifier(control))
        (control as? LoomNativePlaybackControl)?.setPlayable(false)
        control.view.layer.map { followedTargets.release($0) }
        motion.leave(control.view) { [weak self] view in
            self?.slots.mounts.values.contains { ($0.element.renderObject as? LoomNativeControl)?.view === view } == true
        }
    }

    private func releaseSlot(_ element: Element) {
        if let hosted = element.renderObject as? LoomHostedLayer {
            element.renderObject = nil
            playing.remove(ObjectIdentifier(hosted))
            hosted.setPlayable(false)
            if shownLayers.removeValue(forKey: ObjectIdentifier(hosted)) == true { (hosted as? LoomHostedMotionLayer)?.setShown(false) }
            hosted.mount(in: nil)
            hosted.layer.removeFromSuperlayer()
            return
        }
        guard let control = element.renderObject as? LoomNativeControl else { return }
        element.renderObject = nil
        playing.remove(ObjectIdentifier(control))
        (control as? LoomNativePlaybackControl)?.setPlayable(false)
        undress(control.view)
        control.mountHost.removeFromSuperview()
    }

    private func undress(_ view: LoomPlatformView) {
        followedOpacity.reset(view)
        guard let layer = view.layer else { return }
        followedTargets.release(layer)
        LoomLayerTransaction.still {
            layer.zPosition = min(layer.zPosition, 0)
            if layer.mask?.name == LoomNativeFollow.clipMaskName { layer.mask = nil }
        }
    }

    package var images: LoomImageSource? {
        get { imageSource }
        set {
            guard imageSource !== newValue else { return }
            page?.replacePictures()
            imageSource = newValue
            text.images = newValue
            renderer.images = newValue
            resourcesChanged()
        }
    }
    package var media: LoomNativeControlFactory? {
        get { mediaFactory }
        set { mediaFactory = newValue; releaseSlots(); resourcesChanged() }
    }
    var pendingChildViews = LoomPendingChildren<LoomChildDocumentControl>()
    package var childDocuments: [String: LoomChildDocument] = [:] {
        didSet {
            let changes = LoomChildDocumentChanges.compare(oldValue, childDocuments)
            guard !changes.isEmpty else { return }
            pendingChildViews = .init()
            for mount in slots.mounts.values where changes[mount.element.style.image] != nil { releaseSlot(mount.element) }
            text.measureChildDocument = childDocuments.isEmpty ? nil : { [weak self] leaf, maxWidth in
                guard let self, childDocuments[leaf.style.image] != nil, let id = session.measuringMedia else { return nil }
                return measureChildDocument(leaf, maxWidth: maxWidth, slot: pendingChildViews.target(id, slots, leaf))
            }
            slots.invalidate()
            resourcesChanged()
        }
    }
    func childDocumentControl(of element: Element) -> LoomChildDocumentControl? { element.renderObject as? LoomChildDocumentControl }
    package var hostedLayers: LoomHostedLayerFactory? {
        get { layerFactory }
        set { layerFactory = newValue; renderer.hostedLayers = newValue; releaseSlots(); resourcesChanged() }
    }
    package var mediaMeasure: LoomNativeControlMeasure? {
        get { text.measureMedia }
        set { text.measureMedia = newValue; resourcesChanged() }
    }
    func resourcesChanged() {
        guard page?.closed == false, session.request([.string("mediaChanged"), .null]) != nil else { return }
        session.dirty = true
        needsLayout = true
    }

    package func setSecretText(_ text: String?, for name: String) {
        guard !name.isEmpty, self.text.setSecretText(text, for: name) else { return }
        shaderGeneration &+= 1
        resourcesChanged()
    }

    package func invalidateMedia(_ matching: (String) -> Bool) {
        let names = slots.mounts.values.compactMap { matching($0.element.style.image) ? LoomApp.Value.string($0.element.style.image) : nil }
        guard !names.isEmpty, session.request([.string("mediaChanged"), .list(names)]) != nil else { return }
        session.dirty = true
        present()
    }

    private func native(id: String) -> (element: Element, control: LoomNativeControl)? {
        guard !id.isEmpty, let element = slots.mounts.values.first(where: { $0.element.style.id == id })?.element else { return nil }
        return (element.renderObject as? LoomNativeControl).map { (element, $0) }
    }
    package func nativeView(id: String) -> LoomPlatformView? { native(id: id)?.control.view }
    package func releaseNative(id: String) -> LoomPlatformView? {
        guard let (element, control) = native(id: id) else { return nil }
        element.renderObject = nil
        undress(control.view)
        releasedNatives.add(element)
        return control.view
    }

    private func watchMediaData() {
        NotificationCenter.default.removeObserver(self, name: LoomMediaData.didChange, object: nil)
        guard session.document.has(.media) else { return }
        NotificationCenter.default.addObserver(self, selector: #selector(mediaDataChanged(_:)), name: LoomMediaData.didChange, object: nil)
    }
    @objc private func mediaDataChanged(_ notification: Notification) {
        guard let id = notification.userInfo?[LoomMediaData.changedIDKey] as? String else { return }
        for element in slots.elements where LoomMediaSource(element.style.image)?.dataID == id {
            (element.renderObject as? LoomNativeControl)?.update(element, theme: text.theme, animated: true)
            if let hosted = element.renderObject as? LoomHostedLayer {
                LoomLayerTransaction.still { hosted.update(element, size: hosted.layer.bounds.size, scale: text.scale, space: LoomRasterSpace.of(window), theme: text.theme) }
            }
        }
    }

    private func releaseSlots() {
        playTracks([:], in: &slotTracks, frameTime: 0, stepped: 0)
        for element in slots.mounts.values.map(\.element) + artworks.values { releaseSlot(element) }
        (slots, artworks, placed) = (LoomPageSlots(), [:], [:])
    }

    private func followFades() {
        for (id, mount) in slots.mounts where !mount.tracks.contains(where: { $0.kind == 9 }) {
            guard let control = mount.element.renderObject as? LoomNativeControl, control.followsAncestorOpacity else { continue }
            followedTargets.followFade(of: mediaPlaces.object(forKey: NSNumber(value: id)), below: planes, on: control.view, followedOpacity)
        }
    }

    package func refreshInlinePlayback() {
        let visible = layer?.convert(visibleRect, to: content) ?? .null
        let isVisible = loomIsVisible, isShown = window != nil && !isHiddenOrHasHiddenAncestor, isCovered = coveredByModal, isForeground = window?.isForeground == true && !isCovered
        var shown: Set<ObjectIdentifier> = []
        func play(_ player: AnyObject, inBackground: Bool, again: Bool = false, isSeen: Bool, _ set: (Bool) -> Void) {
            let id = ObjectIdentifier(player), plays = isShown && (isForeground || inBackground) && isSeen
            if plays { shown.insert(id) }
            if LoomHostedLayersPlan.shouldNotifyPlayable(current: playing.contains(id), next: plays, retriggersWhenPlaying: again) { set(plays) }
        }
        for element in slots.mounts.values.map(\.element) + artworks.values {
            if let control = element.renderObject as? LoomNativePlaybackControl {
                play(control, inBackground: control.playsInBackgroundWindow, isSeen: LoomHostedPlayback.shows(element, in: bounds) { $0.frame }, control.setPlayable)
                continue
            }
            if let motion = element.renderObject as? LoomHostedMotionLayer, shownLayers.updateValue(isVisible, forKey: ObjectIdentifier(motion)) != isVisible { motion.setShown(isVisible) }
            if let hosted = element.renderObject as? LoomHostedLayer, hosted.playsMedia {
                let layer = hosted.layer, followsAncestor = hosted.playbackVisibleAncestorID != nil
                let isSeen = isVisible && layer.superlayer != nil && FlatLevels.overlaps(layer.convert(layer.bounds, to: content), visible)
                play(hosted, inBackground: hosted.playsInBackgroundWindow || followsAncestor && !isCovered, again: followsAncestor, isSeen: isSeen, hosted.setPlayable)
            }
        }
        playing = shown
        if renderer.hasPlayableMedia { renderer.updateInlinePlayback(visible: isShown && isForeground && isVisible ? visible : nil) }
    }

    private func playPictures() { if session.document.has(.media) || renderer.hasPlayableMedia { refreshInlinePlayback() } }

    private func mountSlots(again: Bool = false) -> Bool {
        var playing: [ObjectIdentifier: LoomSlotPlay] = [:], inside = Set<ObjectIdentifier>()
        if let presented, landed.contains(presented.host), var reply = session.handle?.observe([.string("mediaInside"), .string(presented.id)]) {
            while let key = reply.integer(8) { if let element = slots.mounts[key]?.element { inside.insert(ObjectIdentifier(element)) } }
        }
        guard let hosted = hostSlots(factory: { $0.kind == .textField ? makeHostField : media }, child: { makeChildDocumentControl($0) }, isReleased: releasedNatives.contains, { control, mount, frame, last, isNew in
            let child = control.view, element = mount.element, isField = element.kind == .textField
            if child.layer == nil { child.wantsLayer = true }
            let home = inside.contains(ObjectIdentifier(element)) ? presented?.host ?? self : self, moves = child.superview !== home
            let place = home === self ? frame : frame.offsetBy(dx: -home.frame.minX, dy: -home.frame.minY)
            if moves { home.addSubview(child) }
            guard let layer = child.layer else { return nil }
            var clips: [ObjectIdentifier] = []
            if let framed = control as? LoomHostFramedControl {
                if last != frame || moves { framed.slotChanged(place) }
            } else {
                if child.frame != place { move(control, of: element, to: place, isStill: last == nil || moves || isField) }
                clips = HostedClipPlan.clip(control, at: frame, ancestors: element.parent, isFlipped: isFlipped) { $0.frame }
            }
            let level = mount.flags & 8 != 0 ? 2 : mount.isRaised && (display.raisesInScrolls || mount.scrolls.last?.1.isEmpty == true) ? 1 : 0
            let depth = level == 0 ? min(layer.zPosition, 0) : CGFloat(level * 2)
            if layer.zPosition != depth { LoomLayerTransaction.still { layer.zPosition = depth } }
            if control.followsAncestorOpacity { followedOpacity.apply(mount.level * Float(element.parent?.style.opacity ?? 1), to: child) }
            else if let opacity = mount.pathOpacity { followedOpacity.apply(Float(opacity), to: child) }
            else { followedOpacity.reset(child) }
            if isNew, isCommitted, !isLiveResizing, !isField, !(control is LoomHostFramedControl) { element.style.hostedMotion?.appear(control) }
            let tracks = mount.tracks.filter { $0.kind != 9 || control.followsAncestorOpacity }
            if layer.mask == nil, tracks.contains(where: { $0.kind == 7 || $0.kind == 8 }) {
                let mask = CAShapeLayer()
                (mask.name, mask.frame) = (LoomNativeFollow.clipMaskName, layer.bounds)
                if tracks.contains(where: { $0.kind == 7 }) { mask.backgroundColor = CGColor.black }
                layer.mask = mask
            }
            if isField {
                let isPrivate = !element.style.secretField.isEmpty && LoomCaptureMask.isAvailable
                if isPrivate != LoomCaptureMask.blocks(layer) { if isPrivate { LoomCaptureMask.protect(layer) } else { layer.mask = nil } }
                if isPrivate { layer.mask?.frame = layer.bounds }
            }
            if mount.pose != nil || !tracks.isEmpty { playing[ObjectIdentifier(child)] = (control, nil, mount.pose, tracks, nativeAnchor(of: control)) }
            return (level, clips)
        }) else { return false }
        let now = Date().timeIntervalSince1970
        playTracks(playing, in: &slotTracks, frameTime: now, stepped: now)
        for home in inside.isEmpty ? [self] : [self, presented?.host ?? self] {
            if let ordered = HostedPaintOrder.restacked(home.subviews, hosted: inside.isEmpty ? hosted : hosted.filter { $0.view.superview === home }) { home.subviews = ordered }
        }
        if !reusableMedia.isEmpty { releaseReusableMedia() }
        refreshInlinePlayback()
        if !again, slots.mounts.contains(where: { isStill($1) && !$1.isAtRest && !stillSlots.contains($0) }) { return updateSlots() != nil && mountSlots(again: true) }
        return true
    }

    package private(set) var menuEvent: NSEvent?
    private var menuFromKeyboard = false
    package var hostedTextSelection: LoomHostedTextSelection?
    package var onHostPointerMove: ((CGPoint?) -> Void)?
    package var pointerCursor: ((CGPoint) -> NSCursor?)?
    private var showsHostCursor = false
    package var onHostPrimaryPointer: ((NSEvent, CGPoint) -> Bool)?, onHostSecondaryPointer: ((NSEvent, CGPoint) -> Bool)?
    package var hostHitTest: ((CGPoint, () -> NSView?) -> NSView?)?, horizontalScrollClaim: ((CGPoint) -> Bool)?
    package var dragThreshold = LoomPressTravel.dragThreshold
    package func consumesHorizontalScroll(atWindowPoint point: CGPoint) -> Bool { horizontalScrollClaim?(point) == true }
    private func hostTakes(_ event: NSEvent) -> Bool { onHostPrimaryPointer?(event, convert(event.locationInWindow, from: nil)) == true }
    package var preservesPointerFocus: ((CGPoint) -> Bool)?
    private var pressDropped = false
    func dropPress() {
        held?.work.cancel()
        (held, windowPress, pressDropped) = (nil, nil, true)
        if session.pointer([.int(7)], window: .zero, flags: 0, time: Date().timeIntervalSince1970)?.changed == true { needsLayout = true }
    }
    package var tracksPointerInActiveApp = false { didSet { if tracksPointerInActiveApp != oldValue { updateTrackingAreas() } } }
    package var tracksPointerDuringDrag = false { didSet { if tracksPointerDuringDrag != oldValue { updateTrackingAreas() } } }
    package var pointerTrackingRects: [CGRect]? { didSet { if pointerTrackingRects != oldValue { updateTrackingAreas() } } }

    func hostField(_ identity: UInt64) -> LoomNativeTextInput? { slots.mounts[identity]?.element.renderObject as? LoomNativeTextInput }
    private var focusedField: Element? {
        guard makeHostField != nil, let view = window?.firstResponder as? NSView else { return nil }
        return slots.mounts.values.first { mount in
            (mount.element.renderObject as? LoomNativeTextInput).map { view === $0.responder || view.isDescendant(of: $0.view) } == true
        }?.element
    }
    var hostedTyping: (id: String, selection: NSRange?)? {
        focusedField.flatMap(LoomFocusTraversal.fieldId).map { ($0, (window?.firstResponder as? NSText)?.selectedRange) }
    }
    func resume(_ typing: (id: String, selection: NSRange?)) {
        guard focusField(id: typing.id, selectAll: false), let selection = typing.selection, let editor = window?.firstResponder as? NSText,
              NSMaxRange(selection) <= editor.string.utf16.count else { return }
        editor.selectedRange = selection
    }
    private func publishFocusedField() {
        guard page?.closed == false else { return }
        let id = focusedFieldId ?? ""
        guard session.document.slot(named: FocusPlan.focusedFieldSlot) != nil, session.value(of: FocusPlan.focusedFieldSlot) != .string(id) else { return }
        session.set(FocusPlan.focusedFieldSlot, .string(id))
        needsLayout = true
    }

    package override func updateTrackingAreas() {
        super.updateTrackingAreas()
        tracking.forEach(removeTrackingArea)
        var options: NSTrackingArea.Options = [.mouseMoved, .mouseEnteredAndExited, tracksPointerInActiveApp ? .activeInActiveApp : .activeInKeyWindow]
        if tracksPointerDuringDrag { options.insert(.enabledDuringMouseDrag) }
        if pointerTrackingRects == nil { options.insert(.inVisibleRect) }
        tracking = (pointerTrackingRects ?? [.zero]).map { NSTrackingArea(rect: $0, options: options, owner: self) }
        tracking.forEach(addTrackingArea)
    }

    @discardableResult private func pointer(_ kind: Int, _ event: NSEvent, _ extra: [LoomApp.Value], at place: NSPoint? = nil) -> Bool {
        if !isCommitted { updateNow() }
        let point = convert(place ?? event.locationInWindow, from: nil)
        return isCommitted && pointer(kind, at: point, window: point, flags: event.modifierFlags.rawValue, extra)
    }
    package func takeFocus() {
        if acceptsFirstResponder { window?.makeFirstResponder(self) }
        guardTyping()
    }
    package func beep() { LoomModalMorph.beep() }
    package func putText(_ text: String) { LoomHostPasteboard.copy(text) }
    package func showCursor(_ name: String, at point: CGPoint) {
        let cursor = pointerCursor?(point) ?? LoomHostCursor.named(name)
        if let cursor { cursor.set() } else if showsHostCursor { NSCursor.arrow.set() }
        showsHostCursor = cursor != nil
    }
    package func tickReveal() { LoomSystemHapticPerformer().perform(.alignment, timing: .now) }

    package override func mouseDown(with event: NSEvent) {
        pressDropped = false
        if hostTakes(event) { return }
        guard event.modifierFlags.contains(.control), fieldTaking(event) == nil else { pointer(0, event, [.int(event.clickCount)]); return }
        pointer(7, event, [])
        (windowPress, pressesEntry) = (nil, false)
        if event.clickCount == 1 { _ = opensMenu(event) }
    }
    package override func rightMouseDown(with event: NSEvent) {
        if onHostSecondaryPointer?(event, convert(event.locationInWindow, from: nil)) != true, !opensMenu(event) { super.rightMouseDown(with: event) }
    }
    func opensMenu(_ event: NSEvent) -> Bool {
        menuEvent = event
        defer { menuEvent = nil }
        return opensTextMenu(event) || !isOverEditedField(event) && pointer(15, event, [])
    }
    private func isOverEditedField(_ event: NSEvent) -> Bool {
        guard let field = editing?.field else { return false }
        return field == fieldTaking(event)
    }
    private func fieldTaking(_ event: NSEvent) -> UInt64? {
        let point = convert(event.locationInWindow, from: nil)
        var reply = session.handle?.observe([.string("fieldTakesPress"), .double(point.x), .double(point.y)])
        return reply?.integer(8)
    }
    package override func rightMouseDragged(with event: NSEvent) { if !rightDrag(18, event) { super.rightMouseDragged(with: event) } }
    package override func rightMouseUp(with event: NSEvent) { if !rightDrag(19, event) { super.rightMouseUp(with: event) } }
    private func rightDrag(_ kind: Int, _ event: NSEvent) -> Bool { pointer(kind, event, [.double(dragThreshold), .int(Int(event.modifierFlags.rawValue))]) }
    private func shownText(_ instance: Int) -> TextBox? {
        var unused: UInt8 = 0, style = Style()
        guard let page = session.handle, let bytes = try? loom_page_element_into(page.id, UInt32(instance), &unused, 0).bytes() else { return nil }
        var reader = LoomRustReader(bytes)
        guard let leaf = reader.readLeaf(into: &style) else { return nil }
        return text.box(style, font: leaf.font, foreground: leaf.foreground, maxWidth: .greatestFiniteMagnitude)
    }
    private func styledText(_ pieces: [LoomCopiedPiece]) -> NSAttributedString? {
        let whole = NSMutableAttributedString()
        for piece in pieces {
            guard let shown = shownText(piece.instance),
                  let part = session.resolvingLinks(shown.attributed(piece.range), spans: shown.key.spans) else { return nil }
            if piece.startsLine { whole.append(NSAttributedString(string: "\n")) }
            whole.append(part)
        }
        return whole
    }
    private func opensTextMenu(_ event: NSEvent) -> Bool {
        let point = convert(event.locationInWindow, from: nil)
        guard let textMenu, var menu = session.handle?.observe([.string("textMenuAt"), .double(point.x), .double(point.y)]),
              let instance = menu.count(), let linked = menu.byte(), let target = menu.text(), let copied = menu.counts(), let styled = menu.counts(),
              let flags = menu.byte(), let part = menu.text(), let name = menu.text(), let shown = shownText(instance) else { return false }
        func range(_ ends: [Int]) -> NSRange? { ends.count == 2 ? NSRange(location: ends[0], length: ends[1]) : nil }
        if flags & 1 != 0 { needsLayout = true }
        let attributed = flags & 4 != 0 ? pageSelection().flatMap { styledText($0.pieces) }
            : session.resolvingLinks(range(styled).flatMap(shown.attributed), spans: shown.key.spans)
        textMenu(self, LoomTextMenu(event: event, text: part, link: linked == 0 ? nil : target, attributedText: attributed,
                                    linkValue: linked == 0 ? nil : session.linkValue(target, spans: shown.key.spans),
                                    linkText: flags & 2 != 0 ? name : nil, selectionRange: range(copied), selectionOnly: flags & 8 != 0))
        return true
    }
    var textChecker = LoomTextKitEditor.systemCheck, spellingGuesses = LoomTextKitEditor.systemGuesses
    private static let spellDocument = NSSpellChecker.uniqueSpellDocumentTag()
    private var spellingRevision = 0, spelled = false
    private func check(_ text: String, _ types: NSTextCheckingTypes) -> [NSTextCheckingResult] {
        textChecker(text, NSRange(location: 0, length: text.utf16.count), types, Self.spellDocument)
    }
    private func checkSpelling(clearing: Bool = false) {
        guard session.document.has(.textField) else { return }
        let focused = window?.firstResponder === self && editing != nil
        guard focused || spelled else { return }
        let isOn = LoomPageChecking.app?.read().isSpelling == true
        guard isOn || clearing else { return }
        spelled = focused
        var answer: [LoomApp.Value] = []
        while var reply = session.handle?.observe([.string("pageSpell"), .null, .int(spellingRevision), .bool(focused)] + answer), let changed = reply.byte() {
            if changed == 1 { needsLayout = true }
            guard let stamp = reply.integer(8), reply.integer(8) != nil, let text = reply.text() else { return }
            let found = isOn ? check(text, NSTextCheckingResult.CheckingType.spelling.rawValue) : []
            answer = [.int(Int(stamp)), .list(found.flatMap { [.int($0.range.location), .int(NSMaxRange($0.range))] })]
        }
    }
    private func shownText(around range: NSRange) -> (start: Int, text: String)? {
        var actual = NSRange()
        return attributedSubstring(forProposedRange: range, actualRange: &actual).map { (actual.location, $0.string) }
    }
    package func substitute(after typed: String) {
        guard let switches = LoomPageChecking.app?.read(), let last = typed.unicodeScalars.last else { return }
        let caret = selectedRange()
        guard caret.length == 0 else { return }
        let kinds = LoomTextEditor.typingKinds(typed, last, switches.isQuotes, switches.isDashes, switches.isCorrection, switches.isReplacement)
        let from = max(0, caret.location - 600)
        guard !kinds.isEmpty, let shown = shownText(around: NSRange(location: from, length: caret.location - from)) else { return }
        var text = shown.text as NSString
        let found = check(shown.text, LoomTextKitEditor.checkingTypes(kinds)).compactMap(LoomTextKitEditor.candidate)
        for change in LoomTextEditor.planSubstitutions(found, caret: text.length, typedLength: (typed as NSString).length) {
            let rest = text.substring(from: NSMaxRange(change.range))
            guard send([.int(12), .string(change.replacement + rest), .int(shown.start + change.range.location), .int(shown.start + text.length)], editor: editing?.id) else { return }
            text = text.replacingCharacters(in: change.range, with: change.replacement) as NSString
        }
    }
    private func spellingItems(at event: NSEvent) -> [NSMenuItem] {
        guard let window, let id = editing?.id, var bounds = session.handle?.observe([.string("editing"), id, .string("bounds")]),
              bounds.rect()?.contains(convert(event.locationInWindow, from: nil)) == true else { return [] }
        guard LoomPageChecking.app?.read().isSpelling == true else { return [] }
        let index = characterIndex(for: window.convertToScreen(NSRect(origin: event.locationInWindow, size: .zero)).origin)
        guard index != NSNotFound, let shown = shownText(around: NSRange(location: max(0, index - 600), length: 1200)),
              let word = check(shown.text, NSTextCheckingResult.CheckingType.spelling.rawValue).map(\.range)
                .first(where: { $0.location <= index - shown.start && index - shown.start <= NSMaxRange($0) }) else { return [] }
        let titles = LoomTextEditor.TextCheckingMenuTitles()
        var menu = TextEditorMenu()
        (menu.noGuesses, menu.ignoreSpelling, menu.learnSpelling) = (titles.noGuesses, titles.ignoreSpelling, titles.learnSpelling)
        menu.misspelling = .init(range: NSRange(location: shown.start + word.location, length: word.length), word: (shown.text as NSString).substring(with: word),
                                 guesses: spellingGuesses(shown.text, word, Self.spellDocument))
        return menu.spelling.map { LoomTextKitEditor.menuItem($0, target: self) }
    }
    @objc private func applySpellingGuess(_ item: NSMenuItem) {
        guard let choice = item.representedObject as? TextEditorSpellingChoice, let replacement = choice.replacement,
              shownText(around: choice.range)?.text == choice.word else { return }
        edit(replacement, choice.range)
    }
    private func keep(_ item: NSMenuItem, _ keeping: (String) -> Void) {
        guard let choice = item.representedObject as? TextEditorSpellingChoice else { return }
        keeping(choice.word)
        spellingRevision += 1
        checkSpelling()
    }
    package override func ignoreSpelling(_ sender: Any?) {
        guard documentTextInput == nil, let item = sender as? NSMenuItem else { return super.ignoreSpelling(sender) }
        keep(item) { NSSpellChecker.shared.ignoreWord($0, inSpellDocumentWithTag: Self.spellDocument) }
    }
    @objc private func learnSpelling(_ item: NSMenuItem) { keep(item) { NSSpellChecker.shared.learnWord($0) } }
    private func allows(_ command: String) -> Bool {
        guard let id = editing?.id else { return false }
        var reply = session.handle?.observe([.string("editing"), id, .string(command)])
        return reply?.byte() == 1
    }
    private func fieldText() -> NSString? { shownText(around: NSRange(location: 0, length: .max))?.text as NSString? }
    private func wordToLookUp(_ text: NSString, _ event: NSEvent) -> NSRange? {
        guard let window else { return nil }
        if selectedRange().length > 0 { return selectedRange() }
        let index = characterIndex(for: window.convertPoint(toScreen: event.locationInWindow))
        guard index < text.length else { return nil }
        let word = NSAttributedString(string: text as String).doubleClick(at: index)
        return text.substring(with: word).rangeOfCharacter(from: .alphanumerics) == nil ? nil : word
    }
    private func performsSystemCommand(_ command: String, sender: Any?) -> Bool {
        guard Self.documentTextInputOptionalActions.contains(NSSelectorFromString(command)) || command == "lookUpInDictionary:", allows(command), let text = fieldText() else { return false }
        let selected = selectedRange(), chosen = selected.length > 0 ? selected : NSRange(location: 0, length: text.length)
        switch command {
        case "startSpeaking:":
            LoomTextKitEditor.speech = LoomTextKitEditor.speech ?? NSSpeechSynthesizer()
            LoomTextKitEditor.speech?.startSpeaking(text.substring(with: chosen))
        case "stopSpeaking:": LoomTextKitEditor.speech?.stopSpeaking()
        case "orderFrontSubstitutionsPanel:": NSSpellChecker.shared.substitutionsPanel.orderFront(sender)
        case "ignoreSpelling:": NSSpellChecker.shared.ignoreWord(text.substring(with: selected), inSpellDocumentWithTag: Self.spellDocument)
        case "changeSpelling:":
            guard selected.length > 0, let word = (sender as? NSControl)?.selectedCell()?.stringValue, !word.isEmpty else { return false }
            edit(word, selected)
        case "checkSpelling:", "showGuessPanel:":
            if command == "showGuessPanel:" { NSSpellChecker.shared.spellingPanel.orderFront(sender) }
            let found = check(text as String, NSTextCheckingResult.CheckingType.spelling.rawValue).map(\.range)
            guard let next = found.first(where: { $0.location >= NSMaxRange(selected) }) ?? found.first else { break }
            send([.int(18), .int(next.location), .int(NSMaxRange(next))], editor: editing?.id)
            NSSpellChecker.shared.updateSpellingPanel(withMisspelledWord: text.substring(with: next))
        case "replaceQuotesInSelection:", "replaceDashesInSelection:", "replaceTextInSelection:":
            let kind: NSTextCheckingResult.CheckingType = command == "replaceQuotesInSelection:" ? .quote : command == "replaceDashesInSelection:" ? .dash : .replacement
            for change in check(text as String, kind.rawValue).reversed() where NSIntersectionRange(change.range, chosen) == change.range {
                if let replacement = change.replacementString { edit(replacement, change.range) }
            }
        case "lookUpInDictionary:":
            guard let window, let range = (sender as? NSMenuItem)?.representedObject as? NSRange ?? (selected.length > 0 ? selected : nil) else { return false }
            let place = convert(window.convertFromScreen(firstRect(forCharacterRange: range, actualRange: nil)), from: nil)
            showDefinition(for: NSAttributedString(string: text.substring(with: range)), at: CGPoint(x: place.minX, y: place.maxY))
        default:
            guard let entry = LoomPageChecking.menu.first(where: { $0.action == command }), var switches = LoomPageChecking.app?.read() else { return false }
            switches[keyPath: entry.isOn].toggle()
            LoomPageChecking.app?.write(switches)
            spellingRevision += 1
            checkSpelling(clearing: true)
        }
        return true
    }
    @objc private func lookUpInDictionary(_ sender: Any?) { runCommand(#selector(lookUpInDictionary(_:)), sender: sender) }
    func link(at point: CGPoint) -> (target: String, frame: CGRect)? {
        guard var reply = session.handle?.observe([.string("textMenuAt"), .double(point.x), .double(point.y), .bool(true)]), let target = reply.text() else { return nil }
        return (target, CGRect(x: reply.double() ?? 0, y: reply.double() ?? 0, width: reply.double() ?? 0, height: reply.double() ?? 0))
    }
    @available(macOS 15.0, *)
    package override func showContextMenuForSelection(_ sender: Any?) {
        menuFromKeyboard = true
        defer { menuFromKeyboard = false }
        super.showContextMenuForSelection(sender)
    }
    package override func menu(for event: NSEvent) -> NSMenu? {
        guard documentTextInput == nil else { return super.menu(for: event) }
        guard editing == nil || menuFromKeyboard || isOverEditedField(event) else { return nil }
        guard var reply = session.handle?.observe([.string("selectionMenu")]), let count = reply.count(), count > 0 else { return nil }
        let menu = NSMenu()
        spellingItems(at: event).forEach(menu.addItem)
        let stock = NSTextView.defaultMenu?.items ?? []
        for index in 0..<count {
            guard let group = reply.byte(), let label = reply.text(), let action = reply.text() else { return nil }
            if group != 0 && menu.items.last?.isSeparatorItem == false { menu.addItem(.separator()) }
            let selector = NSSelectorFromString(action)
            if let system = stock.first(where: { $0.submenu?.items.contains { $0.action == selector } == true })?.copy() as? NSMenuItem {
                menu.addItem(system)
            } else if action != "lookUpInDictionary:" {
                menu.addItem(withTitle: label, action: selector, keyEquivalent: "").target = self
            } else if let text = fieldText(), let word = wordToLookUp(text, event) {
                let item = menu.addItem(withTitle: LoomTextKitEditor.lookUpTitle(text.substring(with: word)), action: selector, keyEquivalent: "")
                (item.target, item.representedObject) = (self, word)
            }
        }
        return menu
    }
    package func pressReachesWindow(_ cursor: CGPoint?) -> Bool {
        guard let window, window.frame.origin == windowPress, let content = window.contentView else { return false }
        let cursor = cursor ?? window.mouseLocationOutsideOfEventStream
        return visibleRect.contains(convert(cursor, from: nil)) && content.hitTest(content.superview?.convert(cursor, from: nil) ?? cursor) === self
    }
    package override func mouseUp(with event: NSEvent) {
        if hostTakes(event) || pressDropped { return }
        if windowPress != nil, event.modifierFlags.contains(.control) || !pressReachesWindow(event.locationInWindow) { pointer(7, event, []) }
        else { pointer(1, event, [.null, .bool(false), .int(event.clickCount)]) }
        windowPress = nil
    }
    package override func mouseDragged(with event: NSEvent) {
        if hostTakes(event) || pressDropped { return }
        pointer(6, event, [.double(dragThreshold * renderer.interfaceScale)])
        let point = convert(event.locationInWindow, from: nil)
        if pressesEntry { send([.int(21), .double(point.x), .double(point.y), .bool(event.modifierFlags.contains(.shift))]); return }
        dragTextOut(event)
    }
    private var selectedText: String? { session.document.has(.textField) ? shownText(around: selectedRange())?.text : nil }
    private var draggedText: (field: UInt64, range: NSRange, text: String)?
    lazy var beginTextDrag: (NSDraggingItem, NSEvent) -> Void = { [unowned self] in beginDraggingSession(with: [$0], event: $1, source: self) }
    private func dragTextOut(_ event: NSEvent) {
        guard !visibleRect.contains(convert(event.locationInWindow, from: nil)), let window, let text = selectedText, !text.isEmpty, let field = editing?.field,
              var reply = session.handle?.observe([.string("editing"), .string("drag")]), reply.integer(8) != nil, reply.count() != nil, reply.byte() == 1 else { return }
        draggedText = (field, selectedRange(), text)
        let frame = convert(window.convertFromScreen(firstRect(forCharacterRange: selectedRange(), actualRange: nil)), from: nil)
        beginTextDrag(LoomTextKitEditor.draggingItem(NSAttributedString(string: text), frame: frame), event)
    }
    private func dragPointer(_ input: [LoomApp.Value], at point: CGPoint = .zero, flags: NSEvent.ModifierFlags = []) {
        guard session.pointer(input, window: point, flags: flags.rawValue, time: Date().timeIntervalSince1970, threshold: dragThreshold) != nil else { return }
        needsLayout = true
    }
    private func takeBack(_ info: NSDraggingInfo, landing: Bool) -> NSDragOperation {
        let p = convert(info.draggingLocation, from: nil), moves = info.draggingSourceOperationMask.contains(.move)
        dragPointer([.int(landing ? 1 : 6), .double(p.x), .double(p.y)] + (landing ? [.null, .bool(false)] : [.double(dragThreshold)]),
                    at: info.draggingLocation, flags: moves ? [] : .option)
        return moves ? .move : .copy
    }
    func endTextDrag(_ operation: NSDragOperation) {
        guard let dragged = draggedText else { return }
        draggedText = nil
        dragPointer([.int(7)])
        guard operation.contains(.move) || operation.contains(.delete), editing?.field == dragged.field,
              shownText(around: dragged.range)?.text == dragged.text else { return }
        insertText("", replacementRange: dragged.range)
    }
    package override func mouseMoved(with event: NSEvent) {
        if isCoveredByViewAbove(at: event.locationInWindow) { return hovers ? mouseExited(with: event) : () }
        (hovers, hoverPlace) = (true, event.locationInWindow)
        onHostPointerMove?(convert(event.locationInWindow, from: nil))
        if !(tracksPointerDuringDrag && LoomView.primaryButtonDown()) { pointer(2, event, [.null, .bool(false)]) }
    }
    package override func flagsChanged(with event: NSEvent) {
        super.flagsChanged(with: event)
        if hovers, onHostPointerMove != nil, let hoverPlace, !LoomView.primaryButtonDown() { pointer(2, event, [.null, .bool(false)], at: hoverPlace) }
    }
    package override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
    package override func mouseExited(with event: NSEvent) {
        hovers = false
        if showsHostCursor { NSCursor.arrow.set(); showsHostCursor = false }
        onHostPointerMove?(nil)
        guard page?.closed == false else { return }
        for left: [LoomApp.Value] in [[.int(2)], [.int(2), .null]] where session.pointer(left, window: event.locationInWindow, flags: event.modifierFlags.rawValue, time: Date().timeIntervalSince1970)?.changed == true { needsLayout = true }
    }
    private(set) var fingersRest = false
    package override func scrollWheel(with event: NSEvent) {
        if !event.phase.isEmpty { fingersRest = event.phase.isDisjoint(with: [.ended, .cancelled]) }
        if shouldScroll?(event) == false || onHostScrollWheel?(event) == true { return }
        if !isTrackingReveal, let allowsRevealDirection, abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY),
           !allowsRevealDirection(event.isDirectionInvertedFromDevice ? event.scrollingDeltaX : -event.scrollingDeltaX) {
            return super.scrollWheel(with: event)
        }
        let raw = event.rawScrollDelta
        if !pointer(3, event, [.double(event.scrollingDeltaX), .double(event.scrollingDeltaY),
                               .int(Int(event.eventPhase.rawValue)), .int(Int(event.eventMomentum.rawValue)),
                               .bool(event.hasPreciseScrollingDeltas), .int(Int(event.eventModifiers.rawValue)),
                               .bool(event.isDirectionInvertedFromDevice), .double(raw.x), .double(raw.y),
                               .int(raw.count), .double(event.timestamp)]), onUnconsumedScrollWheel?(event) != true { super.scrollWheel(with: event) }
    }
    package func pagerWheel(_ event: LoomInputEvent) -> Bool {
        guard session.document.uses(.pager), page?.closed == false else { return false }
        updateNow()
        let p = convert(event.locationInWindow, from: nil)
        let answer = session.pointer([.int(29), .double(p.x), .double(p.y), .double(event.scrollingDeltaX), .double(event.scrollingDeltaY),
                                      .int(Int(event.eventPhase.rawValue)), .int(Int(event.eventMomentum.rawValue)), .bool(LoomPlatformView.isScrollInverted)],
                                     window: p, flags: UInt(event.eventModifiers.rawValue), time: Date().timeIntervalSince1970)
        if answer?.changed == true { needsLayout = true }
        return answer.map { $0.flags & 4 != 0 } == true
    }
    package override func magnify(with event: NSEvent) {
        if !pointer(16, event, [.bool(false), .int(Int(event.eventPhase.rawValue)), .double(event.magnification)]), onHostMagnify?(event) != true { super.magnify(with: event) }
    }
    package override func smartMagnify(with event: NSEvent) {
        if onHostMagnify?(event) != true { super.smartMagnify(with: event) }
    }
    package override func rotate(with event: NSEvent) {
        if !pointer(16, event, [.bool(true), .int(Int(event.eventPhase.rawValue)), .double(Double(event.rotation))]) { super.rotate(with: event) }
    }
    private func drop(_ info: NSDraggingInfo, _ phase: String) -> Bool {
        guard page?.closed == false else { return false }
        let p = convert(info.draggingLocation, from: nil)
        return session.drop(LoomDropContents(info), phase: phase, at: p)
    }
    package override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }
    package override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        if let operation = documentTextInput?.dragOperation(sender, at: convert(sender.draggingLocation, from: nil)) { return operation }
        if sender.draggingSource as AnyObject? === self { return takeBack(sender, landing: false) }
        return drop(sender, "over") ? .copy : []
    }
    package override func draggingExited(_ sender: NSDraggingInfo?) {
        documentTextInput?.endDrag()
        if let sender { _ = drop(sender, "leave") }
    }
    package override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        if let input = documentTextInput, let handled = input.performDrop(sender, at: convert(sender.draggingLocation, from: nil)) {
            input.endDrag()
            return handled
        }
        guard sender.draggingSource as AnyObject? === self else { return drop(sender, "land") }
        _ = takeBack(sender, landing: true)
        draggedText = nil
        return true
    }
}

extension LoomMacPageView: NSDraggingSource {
    package override func validRequestor(forSendType sendType: NSPasteboard.PasteboardType?, returnType: NSPasteboard.PasteboardType?) -> Any? {
        guard documentTextInput == nil else { return super.validRequestor(forSendType: sendType, returnType: returnType) }
        let takes = LoomTextKitEditor.serviceTypes.contains
        if let text = selectedText, LoomTextService.isAccepted(sends: sendType.map(takes), returns: returnType.map(takes), hasSelection: !text.isEmpty, isEditable: true) { return self }
        return super.validRequestor(forSendType: sendType, returnType: returnType)
    }
    package override func writeSelection(to pboard: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool {
        guard documentTextInput == nil else { return super.writeSelection(to: pboard, types: types) }
        guard let text = selectedText, !text.isEmpty else { return false }
        return LoomTextKitEditor.writeService(NSAttributedString(string: text), to: pboard, types: types)
    }
    package override func readSelection(from pboard: NSPasteboard) -> Bool {
        guard documentTextInput == nil else { return super.readSelection(from: pboard) }
        guard selectedText != nil, let text = pboard.string(forType: .string) else { return false }
        insertText(text, replacementRange: selectedRange())
        return true
    }
    package func draggingSession(_: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        [.copy, context == .withinApplication ? .move : .delete]
    }
    package func draggingSession(_: NSDraggingSession, endedAt _: NSPoint, operation: NSDragOperation) { endTextDrag(operation) }
}

extension LoomMacPageView: LoomHitRoutingHost, LoomOverlayEffectHost, LoomBusyHost {
    var isRightToLeftLayout: Bool { userInterfaceLayoutDirection == .rightToLeft }
    var ownHit: LoomPlatformView { self }
    var isHosted: Bool { superview != nil }
    func takesClick(at p: CGPoint) -> Bool {
        text.theme.colorOrNil(.token(backgroundToken)).map { $0.alpha > 0 } == true
            || pageTakesClick(at: p)
    }
}

extension LoomMacPageView: LoomPageView, LoomHorizontalScrollConsumer, NSTextContent {
    package var selectedPageText: (id: String, range: NSRange, text: String)? {
        guard var reply = session.handle?.observe([.string("selectionCopy"), .bool(true)]),
              let id = reply.text(), let start = reply.count(), let text = reply.text() else { return nil }
        return (id, NSRange(location: start, length: text.utf16.count), text)
    }
    package func clearTextSelection(inID id: String) {
        if session.handle?.observe([.string("selectionCopy"), .string(id), .bool(true)])?.firstFlag == true { needsLayout = true }
    }
    package override var isEditable: Bool { super.isEditable || editing != nil }
    private var firstEditor: UInt64? {
        guard page?.closed == false, NodeKind.pageEditors.contains(where: session.document.has),
              var reply = session.handle?.observe([.string("firstEditor")]) else { return nil }
        return reply.integer(8)
    }
    package var hasTextInput: Bool { firstEditor != nil }
    package func firstTextInputResponder() -> LoomPlatformResponder? {
        if makeHostField != nil { updateNow() }
        if focusedField != nil { return window?.firstResponder }
        guard let id = firstEditor else { return nil }
        if let input = hostField(id) { return input.responder }
        return isEditable || send([.int(16), .int(Int(truncatingIfNeeded: id)), .int(0)]) ? self : nil
    }
    package var focusedFieldId: String? {
        if let field = focusedField { return LoomFocusTraversal.fieldId(field) }
        return window?.firstResponder === self ? typedField.flatMap { $0.id.isEmpty ? nil : $0.id } : nil
    }
    package var hasEnteredText: Bool {
        if slots.mounts.values.contains(where: { $0.element.kind == .textField && !$0.element.style.text.isEmpty }) { return true }
        guard var reply = editing?.body, let text = reply.text(), reply.count() != nil, let anchor = reply.count(), let caret = reply.count() else { return false }
        return !text.isEmpty || max(anchor, caret) > 0
    }
    private var typedField: (id: String, isSecret: Bool)? {
        guard let id = editing?.id, var reply = session.handle?.observe([.string("editing"), id, .string("paste")]),
              let name = reply.text(), let secret = reply.byte() else { return nil }
        return (name, secret == 1)
    }
    package func paste(_ text: String) -> Bool {
        guard session.hasHandler("paste"), let id = focusedFieldId else { return false }
        let isSecret = focusedField.map { $0.style.secure || !$0.style.secretField.isEmpty } ?? (typedField?.isSecret == true)
        return handleTaking("paste", [.string(id), .string(isSecret ? "" : text)])
    }
    package func textInputResponder(id: String) -> LoomPlatformResponder? {
        if let field = hostField(id: id) { return field.element.style.disabled ? nil : field.input.responder }
        return !id.isEmpty && send([.int(16), .string(id), .int(0)]) ? self : nil
    }
    package func focusField(id: String, selectAll: Bool) -> Bool {
        guard !id.isEmpty, let window else { return false }
        if let field = hostField(id: id) {
            guard !field.element.style.disabled, window.makeFirstResponder(field.input.responder) else { return false }
            if selectAll { _ = window.firstResponder?.tryToPerform(#selector(NSText.selectAll(_:)), with: nil) }
            return true
        }
        guard send([.int(16), .string(id), .int(selectAll ? 1 : 0)]) else { return false }
        return window.makeFirstResponder(self)
    }

    @available(macOS 11.0, *) package var contentType: NSTextContentType? {
        get {
            guard window?.firstResponder === self, var reply = editing?.body, reply.text() != nil, let guards = reply.count() else { return nil }
            return guards & 8 != 0 ? .username : nil
        }
        set {}
    }
    package func guardTyping(focused: Bool? = nil) {
        guard guardsTyping || holdsSecureEntry else { return }
        var reply = focused ?? (window?.firstResponder === self) ? editing?.body : nil
        let guards = reply?.text() == nil ? 0 : reply?.count() ?? 0
        holdSecureEntry(guards & 2 != 0 && window?.isKeyWindow == true)
        let keyboards = guards & 4 == 0 ? nil : [NSAllRomanInputSourcesLocaleIdentifier]
        if inputContext?.allowedInputSourceLocales != keyboards { inputContext?.allowedInputSourceLocales = keyboards }
    }
    private func holdSecureEntry(_ wanted: Bool) {
        guard holdsSecureEntry != wanted else { return }
        holdsSecureEntry = wanted
        Self.switchSecureEntry(wanted)
    }

    @discardableResult package func traverse(forward: Bool) -> Bool {
        let moved = send([.int(5), .bool(forward)])
        if makeHostField != nil {
            updateNow()
            if let field = editing?.field, let input = hostField(field) { window?.makeFirstResponder(input.responder) }
        }
        if moved { announceFocus() }
        return moved
    }

    private func sceneKey(_ event: NSEvent) -> Bool {
        guard session.document.uses(.physics, .scene3d), let handle = session.handle else { return false }
        let name = LoomApp.Value.string(LoomPlugins.keyName(event))
        let modifiers = Int(event.eventModifiers.rawValue >> 17 & 15) | (event.isARepeat ? 32 : 0)
        guard var reply = handle.observe([.string("gameKey"), name, .int(modifiers)]), let taken = reply.byte() else { return false }
        if taken == 1 { session.dirty = true; needsLayout = true }
        if reply.byte() == 1, session.handle("key", [name, .bool(true)], directInput: true) { return true }
        return taken == 1
    }

    private func releaseKeys(_ event: NSEvent?) -> Bool {
        guard session.document.uses(.physics, .scene3d),
              var reply = session.handle?.observe([.string("gameKey"), event.map { .string(LoomPlugins.keyName($0)) } ?? .null]) else { return false }
        let taken = reply.byte() == 1
        while let event = reply.text(), let args = reply.values() { session.handle(event, args) }
        return taken
    }

    package override func keyUp(with event: NSEvent) {
        if !releaseKeys(event) { super.keyUp(with: event) }
    }

    package override func becomeFirstResponder() -> Bool {
        guard super.becomeFirstResponder() else { return false }
        guardTyping(focused: true)
        return true
    }

    package override func resignFirstResponder() -> Bool {
        hostedTextSelection?.clear()
        guard super.resignFirstResponder() else { return false }
        guardTyping(focused: false)
        _ = releaseKeys(nil)
        send([.int(16), .null])
        return true
    }

    package override func keyDown(with event: NSEvent) {
        guard allowsKeys else { return }
        if documentTextInput != nil { return super.keyDown(with: event) }
        updateNow()
        if let edit = editing {
            if !hasMarkedText() {
                let letter = event.charactersIgnoringModifiers.map(LoomApp.Value.string) ?? .null
                if send([.int(11), .int(Int(event.keyCode)), letter, .int(Int(event.eventModifiers.rawValue))], editor: edit.id) { return }
            }
            interpretKeyEvents([event])
        } else if sceneKey(event) {
            return
        } else if event.keyCode == 48 {
            traverse(forward: !event.modifierFlags.contains(.shift))
        } else if extendsSelection(event) {
            return
        } else if event.keyCode != 53, let name = LoomPlatformView.keyName(event) ?? event.shortcutName, send([.int(4), .string(name), .bool(event.isARepeat), .bool(event.modifierFlags.contains(.shift))]) {
            return
        } else if event.keyCode == 53, send([.int(16), .int(-1)]) {
            return
        } else { super.keyDown(with: event) }
    }

    package override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self, event.modifierFlags.contains(.command), let edit = editing else { return super.performKeyEquivalent(with: event) }
        let letter = event.charactersIgnoringModifiers.map(LoomApp.Value.string) ?? .null
        return send([.int(11), .int(Int(event.keyCode)), letter, .int(Int(event.eventModifiers.rawValue))], editor: edit.id) || super.performKeyEquivalent(with: event)
    }

    @discardableResult private func command(_ selector: Selector) -> Bool {
        if selector == #selector(copy(_:)), editing == nil, let hostedTextSelection { hostedTextSelection.copy(); return true }
        return command(NSStringFromSelector(selector)) { LoomHostPasteboard.text }
    }
    package func copySelection(_ text: String, _ pieces: [LoomCopiedPiece]) {
        if let copyAttributedText, let styled = styledText(pieces), copyAttributedText(styled) { return }
        if copyText?(text) != true { putText(text) }
    }

    private static let ownActions = Set(["cut:", "paste:", "undo:", "redo:", "delete:", "ignoreSpelling:"].map(NSSelectorFromString))
    package override func responds(to action: Selector!) -> Bool {
        documentTextInput == nil && action.map { Self.ownActions.contains($0) || session.document.has(.textField) && Self.documentTextInputOptionalActions.contains($0) } == true || super.responds(to: action)
    }
    @discardableResult override func runCommand(_ action: Selector, sender: Any?) -> Bool {
        documentTextInput == nil ? performsSystemCommand(NSStringFromSelector(action), sender: sender) || command(action) : super.runCommand(action, sender: sender)
    }
    package override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        guard documentTextInput == nil else { return super.validateUserInterfaceItem(item) }
        guard let selector = item.action else { return false }
        guard editing != nil else {
            return selector == #selector(copy(_:)) && (hostedTextSelection?.hasSelection() ?? (session.handle?.observe([.string("selectionMenu")]) != nil))
        }
        let command = NSStringFromSelector(selector)
        if let entry = LoomPageChecking.menu.first(where: { $0.action == command }), let switches = LoomPageChecking.app?.read() {
            (item as? NSMenuItem)?.state = switches[keyPath: entry.isOn] ? .on : .off
        }
        return allows(command)
    }
    @objc func copy(_ sender: Any?) { runCommand(#selector(copy(_:)), sender: sender) }

    package override func insertText(_ string: Any, replacementRange: NSRange) {
        guard documentTextInput == nil else { return super.insertText(string, replacementRange: replacementRange) }
        edit(string, replacementRange)
    }
    package override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        guard documentTextInput == nil else { return super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange) }
        edit(string, replacementRange, marking: selectedRange)
    }
    package override func unmarkText() {
        super.unmarkText()
        if let composition { send([.int(15)], editor: composition) }
        composition = nil
    }
    private var ranges: (selected: NSRange, marked: NSRange)? {
        guard var reply = editing?.body, reply.text() != nil, reply.count() != nil,
              let anchor = reply.count(), let caret = reply.count(), let from = reply.count(), let to = reply.count(), to >= from else { return nil }
        return (NSRange(location: min(anchor, caret), length: abs(caret - anchor)),
                NSRange(location: from == UInt32.max ? NSNotFound : from, length: to - from))
    }
    package override func markedRange() -> NSRange { ranges?.marked ?? super.markedRange() }
    package override func selectedRange() -> NSRange { ranges?.selected ?? super.selectedRange() }
    package override func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? {
        guard documentTextInput == nil else { return super.attributedSubstring(forProposedRange: range, actualRange: actualRange) }
        guard let id = editing?.id, let span = Range(range),
              var reply = session.handle?.observe([.string("editing"), id, .string("substring"), .int(span.lowerBound), .int(span.upperBound)]),
              let location = reply.count(), let length = reply.count(), let text = reply.text() else { return nil }
        actualRange?.pointee = NSRange(location: location, length: length)
        return NSAttributedString(string: text)
    }
    package override func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        guard documentTextInput == nil else { return super.firstRect(forCharacterRange: range, actualRange: actualRange) }
        guard let window, let span = Range(range), let id = editing?.id, let handle = session.handle else { return .zero }
        var reply = handle.observe([.string("editing"), id, .int(span.lowerBound), .int(span.upperBound)])
        if reply == nil { reply = handle.observe([.string("editing"), id, .string("bounds")]) }
        guard let box = reply?.rect() else { return .zero }
        if let start = reply?.count(), let length = reply?.count() {
            actualRange?.pointee = NSRange(location: start, length: length)
        } else { actualRange?.pointee = range }
        return window.convertToScreen(convert(box, to: nil))
    }
    package override func characterIndex(for screenPoint: NSPoint) -> Int {
        guard documentTextInput == nil else { return super.characterIndex(for: screenPoint) }
        guard let window, let id = editing?.id else { return NSNotFound }
        let p = convert(window.convertPoint(fromScreen: screenPoint), from: nil)
        var reply = session.handle?.observe([.string("editing"), id, .double(p.x), .double(p.y), .null])
        return reply?.count() ?? NSNotFound
    }
}
