import Foundation
import LoomCore

final class ShaderInstances {
    private var stamp: UInt32?
    private var targets: [LoomShaderInstanceSpec] = []
    private var glyphs: LoomGlyphAtlasSpec?
    private var names = Set<String>()
    private var previous: Double?
    private let motion = LoomInstanceMotion()

    private func update(_ e: Element, _ fields: LoomRecord, _ painter: Painter) {
        let now = painter.time
        if let previous, motion.isMoving { motion.step(max(0, now - previous)) }
        previous = now
        let reduced = painter.reducesMotion
        guard stamp != e.styleStamp || reduced && motion.isMoving else { return }
        stamp = e.styleStamp
        let limit = painter.trusted ? LoomShaderCode.maxAppInstances : LoomShaderCode.maxInstances
        let items = LoomShaderInstanceSpec.list(fields["instances"] ?? .null, limit: limit) ?? []
        glyphs = nil
        names.removeAll()
        if painter.trusted, fields["value"]?.asString == "atlas", case let .record(input)? = fields["textures"]?.asList?.first,
           let spec = LoomGlyphAtlasSpec(input), !spec.outline {
            glyphs = spec
            names = Set(spec.glyphs)
        }
        guard items != targets || reduced && motion.isMoving else { return }
        let style = e.style
        let curve = reduced || style.animation <= 0 ? nil : style.animationCurve ?? LoomCurve(kind: .timing("default"), duration: style.animation, delay: 0)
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
                guard opacity > 0, scale != 0, v.prefix(7).allSatisfy({ $0.isFinite }) else { continue }
                let x = Double(bounds.minX) + Double(v[0]), y = Double(bounds.minY) + Double(v[1])
                var canvas = clipped.moved(x, y, opacity: opacity)
                if let glyphs, let face {
                    guard v[2] == 0, v[3] == 0, v[5] == 0, scale > 0 else { continue }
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
                    if scale != 1 { canvas.t = Affine.scale(scale, scale).then(canvas.t) }
                    canvas.text(line, x: 0, y: -baseline, width: width, align: .start, tint: ink)
                } else {
                    let width = abs(Double(v[2]) * scale), height = abs(Double(v[3]) * scale)
                    guard width > 0, height > 0 else { continue }
                    if v[5] != 0 { canvas.t = Affine.rotation(Double(v[5]) * .pi / 180).then(canvas.t) }
                    canvas.fill(CGRect(x: -width / 2, y: -height / 2, width: width, height: height), ink)
                }
            }
        }
        return motion.isMoving
    }
}
