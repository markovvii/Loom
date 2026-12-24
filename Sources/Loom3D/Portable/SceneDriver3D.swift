import Foundation
import LoomCore
import LoomGame
import LoomSIMD
import protocol LoomUI.LoomModelAssetSource

public final class SceneDriver3D {
    public enum GlyphStyle {
        case ascii(bold: Bool)
        case surface(weight: Int)
    }

    public typealias GlyphProvider = (_ text: String, _ width: Int, _ height: Int, _ style: GlyphStyle) -> [UInt8]?

    public static let maxScenes = 4
    static let longestStep = 0.1

    let scene = Scene3DModel()
    private let raster = SceneRaster3D()
    private var asciiConfig: Ascii3DConfig?
    private var asciiPass: AsciiPass3D?
    private var fogColor: UInt32 = 0
    public var glyphProvider: GlyphProvider? {
        get { raster.glyphProvider }
        set {
            raster.glyphProvider = newValue
            asciiPass = nil
            needsDraw = true
        }
    }

    public var glyphMask: SceneGlyph3D? {
        get { raster.glyphMask }
        set {
            raster.glyphMask = newValue
            asciiPass = nil
            needsDraw = true
        }
    }
    private var sprites: [String: SceneSprite3D] = [:]
    private var imageMaterials: [Node3D] = []
    private let tick: ((Double) -> Void)?
    private var primary = true
    private var handlers: Set<String> = []
    private var animationEventParameters: Int?
    private var handle: (String, [Value]) -> Void = { _, _ in }
    private var gravity = F3(0, -9.81, 0)
    private var budget = LoomTickBudget()
    private var physicsAwake = false
    private(set) var physics: ScenePhysics?
    let game = Scene3DGame()
    private weak var container: Element?
    private var spec = Value.null
    private(set) var camera = SceneCamera3D()
    private(set) var view = SceneView3D()
    private var gust: Float = 1
    private var contactShadows = true
    private(set) var paused = false
    private(set) var looked: (eye: F3, target: F3)?
    private var ticking = true
    private var tickFps: Double = 0
    private var size = CGSize.zero
    private var stirred = false
    private var lastTick = 0.0
    private var unseen = 0.0
    private var needsUpdate = true
    private var commandsPending = false
    public private(set) var needsDraw = true
    public private(set) var drawMs = 0.0
    public private(set) var hoverPaused = false

    public init(trust: LoomTrust, materials: [String: LoomShaderProgram] = [:], models: LoomModelAssetSource? = nil, tick: ((Double) -> Void)? = nil) {
        self.tick = tick
        scene.trust = trust
        scene.portableMaterials = materials
        scene.limits = SceneLimits.forTrust(trust)
        if let models {
            scene.allowsPhysics = trust == .app
            scene.modelResolver = { ModelLibrary.asset(named: $0, from: models, trust: $1) }
        }
    }

    public convenience init(trust: LoomTrust, materials: [String: LoomShaderProgram] = [:], models: LoomModelAssetSource? = nil,
                            handlers: Set<String>, animationEventParameters: Int = 1, handle: @escaping (String, [Value]) -> Void) {
        self.init(trust: trust, materials: materials, models: models, tick: handlers.contains("tick") ? { handle("tick", [.double($0)]) } : nil)
        self.handlers = handlers
        self.animationEventParameters = handlers.contains("animationEvent") ? animationEventParameters : nil
        self.handle = handle
    }

    deinit {
        physics?.removeAll()
    }

