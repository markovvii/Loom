import CLoomBridge
import Foundation
import LoomCore
import LoomCoreAnimation
import LoomCoreAnimationCA

class LoomPageLayers: LoomHostedMediaHost, LoomSurfaceHost, LoomTextLayerHost, LoomImageLayerHost, LoomGlassHost {
    weak var hostView: LoomHost?
    var theme: LoomTheme { didSet { themeGeneration &+= 1; suppliedWallpaper = nil } }
    var materialTint: (value: Value, generation: Int, color: CGColor)?
    private(set) var themeGeneration = 0
    var readsThemeWallpaper = false
    var suppliedWallpaper: (mode: LoomWallpaperMode?, phase: Int)?
    var detaches = 0, renders = 0
    var imagesReleased = false
    let root: CALayer
    var scale: CGFloat = 2, interfaceScale: CGFloat = 1
    var fractionalFrames = false
    var timePickersCount = 0, codeFieldsCount = 0, keyEntriesCount = 0
    var space = LoomRasterSpace.of(nil)
    var createMargin: CGFloat = 200, keepMargin: CGFloat = 520
    var liveLayers = 0, createdLayers = 0
    var hostedPlaybackChecks = 0, hostedPlaybackSkips = 0
    var counters = LoomRenderCounters()
    func didDrawLiveText() { counters.liveTextDrawn &+= 1 }
    static var skipsStableHostedPlayback = true
    let gradientSpaces = LoomGradientSpaces<CAGradientLayer>()
    var windowInactive = false
    var animation: Double = 0
    var flushCurve: LoomCurve?
    var rescaling = false, tracking = false, liveResizing = false
    private weak var cachedScrollLayer: ScrollLayer?
    private var cachedScrollWindow: CGRect = .zero
    var suppressesLayoutAnimations: Bool { liveResizing || rescaling || LoomAppearance.isChanging }
    var trust: LoomTrust = .untrusted
    var effectBudget: LoomEffectBudget?
    var emitterGate = LoomUserActionGate(runsPerAction: LoomEffectBudget.plugin.emitters)
    var shaderLibrary: Int?, portableShaders: Set<String> = []
    var hostedLayers: LoomHostedLayerFactory?, hostedLayerFilter: LoomHostedLayerFilter?
    func offersHostedLayer(_ e: Element) -> Bool {
        hostedLayers != nil && (hostedLayerFilter?(e) ?? true)
    }
    var presentations: [ObjectIdentifier: LoomHostedPresentation] = [:]
    var raisedHost: (() -> CALayer?)?
    var hostsLeaveTheirTree: Bool { !presentations.isEmpty }
    let followHub = LoomFollowHub()
    private(set) lazy var pausedLayers = NSHashTable<CALayer>.weakObjects()
    var createdSincePause: [CALayer] = []
    var slideSerial = 0
    var controls: [ObjectIdentifier: Element] = [:]
    var nativeKinds: Set<NodeKind> = [.searchField, .tokenField]

    var pluginsMoveGlass = false {
        didSet {
            guard pluginsMoveGlass != oldValue else { return }
            for group in liveGlassGroups.values where group.blends { group.membershipDirty = true }
            if blendingGlassGroupCount > 0 { placeGlassGroups(blendingOnly: true) }
        }
    }
    var quietAppears = false

