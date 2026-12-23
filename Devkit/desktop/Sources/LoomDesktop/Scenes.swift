#if os(Linux) || os(Windows)
import CLoomHost
import Foundation
import Loom2D
import Loom3D
import LoomCore

final class Scenes {
    private final class Shown {
        weak var element: Element?
        let driver: SceneDriver3D
        var turn = -1
        var image: UInt32?
        var rate = 0.0
        var cancelFrames: (() -> Void)?

        init(_ element: Element, _ driver: SceneDriver3D) {
            self.element = element
            self.driver = driver
        }

        func rest() {
            cancelFrames?()
            (cancelFrames, rate) = (nil, 0)
        }

        func release() {
            rest()
            if let image { loom_image_close(image) }
            image = nil
            driver.release()
        }

        deinit { release() }
    }

    static let frameRates = [60.0, 30, 20, 10]
    static let longestSide = 2048.0
    static let tapSlop: CGFloat = 4
    private static let shareOfTime = 0.5
    private static let terrainPatience = 20.0

    private unowned let screen: Screen
    private var shown: [Shown] = []
    var pendingLayout = false
    private var press: (scene: Shown, point: CGPoint)?
    private var isHeld = false
    private var pointer: CGPoint?
    private var hoveredID = ""
    private var heldKeys: Set<String> = []
    private let handlers: Set<String>
    private let handlesKeys: Bool
    private let animationEventParameters: Int

    init(_ screen: Screen) {
        self.screen = screen
        handlers = Set(screen.document.handlers.map(\.name))
        handlesKeys = handlers.contains("key")
        animationEventParameters = screen.document.handlers.first { $0.name == "animationEvent" }?.parameters ?? 1
    }

    var takesKeys: Bool { handlesKeys && images > 0 }
    var bufferBytes: Int { shown.reduce(0) { $0 + $1.driver.bufferBytes } }
    var images: Int { shown.count { $0.image != nil } }
    var isRunning: Bool { shown.contains { $0.cancelFrames != nil } }

    func picture(_ index: Int) -> (width: Int, height: Int, pixels: [UInt8])? {
        shown.indices.contains(index) ? (shown[index].driver.width, shown[index].driver.height, shown[index].driver.pixels) : nil
    }

    func install(in libraries: LoomLibraries) -> LoomLibraries {
        SceneDriver3D.installingPhysics(in: libraries, for: screen.document, scenes: { [weak self] in
            guard let self else { return [] }
            if self.pendingLayout { self.sync() }
            return self.shown.map(\.driver)
        }, redraw: { loom_host_redraw() })
    }

    private func driver() -> SceneDriver3D {
        SceneDriver3D(trust: screen.runtime.trust, models: screen.options?.models, handlers: handlers,
                      animationEventParameters: animationEventParameters) { [weak screen] name, args in
            _ = screen?.runtime.handle(name, args)
        }
    }

    func sync() {
        pendingLayout = false
        var found: [Element] = []
        screen.runtime.root.forEachDescendant { element in
            if found.count < SceneDriver3D.maxScenes, element.kind == .scene3D, element.style.scene3d != .null { found.append(element) }
        }
        if found.isEmpty, screen.runtime.root.kind == .scene3D { found = [screen.runtime.root] }
        if let primary = shown.first?.element, let i = found.firstIndex(where: { $0 === primary }), i > 0 {
            found.remove(at: i)
            found.insert(primary, at: 0)
        }
        shown = found.map { element in
            shown.first { $0.element === element } ?? Shown(element, driver())
        }
        let drivesClock = screen.physicsSimulation?.drivesDocumentClock != true
        for (index, element) in found.enumerated() {
            shown[index].driver.sync(element, primary: index == 0 && drivesClock)
        }
    }

    func paint(_ element: Element, _ canvas: Canvas, _ bounds: CGRect, _ radii: Radii, turn: Int, visible: Area) {
        guard let scene = shown.first(where: { $0.element === element }), canvas.t.area(bounds).touches(visible) else { return }
        scene.turn = turn
        let magnitude = canvas.t.magnitude * canvas.scale, width = Double(bounds.width) * magnitude, height = Double(bounds.height) * magnitude
        guard width >= 1, height >= 1, width.isFinite, height.isFinite else { return }
        let fit = min(1, Self.longestSide / max(width, height))
        if GlassHost.capturing { scene.driver.finishTerrain(within: Self.terrainPatience) }
        if scene.driver.draw(width: max(1, Int((width * fit).rounded())), height: max(1, Int((height * fit).rounded()))) {
            let image = scene.image ?? loom_image_create()
            scene.image = image
            let pixels = scene.driver.pixels
            _ = loom_image_show(image, UInt32(scene.driver.width), UInt32(scene.driver.height), pixels, pixels.count)
        }
        if let image = scene.image { _ = canvas.image(image, bounds, picture: bounds, radii, time: 0, tint: nil) }
    }

    func finish(turn: Int) {
        for scene in shown {
            guard scene.turn == turn else {
                scene.release()
                continue
            }
            guard scene.driver.wantsClock else {
                scene.rest()
                continue
            }
            let rate = Self.frameRate(drawMs: scene.driver.drawMs)
            guard rate != scene.rate else { continue }
            scene.rest()
            scene.rate = rate
            scene.cancelFrames = screen.loomFrames(maxFps: rate) { [weak scene] in scene?.driver.advance($0) }
        }
        updateHover()
    }

    static func frameRate(drawMs: Double) -> Double {
        let limit = shareOfTime * 1000 / max(drawMs, 0.001), slowest = frameRates[frameRates.count - 1]
        return frameRates.first { $0 <= limit } ?? slowest / (slowest / limit).rounded(.up)
    }

    private func target(at point: CGPoint) -> (scene: Shown, local: CGPoint)? {
        guard let (element, local) = screen.hit(point, { $0.kind == .scene3D || Screen.interactive($0) || $0.style.physics != .null }),
              let scene = shown.first(where: { $0.element === element }) else { return nil }
        return (scene, local)
    }

    func press(at point: CGPoint) -> Bool {
        isHeld = true
        press = handlers.contains("tap3d") ? target(at: point).map { ($0.scene, point) } : nil
        return press != nil
    }

    func drag(to point: CGPoint) {
        if let from = press?.point, hypot(point.x - from.x, point.y - from.y) > Self.tapSlop { press = nil }
    }

    func release(at point: CGPoint) {
        isHeld = false
        drag(to: point)
        guard let press else { return }
        self.press = nil
        guard let (scene, local) = target(at: press.point), scene === press.scene, let arguments = scene.driver.tapArguments(at: local) else { return }
        _ = screen.runtime.handle("tap3d", arguments)
    }

    func key(_ name: String, isRepeat: Bool) -> Bool {
        if isRepeat { return heldKeys.contains(name) }
        heldKeys.remove(name)
        guard screen.offers("key", [.string(name), .bool(true)]) else { return false }
        heldKeys.insert(name)
        return true
    }

    func cancelPress() { (press, isHeld) = (nil, false) }

    func hover(_ point: CGPoint?) {
        pointer = point
        updateHover()
    }

    private func updateHover() {
        guard handlers.contains("hover3d"), pointer != nil || !hoveredID.isEmpty, !isHeld else { return }
        let over = pointer.flatMap(target)
        if let over, over.scene.driver.hoverPaused { return }
        let arguments = over.map { $0.scene.driver.hoverArguments(at: $0.local) } ?? SceneDriver3D.nothingHovered
        guard let id = arguments.first?.asString, id != hoveredID else { return }
        hoveredID = id
        _ = screen.runtime.handle("hover3d", arguments)
    }
}
#endif