    public static func installingPhysics(in libraries: LoomLibraries, for document: Document,
                                         scenes: @escaping () -> [SceneDriver3D], redraw: @escaping () -> Void) -> LoomLibraries {
        let actions = ScenePhysics.actionNames.union(Scene3DGame.actionNames), queries = ScenePhysics.queryNames.union(Scene3DGame.queryNames)
        let names = document.functions.filter { actions.contains($0) || queries.contains($0) }
        guard !names.isEmpty else { return libraries }
        let result = LoomLibraries().merged(with: libraries)
        func target(_ name: String, _ args: [Value]) -> SceneDriver3D? {
            let drivers = scenes()
            guard drivers.count > 1, let id = Scene3DModel.targetID(name, args), !id.isEmpty else { return drivers.first }
            return drivers.first(where: { $0.scene.node(id) != nil }) ?? drivers.first
        }
        for name in names {
            if actions.contains(name), result.function(name, kind: .action) != nil {
                result.implementAction(name) { args, _ in
                    if target(name, args)?.perform(name, args) == true { redraw() }
                }
            } else if queries.contains(name), result.function(name, kind: .pure) != nil {
                result.implement(name) { args in
                    guard let driver = target(name, args) else { return ScenePhysics.emptyQuery(name) }
                    if Scene3DModel.worldQueries.contains(name) { return driver.worldQuery(name, args) }
                    if name == "g3d.tickBudget" { return driver.budget.value }
                    if let value = driver.queryGame(name, args) { return value }
                    return driver.physics?.query(name, args, in: driver.scene) ?? ScenePhysics.emptyQuery(name)
                }
            }
        }
        return result
    }

    public static func materials(in document: Document) -> [String: LoomShaderProgram] {
        var out: [String: LoomShaderProgram] = [:]
        for info in LoomShaderCode.shaders(in: document.meta) {
            if let program = LoomShaderCode.program(info), [.material, .instance, .place].contains(program.kind) { out[info.name] = program }
        }
        return out
    }

    public static func applies(to document: Document) -> Bool {
        document.uses(.scene3d)
    }

    public var wantsClock: Bool {
        scene.hasTerrainWork || !paused && (ticks && ticking || isLively || wantsPhysics || view.linear && scene.picturesSlide)
    }

    private var isLively: Bool {
        scene.moving || scene.tweening || scene.animatingModels || scene.swaying || stirred || !game.followSettled || animatingSprites || raster.animatesGrass || raster.animatesClouds || asciiAnimating || liveGlyphs
    }

    private var asciiAnimating: Bool {
        guard glyphProvider != nil, let asciiConfig, asciiConfig.animate else { return false }
        return asciiConfig.animatesWithoutNodes || scene.hasAnimatedAsciiNodes
    }

    private var animatingSprites: Bool {
        !sprites.isEmpty && scene.emitterNodes.contains { node in
            guard node.shown, let emitter = node.emitter, emitter.isActive else { return false }
            return sprites[emitter.spec.image] != nil
        }
    }

    private var liveGlyphs: Bool {
        guard glyphProvider != nil, !view.linear, asciiConfig == nil else { return false }
        if scene.hasWater, scene.nodes.contains(where: { $0.visible && $0.shown && $0.glyphIndex >= 0 && $0.glyph?.water == true }) { return true }
        return scene.shimmering && scene.liveNodes.contains { node in
            guard node.visible, node.shown, let glyph = node.glyph, !glyph.water else { return false }
            return glyph.live.rate > 0 || glyph.variants.contains { $0.glyph.live.rate > 0 }
        }
    }

    public var ticks: Bool { primary && tick != nil }
    public var pixels: [UInt8] { asciiPass?.pixels ?? raster.pixels }
    public var width: Int { asciiPass?.width ?? raster.width }
    public var height: Int { asciiPass?.height ?? raster.height }

    public func sync(_ element: Element, primary: Bool = true) {
        if self.primary != primary {
            self.primary = primary
            lastTick = scene.time
            if let physics { applyTiming(physics) }
        }
        if container !== element {
            container = element
            scene.structureDirty = true
            needsDraw = true
        }
        var changed = element.style.scene3d != spec
        if changed { configure(element.style.scene3d) }
        if scene.sync(element) {
            (needsUpdate, needsDraw, changed) = (true, true, true)
            scene.dropEventsOfReplacedModels()
        }
        if scene.hasPendingModels, scene.refreshPendingModels() { (needsUpdate, needsDraw, changed) = (true, true, true) }
        syncPhysics()
        if scene.batchesDirty { scene.rebuildBatches() }
        if changed, !scene.swayNodes.isEmpty { stirred = true }
        if element.frame.size != size {
            size = element.frame.size
            needsDraw = true
        }
        scene.dispatchModelEvents(parameters: animationEventParameters, to: handle)
    }

