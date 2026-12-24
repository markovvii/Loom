import CLoomHost
import Foundation
import LoomCore

struct BodyPlacement {
    let shift: CGPoint
    let turn: Affine

    init(shift: CGPoint, cos: Double, sin: Double) {
        self.shift = shift
        turn = Affine(a: cos, b: sin, c: -sin, d: cos)
    }

    func pose(_ look: Turn, _ frame: CGRect) -> Affine {
        var own = look
        (own.x, own.y, own.angle) = (0, 0, 0)
        let x = Double(frame.midX), y = Double(frame.midY)
        return own.pose(frame).then(.translation(-x, -y)).then(turn).then(.translation(x + Double(shift.x), y + Double(shift.y)))
    }
}

struct BodyChain {
    let points: [CGPoint]
    let width: Double
    let color: ColorRef?
}

protocol ElementBodies: AnyObject {
    func placement(of element: Element) -> BodyPlacement?
    func hides(_ element: Element) -> Bool
    func chains(in container: Element) -> [BodyChain]
    func camera(of container: Element) -> Affine?
}

extension Affine {
    func inside(_ container: Element, _ bodies: ElementBodies?) -> Affine {
        let shown = bodies?.camera(of: container).map(then) ?? self
        guard container.kind.isScroll else { return shown }
        return shown.then(.translation(-Double(container.scrollOffset.x), -Double(container.scrollOffset.y)))
    }
}

extension Painter {
    func viewed(_ e: Element, _ t: Affine) -> Affine { bodies?.camera(of: e)?.then(t) ?? t }

    func viewed(_ e: Element, _ canvas: Canvas) -> Canvas {
        guard let camera = bodies?.camera(of: e) else { return canvas }
        var inner = canvas
        inner.t = camera.then(canvas.t)
        return inner
    }

    func chains(in e: Element, _ canvas: Canvas) {
        guard let bodies, e.style.physics != .null else { return }
        for chain in bodies.chains(in: e) {
            let ink = palette.ink(chain.color ?? .token("secondaryText"), "secondary")
            guard let first = chain.points.first, ink.a * canvas.alpha > 0 else { continue }
            loom_path_begin()
            canvas.move(Double(first.x), Double(first.y))
            for point in chain.points.dropFirst() { canvas.line(Double(point.x), Double(point.y)) }
            loom_path_stroke(ink.faded(canvas.alpha).packed, Float(chain.width * canvas.t.magnitude), 1, 1)
        }
    }
}
