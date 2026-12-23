import Foundation
import LoomCore

final class ShaderInstances {
    private var link: ElementLink?
    private var turn = 0
    private var stamp: UInt32?
    private var trusted = false
    private var targets: [LoomShaderInstanceSpec] = []
    private var glyphs: LoomGlyphAtlasSpec?
    private var names = Set<String>()
    private var previous = 0.0
    private var springEnd = Double.infinity
    private let motion = LoomInstanceMotion()

    private func instances(_ fields: LoomRecord) -> [LoomShaderInstanceSpec] {
        glyphs = nil
        names.removeAll()
        if let passes = fields["passes"], passes != .null, passes.asList?.isEmpty != true { return [] }
        if fields["value"]?.asString == "atlas" {
            guard trusted, let textures = fields["textures"]?.asList, textures.count == 1, case let .record(input) = textures[0],
                  input["filter"] ?? "linear" == "linear", input["wrap"] ?? "clamp" == "clamp",
                  let spec = LoomGlyphAtlasSpec(input), !spec.outline else { return [] }
            glyphs = spec
            names = Set(spec.glyphs)
        } else if let textures = fields["textures"] {
            guard trusted, textures.asList?.isEmpty == true else { return [] }
        }
        let limit = trusted ? LoomShaderCode.maxAppInstances : LoomShaderCode.maxInstances
        return LoomShaderInstanceSpec.list(fields["instances"] ?? .null, limit: limit) ?? []
    }

    private func update(_ e: Element, _ fields: LoomRecord, _ painter: Painter) {
        let now = painter.animations.clock(e, at: painter.time + painter.animations.lag)
        let follows = link === e.link && (turn == painter.turn || turn &+ 1 == painter.turn)
        turn = painter.turn
        let changed = !follows || trusted != painter.trusted
        let reset = changed || painter.reducesMotion
        if !reset, motion.isMoving, now > previous {
            if now >= springEnd { motion.retarget(old: [], new: targets, curve: nil) }
            else { motion.step(now - previous) }
            previous = now
        }
        guard stamp != e.styleStamp || changed || reset && motion.isMoving else { return }
        link = e.link
        stamp = e.styleStamp
        trusted = painter.trusted
        let items = instances(fields)
        guard items != targets || reset && motion.isMoving else { return }
        var curve = reset ? nil : painter.animations.curves(e.style).dress
        previous = now
        springEnd = .infinity
        if let timing = curve, case .spring = timing.kind {
            previous += timing.delay
            springEnd = previous + timing.duration
            curve?.delay = 0
        }
        motion.retarget(old: targets, new: items, curve: curve)
        targets = items
    }

    func draw(_ e: Element, _ fields: LoomRecord, _ painter: Painter, _ c: Canvas, _ bounds: CGRect, _ radii: Radii) -> Bool {
        update(e, fields, painter)
        guard !targets.isEmpty, fields["value"]?.asString == "quad" || glyphs != nil else { return false }
        let arguments = ShaderArguments(fields["args"]?.asList ?? [], painter.palette, limit: painter.trusted ? 1e6 : Double(LoomShaderCode.maxUntrustedArgument))
        let ink = arguments.ink(0) ?? Ink(1, 1, 1)
        let face = glyphs.map { painter.palette.face($0.font) }
        var lines: [String: TextBlock] = [:]
        c.clipping(bounds, radii) { clipped in
            for (i, instance) in targets.enumerated() {
                let v = motion.shown[i]
                let scale = Double(v[4]), opacity = Double(max(0, min(1, v[6])))
                guard opacity > 0, scale != 0, v.prefix(7).allSatisfy({ abs($0) <= LoomShaderInstanceSpec.limit }) else { continue }
                let x = Double(bounds.minX) + Double(v[0]), y = Double(bounds.minY) + Double(v[1])
                var canvas = clipped.moved(x, y, opacity: opacity)
                if let glyphs, let face {
                    guard v[2] == 0, v[3] == 0, v[5] == 0, scale == 1 else { continue }
                    let name: String
                    if let glyph = instance.glyph {
                        guard names.contains(glyph) else { continue }
                        name = glyph
                    } else {
                        guard glyphs.glyphs.indices.contains(instance.cell) else { continue }
                        name = glyphs.glyphs[instance.cell]
                    }
                    let line = lines[name] ?? painter.type.line(name, face, ink)
                    lines[name] = line
                    guard let baseline = line.baselines.first, let width = line.widths.first else { continue }
                    canvas.text(line, x: 0, y: -baseline, width: width, align: .start, tint: ink)
                } else {
                    let width = abs(Double(v[2]) * scale), height = abs(Double(v[3]) * scale)
                    guard width > 0, height > 0, max(width, height) <= LoomRuntimeLimits.coordinate else { continue }
                    if v[5] != 0 { canvas.t = Affine.rotation(Double(v[5]) * .pi / 180).then(canvas.t) }
                    canvas.fill(CGRect(x: -width / 2, y: -height / 2, width: width, height: height), ink)
                }
            }
        }
        return motion.isMoving && !painter.animations.stands(e)
    }
}