    private func configure(_ value: Value) {
        let previousFields = spec.asRecord?["fields"] ?? .null
        spec = value
        let fields = value.asRecord, followed = camera.follow
        camera = SceneCamera3D(fields?["camera"])
        if camera.follow != followed { game.forgetTarget() }
        game.configureRig(fields, smoothing: camera.smoothing, seed: seed)
        view.background = Scene3DModel.color(fields?["background"], 0)
        fogColor = fields?["fogColor"].map { Scene3DModel.color($0, 0xFFFF_FFFF) } ?? view.background
        view.fogColor = Scene3DModel.rgb(fogColor)
        view.fog = nil
        if let fog = fields?["fog"]?.asList, fog.count == 2 { view.fog = (Scene3DModel.float(fog[0], 10), Scene3DModel.float(fog[1], 40)) }
        view.triangles = scene.limits.triangles
        view.shadows = SceneShadows3D(fields)
        scene.linear = fields?["linear"]?.isTruthy ?? false
        view.linear = scene.linear
        view.atmosphere = view.linear ? SceneAtmosphere3D() : SceneAtmosphere3D(fields)
        gust = Scene3DModel.float(fields?["gust"], 1).clamped(0...6)
        contactShadows = !view.linear && (fields?["contactShadows"]?.isTruthy ?? true)
        asciiConfig = view.linear ? nil : Ascii3DConfig(fields?["ascii"])
        if asciiConfig == nil { asciiPass = nil }
        view.frost = Scene3DModel.float(fields?["frost"], 0).clamped(0...1)
        view.wetness = Scene3DModel.float(fields?["wetness"], 0).clamped(0...1)
        view.vignette = SceneVignette3D.intensity(Scene3DModel.float(fields?["vignette"], 0), linear: view.linear, ascii: asciiConfig != nil)
        scene.wind = Scene3DModel.wind(fields?["fields"] ?? .null)
        gravity = Scene3DModel.vec(fields?["gravity"], F3(0, -9.81, 0))
        budget.configure(fields, trust: scene.trust)
        if let physics {
            configurePhysics(physics)
            if previousFields != (fields?["fields"] ?? .null) { physics.wakeAll() }
            physicsAwake = !physics.sleeping
        }
        paused = fields?["paused"]?.isTruthy ?? false
        let ticked = ticking
        ticking = fields?["ticks"]?.isTruthy ?? true
        tickFps = ScenePluginPolicy.tickFps(fields?["tickFps"])
        if ticking, !ticked { lastTick = scene.time }
        hoverPaused = fields?["hoverPaused"]?.isTruthy ?? false
        needsDraw = true
    }

    private var fixedTicks: Bool { primary && handlers.contains("fixedTick") && !budget.frozen }

    private var wantsPhysics: Bool {
        guard let physics, !physics.clock.paused, physics.clock.timeScale > 0, !physics.world.watchdog.paused else { return false }
        return physicsAwake || fixedTicks || !physics.navAgents.isEmpty
    }

    private func applyTiming(_ ph: ScenePhysics) {
        ph.applyTiming(spec.asRecord, trust: scene.trust, fixedTicking: fixedTicks, ticksPerSecond: scene.limits.ticksPerSecond)
        guard fixedTicks else {
            ph.fixedTick = nil
            return
        }
        guard ph.fixedTick == nil else { return }
        ph.fixedTick = { [weak self, weak ph] in
            guard let self, let ph, self.fixedTicks else { return }
            let start = LoomTickBudget.threadMilliseconds()
            self.handle("fixedTick", [.double(Double(min(ph.tickEvery, ph.clock.hz)) / Double(ph.clock.hz))])
            guard let start, let end = LoomTickBudget.threadMilliseconds() else { return }
            let ms = max(0, end - start)
            if self.budget.record(ms), self.handlers.contains("budget3d") {
                ph.notes.append(("budget3d", [.string(self.budget.diagnostic)]))
            }
        }
    }