    var glassPool: [LoomGlassKey: [LoomGlass]] = [:]
    private(set) lazy var hostedGlassPool = LoomHostedGlassPool<LoomHostedGlassSlot>()
    var glassFactory: LoomGlassFactory?, glassGroupFactory: LoomGlassGroupFactory?
    private(set) lazy var glassTierPool = LoomGlassTierPool<LoomGlassTier>()
    var liveGlassGroups: [ObjectIdentifier: LoomHostedGlassGroupSlot] = [:]
    var blendingGlassGroupCount = 0
    var materialPool: [LoomMaterialKey: [LoomMaterial]] = [:]
    private(set) lazy var followingMaterials = NSHashTable<LoomMaterial>.weakObjects()
    var glassMotionPassStart: CFTimeInterval?
    var glassPlacementClock: () -> CFTimeInterval = CACurrentMediaTime
    var scheduleGlassPlacement: (CFTimeInterval, DispatchWorkItem) -> Void = { delay, work in
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    var onMediaPlaybackEvent: ((Element, Value) -> Void)?
    private(set) lazy var spoilerLayers = NSHashTable<TextLayer>.weakObjects()
    lazy var emojiLayers = NSHashTable<LoomInlineEmoji>.weakObjects()
    private(set) lazy var inlineMediaLayers = NSHashTable<LoomInlineEmoji>.weakObjects()
    private(set) var playingHosts: [LoomLayer] = []
    private(set) lazy var dataHostedLayers = NSHashTable<LoomLayer>.weakObjects()
    private(set) lazy var activeHosts = NSHashTable<LoomLayer>.weakObjects()
    var activeSlack: HostedPlaybackSlack?, idleSlack: HostedPlaybackSlack?
    var unplacedHosts: [LoomLayer] = []
    private(set) lazy var motionHosts = NSHashTable<LoomLayer>.weakObjects()
    var layerHostShown = false
    private(set) lazy var viewportPlaybackHosts = NSHashTable<LoomLayer>.weakObjects()
    var hostedStartDwell: CFTimeInterval = 0
    var hostedStartBudget = Int.max, hostedStartScans = 0
    var hostedScrollVelocity = CGPoint.zero
    var heldHostedStarts = false
    var hostedStartClock: () -> CFTimeInterval = CACurrentMediaTime
    var nativePlayback: [ObjectIdentifier: NativePlayback] = [:]
    var playsInBackgroundWindow = false, backgroundPlayback = false
    var hasPlayableMedia: Bool { inlineMediaLayers.count > 0 || playingHosts.count > 0 || viewportPlaybackHosts.count > 0 || !nativePlayback.isEmpty }
    var onInlineMedia: (() -> Void)?

    func inlineMediaAdded() { onInlineMedia?() }

    func leavesBeforeFirstFrame(_ rect: CGRect, visible: CGRect) -> Bool {
        LoomHostedStarts.leaves(rect, visible: visible, velocity: hostedScrollVelocity)
    }

    func addPlayingHost(_ l: LoomLayer) {
        guard l.playingHostIndex == nil else { return }
        l.hostedGeneration = -1
        l.playingHostIndex = playingHosts.count
        playingHosts.append(l)
    }

    func removePlayingHost(_ l: LoomLayer) {
        guard let i = l.playingHostIndex else { return }
        l.playingHostIndex = nil
        if !unplacedHosts.isEmpty { unplacedHosts.removeAll { $0 === l } }
        let last = playingHosts.removeLast()
        guard last !== l else { return }
        playingHosts[i] = last
        last.playingHostIndex = i
    }

    func updateInlinePlayback(visible: CGRect?, attachedViewport: CGRect? = nil) {
        if viewportPlaybackHosts.count > 0 { updateViewportHostedPlayback(visible: attachedViewport) }
        if playingHosts.count > 0 { updateHostedPlayback(visible: visible) }
        for media in inlineMediaLayers.allObjects {
            guard let layer = media.parent, media.hasMedia else { inlineMediaLayers.remove(media); continue }
            media.updatePlayback(visible: backgroundPlayback ? nil : visible) { layer.convert($0, to: root) }
        }
    }

    var particleEmitters: NSHashTable<LoomEmitterLayer>?
    var dustFrozen = false {
        didSet {
            guard dustFrozen != oldValue else { return }
            (hostView as? LoomView)?.rustPage?.surfaceChanged()
            for t in spoilerLayers.allObjects { t.dustFrozen = dustFrozen }
            for emitter in particleEmitters?.allObjects ?? [] { SpoilerDust.freeze(emitter, dustFrozen) }
        }
    }

    init(theme: LoomTheme, root: CALayer) {
        self.theme = theme
        self.root = root
        LoomCaches.watchMemoryPressure()
    }

    deinit {
        for host in playingHosts + viewportPlaybackHosts.allObjects { unhost(host) }
        for emoji in emojiLayers.allObjects { emoji.removeAll() }
        ImageLayer.endRequests(under: root)
        LoomLayerTransaction.still { Self.dismantle(root) }
    }

    static func dismantle(_ layer: CALayer) {
        guard let sublayers = layer.sublayers else { return }
        let hosted = (layer as? LoomLayer)?.hosted?.layer
        for s in sublayers where s !== hosted { dismantle(s) }
        layer.sublayers = nil
    }

    func resizeRoot(_ frame: CGRect) {
        guard root.frame != frame else { return }
        LoomLayerTransaction.still { root.frame = frame }
        updatePostponedImages()
    }

    func presentationHost(for element: Element) -> LoomPresentationHost? {
        LoomPresentationPlan.route(around: element, in: presentations, outermost: false)?.host
    }

    func layerFrame(_ e: Element, in target: CALayer) -> CGRect? {
        guard let l = e.renderObject as? CALayer, l.superlayer != nil else { return nil }
        return l.convert(l.bounds, to: target)
    }

    func layerFrameInRoot(_ e: Element) -> CGRect? {
        guard let l = e.renderObject as? CALayer, l.superlayer != nil else { return (hostView as? LoomView)?.rustPage?.displayFrame(e) }
        return frameInRoot(l.bounds, in: l)
    }

    private func frameInRoot(_ frame: CGRect, in layer: CALayer) -> CGRect {
        if LoomShaders.live > 0, let r = shadedFrameInRoot(layer, frame: frame) { return r }
        return layer.convert(frame, to: root)
    }

    static let residualPrefix = "loom.residual."
    func addResidual(_ l: CALayer, from: CGPoint, to: CGPoint, oldSize: CGSize, newSize: CGSize, curve: LoomCurve) {
        var tracks: [LoomResidualTrack] = [], paths: [UInt8] = [], keys: [String] = []
        let active = ((l as? LoomLayer)?.mayMove ?? true) ? (l.animationKeys() ?? []) : []
        let now = active.isEmpty ? 0 : l.convertTime(CACurrentMediaTime(), from: nil)
        for k in active {
            guard let a = l.animation(forKey: k) as? CABasicAnimation else { continue }
            let residual = k.hasPrefix(LoomPageLayers.residualPrefix), start = paths.count
            if let p = a.keyPath { paths.append(contentsOf: p.utf8) }
            var t = LoomResidualTrack()
            (t.pathStart, t.pathLength, t.residual) = (start, paths.count - start, residual)
            if residual {
                keys.append(k)
                (t.begin, t.duration, t.speed) = (a.beginTime, a.duration, Double(a.speed))
                if let n = a.fromValue as? NSNumber { t.first = n.doubleValue }
                else if let p = (a.fromValue as? NSValue)?.pointValue { (t.first, t.second, t.hasPoint) = (Double(p.x), Double(p.y), true) }
                if let s = a as? CASpringAnimation { (t.a, t.b, t.c, t.d, t.spring) = (Double(s.mass), Double(s.stiffness), Double(s.damping), Double(s.initialVelocity), true) }
                else if let f = a.timingFunction {
                    var c1: [Float] = [0, 0], c2: [Float] = [0, 0]
                    f.getControlPoint(at: 1, values: &c1); f.getControlPoint(at: 2, values: &c2)
                    (t.a, t.b, t.c, t.d, t.eased) = (Double(c1[0]), Double(c1[1]), Double(c2[0]), Double(c2[1]), true)
                }
            }
            tracks.append(t)
        }
        let motion = loom_residual_motion(Double(from.x), Double(from.y), Double(to.x), Double(to.y), Double(oldSize.width), Double(oldSize.height), Double(newSize.width), Double(newSize.height), now, tracks, tracks.count, paths, paths.count)
        guard motion.starts else { return }
        (l as? LoomLayer)?.mayMove = true
        if motion.folded { keys.forEach(l.removeAnimation(forKey:)) }
        func install(_ path: String, _ value: Any, shared: Bool = false) {
            slideSerial &+= 1
            let anim = shared && curve.delay == 0 ? LoomSharedMove.additivePosition.animation(from: value, curve: curve) : curve.animation(keyPath: path, from: value, to: shared ? NSValue(point: .zero) : NSNumber(value: 0), additive: true)
            l.add(anim, forKey: LoomPageLayers.residualPrefix + String(slideSerial))
        }
        if motion.moves { install("position", NSValue(point: CGPoint(x: motion.x, y: motion.y)), shared: true) }
        if motion.changesHeight { install("bounds.size.height", NSNumber(value: motion.height)) }
        if motion.changesWidth { install("bounds.size.width", NSNumber(value: motion.width)) }
    }

    var prefersSharedTextRasters = false
    weak var images: LoomImageSource?

    private lazy var pendingImages = NSHashTable<ImageLayer>.weakObjects()
    private(set) var hasPendingImagePriorities = false

    func trackImagePriority(_ image: ImageLayer) {
        pendingImages.add(image)
        hasPendingImagePriorities = true
    }

    func untrackImagePriority(_ image: ImageLayer) {
        guard hasPendingImagePriorities else { return }
        pendingImages.remove(image)
        hasPendingImagePriorities = pendingImages.count > 0
    }

    static let imageResizePause = 0.25
    private let postponedImages = LoomPostponedImages<ImageLayer>(pause: LoomPageLayers.imageResizePause)
    private(set) var postponesImages = false
    static let shownImageLimit = 4096
    private var shownImages = Set<String>()

    var imageResizeClock: () -> CFTimeInterval = CACurrentMediaTime

    var distantImagesResize: Bool { postponedImages.resizes(at: imageResizeClock()) }

    func postpone(_ image: ImageLayer) { postponedImages.add(image) }

    func hasShown(imageNamed name: String) -> Bool { shownImages.contains(name) }

    func noteShown(imageNamed name: String) {
        if shownImages.count >= Self.shownImageLimit { shownImages.removeAll(keepingCapacity: true) }
        shownImages.insert(name)
    }

    func postponingImages(_ changes: () -> Void) {
        if postponesImages { return changes() }
        postponesImages = true
        changes()
        postponesImages = false
        loadPostponedImages()
    }

    func loadPostponedImages() {
        guard !postponedImages.isEmpty else { return }
        cachedScrollLayer = nil
        let touched = (hostView as? LoomView)?.layerScroll?.touchedScroll != nil
        let wait = postponedImages.load(margin: createMargin, clock: imageResizeClock, touched: touched, isNear: { nearsViewport($0, margin: $1) }, load: { loadPostponed($0) })
        cachedScrollLayer = nil
        if let wait { schedulePostponedImages(after: wait) }
    }

    func updatePostponedImages() {
        guard !postponedImages.isEmpty else { return }
        loadPostponedImages()
        if hasPendingImagePriorities { updateImagePriorities() }
    }

    private func loadPostponed(_ image: ImageLayer) {
        guard let e = image.owner, e.renderObject === image else { return }
        image.configure(e, theme: theme)
    }

    private func schedulePostponedImages(after wait: Double) {
        let timer = Timer(timeInterval: wait, repeats: false) { [weak self] _ in
            guard let self else { return }
            if let wait = self.postponedImages.wake(clock: self.imageResizeClock) { return self.schedulePostponedImages(after: wait) }
            LoomFrameCommit.deliver { [weak self] in self?.updatePostponedImages() }
        }
        RunLoop.main.add(timer, forMode: .common)
    }

    private func nearsViewport(_ image: CALayer, margin: CGFloat) -> Bool {
        LoomImageVisibility.isNear(image, root: root, margin: margin, parent: { $0.superlayer }, placement: { inner, outer in
            if outer === root {
                return (root.bounds, inner.loomFrame(in: root))
            }
            guard let scroll = outer as? ScrollLayer, let e = scroll.owner else { return nil }
            let window: CGRect
            if cachedScrollLayer === scroll {
                window = cachedScrollWindow
            } else {
                window = CGRect(origin: e.scrollOffset, size: scroll.bounds.size)
                cachedScrollLayer = scroll
                cachedScrollWindow = window
            }
            return (window, inner.loomFrame(in: scroll.content))
        })
    }

    func updateImagePriorities() {
        for image in pendingImages.allObjects {
            guard let owner = image.owner, let frame = layerFrameInRoot(owner),
                  image.updateViewportPriority(LoomImageVisibility.isVisible(frame, of: owner, in: root.bounds, clip: layerFrameInRoot)) else {
                pendingImages.remove(image)
                continue
            }
        }
        hasPendingImagePriorities = pendingImages.count > 0
    }
}

extension LoomPageLayers: LoomPausedLayerStore {
    func holdsPaused(_ layer: LoomPausableLayer) -> Bool { (layer as? CALayer).map(pausedLayers.contains) ?? false }

    func notePaused(_ layer: LoomPausableLayer) {
        guard let layer = layer as? CALayer else { return }
        pausedLayers.add(layer)
    }
}