    private var seed: UInt64 {
        let seed = spec.asRecord?["seed"]?.asDouble ?? 1
        return seed.isFinite ? UInt64(max(1, min(abs(seed), 9_007_199_254_740_991))) : 1
    }

    private func configurePhysics(_ ph: ScenePhysics) {
        let fields = spec.asRecord
        applyTiming(ph)
        ph.fields = LoomPhysicsField.parse(fields?["fields"] ?? .null, dimensions: 3)
        ph.seed = seed
        ph.setGravity(gravity)
        ph.resume()
    }

    private func syncPhysics() {
        guard scene.bodiesChanged || (fixedTicks && physics == nil) else { return }
        scene.bodiesChanged = false
        if physics == nil {
            guard scene.hasBodies || fixedTicks else { return }
            let ph = ScenePhysics(trust: scene.trust, gravity: gravity, handlers: handlers)
            configurePhysics(ph)
            physics = ph
        }
        guard let physics else { return }
        scene.update()
        physics.sync(scene)
        physicsAwake = !physics.sleeping
    }

    private func physicsEvents() {
        guard let physics else { return }
        physics.dispatchEvents(in: scene, handle)
        if physicsAwake && physics.sleeping && handlers.contains("settle3d") {
            physicsAwake = false
            handle("settle3d", [])
        }
        physicsAwake = !physics.sleeping
    }

    private func updateWorld() {
        guard needsUpdate || commandsPending else { return }
        stirred = stirred || scene.swaying
        scene.update()
        needsUpdate = false
        commandsPending = false
    }

    private func worldQuery(_ name: String, _ args: [Value]) -> Value {
        var projection = view.viewProj
        if name == "g3d.jointPosition" && needsUpdate || commandsPending && !wantsClock { updateWorld() }
        if name == "g3d.pick", needsDraw {
            updateWorld()
            projection = cameraProjection(after: unseen, drawing: false)
        }
        return scene.worldQuery(name, args, size: size, viewProj: projection)
    }

    @discardableResult
    func perform(_ name: String, _ args: [Value]) -> Bool {
        if name == "g3d.sculpt" {
            updateWorld()
            guard scene.applySculpt(args, physics: physics, awake: &physicsAwake) else { return false }
        } else if let command = ModelCommand3D(rawValue: name) {
            if needsUpdate { updateWorld() }
            guard command.apply(args, in: scene) else { return false }
            commandsPending = true
        } else if let effect = game.applyCommand(name, args, in: scene, physics: physics) {
            guard effect.awake || effect.redraw else { return false }
            physicsAwake = physicsAwake || effect.awake
            commandsPending = true
        } else {
            guard let effect = physics?.applyBodyCommand(name, args, in: scene, gravity: &gravity) else { return false }
            physicsAwake = effect.awake
            commandsPending = true
        }
        needsDraw = true
        return true
    }

    func queryGame(_ name: String, _ args: [Value]) -> Value? {
        game.query(name, args, in: scene, trust: scene.trust, now: ProcessInfo.processInfo.systemUptime)
    }

    public func advance(_ elapsed: Double) {
        if scene.hasTerrainWork, !mesh() { return }
        guard !paused else { return }
        let step = min(max(elapsed.isFinite ? elapsed : 0, 0), Self.longestStep)
        needsDraw = needsDraw || isLively
        if view.linear, scene.picturesMove(from: scene.time, to: scene.time + step) { needsDraw = true }
        scene.time += step
        unseen += step
        if step > 0 { stirred = false }
        if let physics, wantsPhysics || physics.followers > 0 {
            physicsAwake = !physics.sleeping
            if physics.advance(step) { needsDraw = true }
        }
        scene.update(dt: Float(step))
        if let physics, physics.staticTweens > 0 { physics.placeStaticTweens() }
        needsUpdate = false
        commandsPending = false
        needsDraw = needsDraw || isLively
        defer {
            scene.dispatchModelEvents(parameters: animationEventParameters, to: handle)
            physicsEvents()
        }
        guard primary, ticking, let tick else { return }
        let passed = scene.time - lastTick
        guard passed >= ScenePluginPolicy.tickInterval(limit: scene.limits.ticksPerSecond, tickFps: tickFps) else { return }
        lastTick = scene.time
        tick((min(passed, 0.25) * 10_000).rounded() / 10_000)
    }

    @discardableResult
    private func mesh() -> Bool {
        let ready = scene.prepareTerrainHeights()
        syncPhysics()
        guard ready else { return false }
        scene.buildTerrainChunks()
        (needsUpdate, needsDraw) = (true, true)
        return true
    }

    public func finishTerrain(within seconds: Double) {
        let deadline = Date().addingTimeInterval(seconds)
        while scene.hasTerrainWork, Date() < deadline {
            mesh()
            if scene.hasTerrainWork { Thread.sleep(forTimeInterval: 0.001) }
        }
    }

    private func releaseTextures() {
        sprites.removeAll()
        imageMaterials.removeAll()
        guard !scene.materialTextures.isEmpty else { return }
        for node in scene.nodes { node.materialInputs = nil }
        scene.materialTextures.removeAll()
        scene.materialSourcesDirty = true
    }

    private func updateSprites(_ sprite: (String) -> SceneSprite3D?) {
        guard scene.trust == .app, scene.usesMaterialShaders || !scene.emitterNodes.isEmpty || !sprites.isEmpty else { return }
        let changed = scene.materialSourcesDirty
        if changed { imageMaterials.removeAll(keepingCapacity: true) }
        scene.syncMaterialInputs(source: { node in
            guard node.kind == .mesh || node.kind == .voxels, let shader = node.materialShader,
                  scene.portableMaterials[shader.name] != nil else { return nil }
            return node.materialSource
        }) { value in
            RasterMaterialInputs3D(value) { [weak self] in self?.needsDraw = true }
        }
        if changed {
            for node in scene.nodes where (node.materialInputs as? RasterMaterialInputs3D)?.hasImages == true {
                imageMaterials.append(node)
            }
        }
        var active: [String: SceneSprite3D] = [:]
        var seen: Set<String> = []
        func load(_ name: String) -> SceneSprite3D? {
            guard !name.isEmpty, seen.insert(name).inserted else { return active[name] }
            guard let image = sprite(name) else { return nil }
            active[name] = image
            if sprites[name] !== image { needsDraw = true }
            return image
        }
        for node in scene.emitterNodes where node.shown {
            guard let emitter = node.emitter, emitter.isActive || !emitter.particles.isEmpty else { continue }
            _ = load(emitter.spec.image)
        }
        if view.linear {
            for node in scene.nodes where node.shown {
                guard let gloss = node.gloss else { continue }
                for map in [gloss.texture, gloss.emissive] { _ = load(map.picture?.asset ?? "") }
            }
        } else {
            for node in imageMaterials where node.shown {
                (node.materialInputs as? RasterMaterialInputs3D)?.loadImages(load)
            }
        }
        if sprites.count != active.count { needsDraw = true }
        sprites = active
    }

    @discardableResult
    public func draw(width: Int, height: Int, sprite: (String) -> SceneSprite3D? = { _ in nil }) -> Bool {
        let allowed = 1...SceneRaster3D.maxSide
        guard size.width >= 1, size.height >= 1, allowed.contains(width), allowed.contains(height) else { return false }
        let start = DispatchTime.now().uptimeNanoseconds
        defer { scene.dispatchModelEvents(parameters: animationEventParameters, to: handle) }
        updateWorld()
        if asciiConfig != nil && glyphProvider != nil { releaseTextures() } else { updateSprites(sprite) }
        if width == self.width, height == self.height, !pixels.isEmpty, !needsDraw { return false }
        if scene.hasGrass || !scene.swayNodes.isEmpty || !scene.liveNodes.isEmpty || view.atmosphere.casts {
            view.phases.advance(scene, gust: gust, cloudSpeed: view.atmosphere.cloudSpeed)
            scene.gust = Float(view.phases.gust)
        }
        view.viewProj = cameraProjection(after: unseen, drawing: true)
        unseen = 0
        if let asciiConfig, let glyphMask {
            let pass = asciiPass ?? AsciiPass3D()
            let scale = min(Float(width) / Float(size.width), Float(height) / Float(size.height))
            guard pass.draw(scene, view, raster, config: asciiConfig, fogColor: fogColor,
                            width: width, height: height, scale: scale, mask: glyphMask) else { return false }
            asciiPass = pass
        } else {
            guard raster.draw(scene, view, width: width, height: height, sprites: sprites, points: SIMD2(Float(size.width), Float(size.height))) else { return false }
        }
        needsDraw = false
        drawMs = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
        return true
    }

    private func cameraProjection(after elapsed: Double, drawing: Bool) -> M4 {
        let place = drawing ? game.look : game.preview
        let (position, target, up, fov) = place(camera, scene, physics, elapsed)
        let turn = M3D.lookAt(eye: position, target: target, up: up)
        let distance = max(0.1, simd_length(position - target))
        let projection = camera.projection(distance: distance, aspect: Float(max(1, size.width)) / Float(max(1, size.height)), fov: fov) * turn
        guard drawing else { return projection }
        view.lighting = SceneLighting3D(scene.authoredNodes, contactTarget: contactShadows ? target : nil)
        view.shadow = view.shadows.active(view.lighting, linear: view.linear)
            ? SceneShadows3D.fit(direction: view.lighting.direction, viewProj: projection, distance: distance, ortho: camera.ortho, fogFar: view.fog?.far)
            : nil
        view.eye = position
        looked = (position, target)
        view.right = F3(turn.columns.0.x, turn.columns.1.x, turn.columns.2.x)
        view.up = F3(turn.columns.0.y, turn.columns.1.y, turn.columns.2.y)
        scene.viewPlanes = M3D.frustumPlanes(projection)
        return projection
    }

    public func release() {
        releaseTextures()
        raster.release()
        view.lighting = SceneLighting3D([])
        asciiPass = nil
        needsDraw = true
    }

    public var bufferBytes: Int { raster.bytes + (asciiPass?.bytes ?? 0) }

    private static func arguments(_ id: String, _ point: F3) -> [Value] {
        [.string(id), Scene3DModel.rounded(point.x), Scene3DModel.rounded(point.y), Scene3DModel.rounded(point.z)]
    }

    public func tapArguments(at point: CGPoint) -> [Value]? {
        guard let (origin, direction) = SceneCamera3D.ray(through: point, in: size, viewProj: view.viewProj) else { return nil }
        if let hit = scene.pick(origin: origin, direction: direction) { return Self.arguments(hit.id, hit.point) }
        guard abs(direction.y) > 1e-5, -origin.y / direction.y > 0 else { return nil }
        let ground = origin - direction * (origin.y / direction.y)
        return Self.arguments("", F3(ground.x, 0, ground.z))
    }

    public static let nothingHovered = arguments("", .zero)

    public func hoverArguments(at point: CGPoint) -> [Value] {
        guard let (origin, direction) = SceneCamera3D.ray(through: point, in: size, viewProj: view.viewProj),
              let hit = scene.pick(origin: origin, direction: direction, hovering: true), !hit.id.isEmpty else { return Self.nothingHovered }
        return Self.arguments(hit.id, hit.point)
    }
}
