import Foundation
import LoomCore

extension Codegen {
    static let scene3DLabels: Set<String> = ["camera", "background", "fog", "fogColor", "shadows", "paused", "idleFps", "exposure", "gravity", "seed", "fields", "timeScale", "tickHz", "layers", "tickBudget", "ascii", "vignette", "tiltShift", "shadowStrength", "shadowAmbient", "contactShadows", "hoverPaused", "frost", "gust", "wetness", "mist", "cloudShadows", "linear", "ticks"]
    static let ascii3DLabels: Set<String> = ["cell", "ramp", "edges", "edgeGlyphs", "water", "grass", "stars", "palette", "hueShift", "fog", "fogColor", "background", "horizon", "shade", "exposure", "edgeThreshold", "glow", "vignette", "animate", "bold", "quiet", "outline", "focus", "groundDim", "aerial", "aerialRange", "crisp", "levels"]
    static let ascii3DStyles: Set<String> = ["standard", "water", "grass", "foliage", "glow", "plain", "hero"]
    static let follow3DLabels: Set<String> = ["case", "_0", "id", "offset", "smoothing", "size", "fov", "target", "position", "deadZone", "lookAhead", "lookAheadSmoothing", "bounds", "shake", "shakeDecay"]
    static let node3DModifiers: [String: String] = [
        "position": "position", "rotation": "rotation", "scale": "scale", "size": "size", "material": "material", "color": "color",
        "move": "move", "tag": "tag", "castShadow": "castShadow", "shadow": "castShadow", "receiveShadow": "receiveShadow", "spin": "spin", "visible": "visible",
        "speed": "speed", "time": "time", "events": "events", "navmesh": "navmesh", "part": "part", "hoverable": "hoverable",
    ]
    static let play3DLabels: Set<String> = ["clip", "loop", "blend", "speed", "time"]
    static let attach3DLabels: Set<String> = ["to", "joint"]
    static let ascii3DNodeLabels: [String: String] = ["exposure": "asciiExposure", "detail": "asciiDetail", "fill": "asciiFill", "edges": "asciiEdges", "tint": "asciiTint", "tintMix": "asciiTintMix"]
    static let mix3DLabels: Set<String> = ["clip", "weight", "joint", "sync", "loop", "additive"]
    static let footIK3DLabels: Set<String> = ["feet", "weight", "maxStep", "align", "events", "tilt", "dust"]
    static let lookAt3DLabels: Set<String> = ["target", "joints", "eyes", "weight", "limits", "smoothing"]
    static let springBones3DLabels: Set<String> = ["joints", "stiffness", "damping", "gravity", "wind"]
    static let locomotion3DLabels: Set<String> = ["walk", "run", "idle", "speeds", "lean", "face", "turn", "blend"]
    static let maxSpringChains3D = 8
    static let body3DLabels = Set(["type", "shape", "density", "friction", "restitution", "bullet", "sensor", "events", "linearDamping", "angularDamping", "gravityScale", "fixedRotation", "velocity", "spin", "collide", "minVolume", "step", "slope", "jump", "vehicle", "drive", "engine", "brake", "steer", "hertz", "damping", "travel", "grip", "layer", "collidesWith", "mass", "inertia"]).union(deformableLabels)
    static let body3DTypes = bodyTypes.subtracting(["fluid", "particles", "platformer"]).union(["character", "vehicle", "wheel", "custom"])
    static let body3DShapes: Set<String> = ["box", "sphere", "capsule", "hull"]
    static let joint3DLabels: Set<String> = ["to", "kind", "at", "anchor", "axis", "lower", "upper", "motor", "force", "hertz", "damping", "min", "max", "length", "collide", "breakImpulse", "ratio", "pulleyAnchor"]
    static let joint3DKinds: Set<String> = ["ball", "hinge", "fixed", "slider", "distance", "spring", "weld", "prismatic", "revolute", "wheel", "rope", "motor", "mouse", "gear", "pulley"]
    static let maxJoints3DPerNode = 16
    static let meshShapes: Set<String> = ["box", "sphere", "plane", "cylinder"]
    static let meshGeometryKeys: Set<String> = ["positions", "normals", "colors", "indices"]
    static let glyphAlphabets: Set<String> = ["stone", "foliage", "cloth", "metal", "soil", "wood", "skin"]
    static let glyphMaterialLabels: Set<String> = ["_0", "color", "alphabet", "alphabets", "scale", "fill", "grain", "ink", "weight", "inkFloor", "live", "cutout"]
    static let glyphVariantLabels: Set<String> = ["alphabet", "scale", "fill", "grain", "ink", "weight", "inkFloor", "live", "cutout"]
    static let liveGlyphLabels: Set<String> = ["rate", "motion", "wind", "light"]

    func liveGlyphs(_ e: ExprAST, _ subject: String, _ loc: Location) throws {
        guard case let .record(fields) = e else { return }
        for (key, value) in fields {
            guard Codegen.liveGlyphLabels.contains(key) else { throw error("\(subject)(live:) is true, false or [\"rate\": 0.15, \"motion\": 1, \"wind\": 1]", loc) }
            if case let .literal(v) = value, let d = v.asDouble, !(0...20).contains(d) { throw error("\(subject)(live: [\"\(key)\": …]) is 0…20 re-rolls a second", loc) }
        }
    }
    static let waterMaterialLabels: Set<String> = ["_0", "color", "alphabet", "scale", "ink", "ripples", "weight", "live"]
    static let glyphWeights: Set<String> = ["regular", "bold", "heavy"]
    static let glyphGrassLabels: Set<String> = ["area", "density", "glyphs", "colors", "height", "sway", "patches", "seed", "holes", "paths", "weight", "push", "pushRadius", "live"]
    static let particleLabels: Set<String> = ["count", "follow", "at", "area", "velocity", "gravity", "wind", "drag", "wander", "life", "cycle", "size", "stretch", "color", "glyphs", "spin", "collide", "bounce", "splash", "rings", "farFade", "lit", "seed"]

    func particles3D(_ args: [Arg], _ loc: Location) throws -> ExprAST {
        var fields: [(String, ExprAST)] = []
        for a in args {
            let loc = a.loc ?? loc
            guard case let .expr(e) = a.value, let label = a.label, Codegen.particleLabels.contains(label), !fields.contains(where: { $0.0 == label }) else {
                throw error("Particles3D takes \(Codegen.particleLabels.sorted().map { $0 + ":" }.joined(separator: ", "))", loc)
            }
            if case let .literal(v) = e {
                switch label {
                case "count": guard let d = v.asDouble, (0...20000).contains(d) else { throw error("Particles3D(count:) is 0…20000 (trust budgets cap the scene at 3000, 8000 or 20000)", loc) }
                case "follow": guard let f = v.asString, ["camera", "node"].contains(f) else { throw error("Particles3D(follow:) is \"camera\" or \"node\"", loc) }
                case "glyphs": try glyphString(v, "Particles3D(glyphs:)", loc)
                case "stretch": guard let d = v.asDouble, (0...1).contains(d) else { throw error("Particles3D(stretch:) is 0…1 seconds of motion", loc) }
                case "bounce", "rings", "farFade": guard let d = v.asDouble, (0...1).contains(d) else { throw error("Particles3D(\(label):) is 0…1", loc) }
                case "wind": guard let d = v.asDouble, (0...4).contains(d) else { throw error("Particles3D(wind:) is 0…4 (share of the scene wind)", loc) }
                case "drag": guard let d = v.asDouble, (0...20).contains(d) else { throw error("Particles3D(drag:) is 0…20", loc) }
                default: break
                }
            }
            if label == "splash" { try splashGlyphs(e, loc) }
            fields.append((label, e))
        }
        return .record(fields)
    }

    func splashGlyphs(_ e: ExprAST, _ loc: Location) throws {
        switch e {
        case let .literal(v) where v.asString != nil:
            try glyphString(v, "Particles3D(splash:)", loc)
        case let .record(fields):
            for (key, value) in fields where key == "glyphs" {
                if case let .literal(v) = value { try glyphString(v, "Particles3D(splash: [\"glyphs\": …])", loc) }
            }
        default:
            return
        }
    }

    func glyphString(_ v: Value, _ subject: String, _ loc: Location) throws {
        guard let s = v.asString else { throw error("\(subject) is a string of up to \(LoomGlyphScalars.maxPerString) glyphs: \(LoomGlyphScalars.summary)", loc) }
        if let problem = LoomGlyphScalars.rejection(s) {
            throw error("\(subject) is up to \(LoomGlyphScalars.maxPerString) glyphs, \(LoomGlyphScalars.summary): \(problem)", loc)
        }
    }

    static let emitterLabels: Set<String> = ["image", "frames", "fps", "rate", "life", "velocity", "direction", "across", "spread", "area", "from", "gravity", "fields", "size", "sizeCurve", "color", "variation", "colorCurve", "opacityCurve", "intensity", "angle", "stretch", "facing", "blend", "warmUp", "speed", "seed"]
    static let emitterRanges: [String: ClosedRange<Double>] = ["fps": 0...120, "rate": 0...10_000, "spread": 0...180, "stretch": 0...10, "warmUp": 0...30, "speed": 0...20]
    static let emitterChoices: [String: Set<String>] = ["blend": ["alpha", "additive"], "from": ["surface", "volume"]]
    static let emitterFieldLabels: Set<String> = ["kind", "at", "axis", "strength", "size"]

    func emitter3D(_ args: [Arg], _ loc: Location) throws -> ExprAST {
        var fields: [(String, ExprAST)] = []
        for a in args {
            let loc = a.loc ?? loc
            guard case var .expr(e) = a.value, let label = a.label, Codegen.emitterLabels.contains(label), !fields.contains(where: { $0.0 == label }) else {
                throw error("Emitter3D takes \(Codegen.emitterLabels.sorted().map { $0 + ":" }.joined(separator: ", "))", loc)
            }
            if let choices = Codegen.emitterChoices[label] {
                if case let .enumCase(name, _) = e { e = .literal(.string(name)) }
                if case let .literal(v) = e, !choices.contains(v.asString ?? "") {
                    throw error("Emitter3D(\(label):) is \(choices.sorted().map { "\"" + $0 + "\"" }.joined(separator: " or "))", loc)
                }
            }
            if let range = Codegen.emitterRanges[label], case let .literal(v) = e, !(v.asDouble.map(range.contains) ?? false) {
                throw error("Emitter3D(\(label):) is \(Int(range.lowerBound))…\(Int(range.upperBound))", loc)
            }
            if label == "direction", case let .literal(v) = e, v.asString != "random" { throw error("Emitter3D(direction:) is [x, y, z] or \"random\"", loc) }
            if label == "fields", case let .list(items) = e {
                guard items.count <= 4 else { throw error("Emitter3D takes at most 4 fields, got \(items.count)", loc) }
                for case let .record(field) in items {
                    for (key, value) in field {
                        guard Codegen.emitterFieldLabels.contains(key) else { throw error("Emitter3D fields take \(Codegen.emitterFieldLabels.sorted().joined(separator: ", "))", loc) }
                        if key == "kind", case let .literal(v) = value, !["radial", "vortex"].contains(v.asString ?? "") { throw error("Emitter3D field kind is \"radial\" or \"vortex\"", loc) }
                    }
                }
            }
            if label.hasSuffix("Curve"), case let .list(keys) = e, keys.count > 16 { throw error("Emitter3D(\(label):) takes at most 16 [time, value] keys, got \(keys.count)", loc) }
            fields.append((label, e))
        }
        guard fields.contains(where: { $0.0 == "image" }) else { throw error("Emitter3D needs image: the name of a picture", loc) }
        return .record(fields)
    }

    static let glossLabels: Set<String> = ["case", "_0", "color", "texture", "emissive", "emission", "metalness", "roughness", "clearcoat", "coatRoughness", "fill"]
    static let glossMapLabels: Set<String> = ["asset", "wrap", "filter", "offset", "scale", "slide"]
    static let glossSlideLabels: Set<String> = ["by", "wait", "span", "every", "power", "back", "from"]

    mutating func glossMaterial3D(_ fields: [(String, ExprAST)], _ loc: Location) throws {
        for (label, value) in fields {
            guard Codegen.glossLabels.contains(label) else {
                throw error(".gloss takes a color, then \(Codegen.glossLabels.subtracting(["case", "_0"]).sorted().map { $0 + ":" }.joined(separator: ", "))", loc)
            }
            if label == "texture" || label == "emissive", case let .record(map) = value {
                for (key, _) in map where !Codegen.glossMapLabels.contains(key) {
                    throw error(".gloss(\(label):) is a picture name or a record of \(Codegen.glossMapLabels.sorted().joined(separator: ", "))", loc)
                }
                if case let .record(slide)? = map.first(where: { $0.0 == "slide" })?.1, let bad = slide.first(where: { !Codegen.glossSlideLabels.contains($0.0) }) {
                    throw error("\(bad.0): a slide in .gloss(\(label):) takes \(Codegen.glossSlideLabels.sorted().joined(separator: ", "))", loc)
                }
                noteTextureSources(.list([value]))
            }
            if ["metalness", "roughness", "clearcoat", "coatRoughness"].contains(label), case let .literal(v) = value, !(v.asDouble.map { (0...1).contains($0) } ?? false) {
                throw error(".gloss(\(label):) is 0…1", loc)
            }
        }
    }

    static let materialColorLabels: Set<String> = ["color", "texture", "tint"]
    static let maxMaterialColors = 32

    func materialColors3D(_ m: Modifier) throws -> ExprAST {
        let shape = ".materialColors takes one record of glTF material names (or \"prefix.*\" and \"*\") to a colour or [\"color\": c, \"texture\": false, \"tint\": true]"
        guard m.args.count == 1, m.args[0].label == nil, case let .expr(e) = m.args[0].value, m.views == nil else { throw error(shape, m.loc) }
        switch e {
        case let .record(entries):
            guard entries.count <= Codegen.maxMaterialColors else {
                throw error(".materialColors takes at most \(Codegen.maxMaterialColors) materials, got \(entries.count)", m.loc)
            }
            for (name, value) in entries {
                guard !name.isEmpty, name.count <= 200 else { throw error(".materialColors material names are 1…200 characters", m.loc) }
                switch value {
                case let .literal(v):
                    guard Codegen.hexColor(v) != nil || Codegen.hexColor8(v) else { throw error(".materialColors for \"\(name)\" is a colour \"#rrggbb\"", m.loc) }
                case let .record(fields):
                    for (key, field) in fields {
                        guard Codegen.materialColorLabels.contains(key) else { throw error(".materialColors for \"\(name)\" takes \(Codegen.materialColorLabels.sorted().joined(separator: ", "))", m.loc) }
                        if key == "color", case let .literal(v) = field, Codegen.hexColor(v) == nil && !Codegen.hexColor8(v) {
                            throw error(".materialColors for \"\(name)\" is a colour \"#rrggbb\"", m.loc)
                        }
                    }
                    guard fields.contains(where: { $0.0 == "color" }) else { throw error(".materialColors for \"\(name)\" needs color:", m.loc) }
                default:
                    continue
                }
            }
        case .literal(.null):
            break
        case .literal:
            throw error(shape, m.loc)
        default:
            break
        }
        return e
    }

    static func hexColor8(_ v: Value) -> Bool {
        guard case var .string(s) = v else { return false }
        if s.hasPrefix("#") { s.removeFirst() }
        return s.count == 8 && s.allSatisfy { $0.isASCII && $0.isHexDigit }
    }

    static let sway3DLabels: Set<String> = ["wind", "push", "radius", "stiffness", "damping", "amount", "kick"]

    static func printableGlyphs(_ s: String) -> Bool {
        LoomGlyphScalars.rejection(s) == nil
    }

    mutating func shaderMaterial3D(_ fields: [(String, ExprAST)], _ loc: Location) throws {
        var name: ExprAST?
        var positional: [ExprAST] = []
        for (label, value) in fields {
            switch label {
            case "case": break
            case "_0", "name": name = value
            case "args":
                guard case let .list(items) = value else { throw error(".shader(args:) takes a list", loc) }
                guard items.count <= 8 else { throw error(".shader takes at most 8 arguments", loc) }
                positional = items
            case "textures":
                if case let .list(items) = value, items.count > 2 { throw error(".shader takes at most two textures", loc) }
                noteTextureSources(value)
            default: throw error(".shader takes a shader name, then args: and textures:", loc)
            }
        }
        guard let name else { throw error(".shader needs a LOOM_MATERIAL shader name", loc) }
        if trust < .app {
            guard case let .literal(.string(n)) = name, isPortableShader(n) else {
                throw error(".shader materials below app trust name a Loom shader block of this document; custom Metal needs app trust, and this document is \(trust.name)", loc)
            }
        }
        guard case let .literal(.string(n)) = name, let shader = file.shaders.first(where: { $0.name == n }) else { return }
        let info = LoomShaderCode.analyze(name: n, source: shader.source, line: shader.loc.line)
        guard let info else { return }
        if info.kind != "material" { throw error(".shader materials need a LOOM_MATERIAL shader; \(n) is a \(info.kind) shader", loc) }
        try checkShaderArguments(n, positional, info, zeroMeansNoColor: true, loc: loc)
    }

    mutating func material3D(_ expr: ExprAST, _ loc: Location) throws -> ExprAST {
        if case let .record(fields) = expr, let kind = fields.first(where: { $0.0 == "case" }), case .literal(.string("shader")) = kind.1 {
            try shaderMaterial3D(fields, loc)
            return expr
        }
        if case let .record(fields) = expr, let kind = fields.first(where: { $0.0 == "case" }), case .literal(.string("gloss")) = kind.1 {
            try glossMaterial3D(fields, loc)
            return expr
        }
        guard case let .record(fields) = expr, let kind = fields.first(where: { $0.0 == "case" }), case let .literal(.string(name)) = kind.1, name == "glyphs" || name == "water" else { return expr }
        var out: [(String, ExprAST)] = []
        for (label, value) in fields {
            if label == "case" { out.append((label, value)); continue }
            guard (name == "water" ? Codegen.waterMaterialLabels : Codegen.glyphMaterialLabels).contains(label) else {
                throw error(name == "water" ? ".water takes a color, then alphabet:, scale:, ink: and ripples: [ids]" : ".glyphs takes a color, then alphabet:, scale:, fill:, ink: and grain:", loc)
            }
            var value = value
            if label == "alphabet" || label == "weight", case let .enumCase(name, _) = value { value = .literal(.string(name)) }
            if label == "live" { try liveGlyphs(value, ".glyphs", loc) }
            if label == "alphabets", case let .record(entries) = value {
                guard entries.count <= 32 else {
                    throw error(".glyphs(alphabets:) takes at most 32 materials, got \(entries.count): \(entries.map(\.0).joined(separator: ", "))", loc)
                }
                for (material, entry) in entries {
                    if case let .literal(v) = entry, let a = v.asString {
                        guard Codegen.glyphAlphabets.contains(a) || Codegen.printableGlyphs(a) else {
                            throw error(".glyphs(alphabets:) for \"\(material)\" is an alphabet name or up to \(LoomGlyphScalars.maxPerString) glyphs, \(LoomGlyphScalars.summary): \(LoomGlyphScalars.rejection(a) ?? "")", loc)
                        }
                    } else if case let .record(fields) = entry {
                        for (key, field) in fields {
                            guard Codegen.glyphVariantLabels.contains(key) else {
                                throw error(".glyphs(alphabets:) for \"\(material)\" takes \(Codegen.glyphVariantLabels.sorted().joined(separator: ", "))", loc)
                            }
                            if key == "alphabet", case let .literal(v) = field, let a = v.asString, !Codegen.glyphAlphabets.contains(a) {
                                try glyphString(v, ".glyphs(alphabets:) for \"\(material)\"", loc)
                            }
                        }
                    }
                }
            }
            if case let .literal(v) = value {
                switch label {
                case "alphabet":
                    guard let a = v.asString, Codegen.glyphAlphabets.contains(a) || Codegen.printableGlyphs(a) else {
                        throw error(".\(name)(alphabet:) is \(Codegen.glyphAlphabets.sorted().map { "\"" + $0 + "\"" }.joined(separator: ", ")) or up to \(LoomGlyphScalars.maxPerString) glyphs, \(LoomGlyphScalars.summary) (spaces leave cells blank): \(v.asString.flatMap { LoomGlyphScalars.rejection($0) } ?? "a string")", loc)
                    }
                case "scale": guard let d = v.asDouble, (0.05...20).contains(d) else { throw error(".\(name)(scale:) is 0.05…20", loc) }
                case "fill": guard let d = v.asDouble, (0...1).contains(d) else { throw error(".glyphs(fill:) is 0…1", loc) }
                case "grain": guard let d = v.asDouble, (0...1).contains(d) else { throw error(".glyphs(grain:) is 0…1", loc) }
                case "ink": guard let d = v.asDouble, (0.5...4).contains(d) else { throw error(".\(name)(ink:) is 0.5…4", loc) }
                case "inkFloor", "cutout": guard let d = v.asDouble, (0...1).contains(d) else { throw error(".\(name)(\(label):) is 0…1", loc) }
                case "weight": guard let w = v.asString, Codegen.glyphWeights.contains(w) else { throw error(".\(name)(weight:) is \"regular\", \"bold\" or \"heavy\"", loc) }
                default: break
                }
            }
            out.append((label, value))
        }
        return .record(out)
    }

    func glyphGrass(_ args: [Arg], _ loc: Location) throws -> ExprAST {
        var fields: [(String, ExprAST)] = []
        for a in args {
            let loc = a.loc ?? loc
            guard case let .expr(e) = a.value, let label = a.label, Codegen.glyphGrassLabels.contains(label), !fields.contains(where: { $0.0 == label }) else {
                throw error("GlyphGrass takes \(Codegen.glyphGrassLabels.sorted().map { $0 + ":" }.joined(separator: ", "))", loc)
            }
            if case let .literal(v) = e {
                switch label {
                case "density": guard let d = v.asDouble, (0...400).contains(d) else { throw error("GlyphGrass(density:) is 0…400 cards per square unit", loc) }
                case "height": guard let d = v.asDouble, (0.02...10).contains(d) else { throw error("GlyphGrass(height:) is 0.02…10", loc) }
                case "sway": guard let d = v.asDouble, (0...4).contains(d) else { throw error("GlyphGrass(sway:) is 0…4", loc) }
                case "patches": guard let d = v.asDouble, (0...0.95).contains(d) else { throw error("GlyphGrass(patches:) is 0…0.95", loc) }
                case "glyphs": try glyphString(v, "GlyphGrass(glyphs:)", loc)
                case "weight": guard let w = v.asString, Codegen.glyphWeights.contains(w) else { throw error("GlyphGrass(weight:) is \"regular\", \"bold\" or \"heavy\"", loc) }
                default: break
                }
            }
            if label == "live" { try liveGlyphs(e, "GlyphGrass", loc) }
            fields.append((label, e))
        }
        return .record(fields)
    }
    static let lightKinds: Set<String> = ["directional", "ambient", "point"]
    static let panelModes: Set<String> = ["layers", "texture"]
    static let panelDepths: Set<String> = ["auto", "front", "back"]
    static let lightLabels: Set<String> = ["color", "intensity", "direction", "shadow", "range"]
    static let maxVoxelSide = 64
    static let maxVoxelColors = 60

    static func isScene3D(_ args: [Arg]) -> Bool {
        args.contains { $0.label.map { scene3DLabels.contains($0) } ?? false }
    }

    mutating func scene3DProps(_ args: [Arg], scope: Scope, loc: Location) throws -> Prop {
        var fields: [(String, ExprAST)] = []
        for a in args {
            let loc = a.loc ?? loc
            guard case let .expr(e) = a.value, let label = a.label else { throw error("Scene3D(camera:) takes labelled values (\(Codegen.scene3DLabels.sorted().joined(separator: ", ")))", loc) }
            guard Codegen.scene3DLabels.contains(label) else { throw error("unknown Scene3D argument \(label) (\(Codegen.scene3DLabels.sorted().joined(separator: ", ")))", loc) }
            if label == "camera", case let .record(r) = e, let c = r.first(where: { $0.0 == "case" }), case let .literal(.string(kind)) = c.1, !["perspective", "ortho", "follow"].contains(kind) {
                throw error("camera is .perspective(fov:), .ortho(size:) or .follow(\"id\", offset:, smoothing:)", loc)
            }
            if label == "camera", case let .record(r) = e, r.contains(where: { if $0.0 == "case", case .literal(.string("follow")) = $0.1 { return true } else { return false } }) {
                for (k, _) in r where !Codegen.follow3DLabels.contains(k) {
                    throw error("unknown follow camera argument \(k) (\(Codegen.follow3DLabels.filter { !$0.hasPrefix("_") && $0 != "case" }.sorted().joined(separator: ", ")))", loc)
                }
            }
            if label == "camera", case let .enumCase(kind, _) = e, !["perspective", "ortho"].contains(kind) {
                throw error("camera is .perspective(fov:), .ortho(size:) or .follow(\"id\", offset:, smoothing:)", loc)
            }
            if label == "camera" { reportUnknownCameraOptions(e, loc: loc, scope: scope) }
            if label == "fields" { try validateFields(e, loc) }
            if label == "tiltShift" { try validateTiltShift(e, loc) }
            fields.append((label, e))
        }
        return Prop(.scene3d, try propValue(.record(fields), scope))
    }

    func validateTiltShift(_ e: ExprAST, _ loc: Location) throws {
        let shape = "tiltShift is [focus, band, blur]: the focus line as a share of the height from the top (0…1), the half-height of the sharp band (0…0.5) and the blur radius at the top and bottom edges in points (0…24)"
        switch e {
        case let .list(items):
            guard items.count == 3 else { throw error(shape, loc) }
            for (item, range) in zip(items, [0.0...1.0, 0.0...0.5, 0.0...24.0]) {
                if case let .literal(v) = item, !(v.asDouble.map { range.contains($0) } ?? false) { throw error(shape, loc) }
            }
        case .literal(.null):
            return
        case .literal:
            throw error(shape, loc)
        default:
            return
        }
    }

    func ascii3D(_ m: Modifier) throws -> ExprAST {
        var fields: [(String, ExprAST)] = []
        for (i, a) in m.args.enumerated() {
            guard case let .expr(e) = a.value else { throw error(".ascii takes values", m.loc) }
            guard let label = a.label else {
                guard i == 0 else { throw error(".ascii takes an optional on/off value first, then labelled options (\(Codegen.ascii3DLabels.sorted().joined(separator: ", ")))", m.loc) }
                fields.append(("enabled", e))
                continue
            }
            guard Codegen.ascii3DLabels.contains(label), !fields.contains(where: { $0.0 == label }) else {
                throw error("unknown .ascii argument \(label) (\(Codegen.ascii3DLabels.sorted().joined(separator: ", ")))", m.loc)
            }
            switch (label, e) {
            case ("cell", .list(let items)):
                guard items.count == 2 else { throw error(".ascii(cell:) is [width, height] in points", m.loc) }
                for (item, range) in zip(items, [4.0...32.0, 6.0...48.0]) {
                    if case let .literal(v) = item, let n = v.asDouble, !range.contains(n) { throw error(".ascii(cell:) sides are 4…32 wide and 6…48 tall points", m.loc) }
                }
            case ("ramp", .literal(.string(let ramp))), ("water", .literal(.string(let ramp))), ("grass", .literal(.string(let ramp))):
                guard !ramp.isEmpty, ramp.count <= (label == "ramp" ? 24 : 8) else { throw error(".ascii(\(label):) is 1…\(label == "ramp" ? 24 : 8) glyphs from darkest to brightest", m.loc) }
            case ("edgeGlyphs", .literal(.string(let glyphs))):
                guard glyphs.count == 4 else { throw error(".ascii(edgeGlyphs:) is 4 glyphs: vertical, rising, horizontal, falling (\"|/-\\\\\")", m.loc) }
            case ("palette", .list(let colors)):
                guard colors.count <= 16 else { throw error(".ascii(palette:) takes at most 16 colours", m.loc) }
            case ("fog", .list(let items)):
                guard items.count == 2 else { throw error(".ascii(fog:) is [near, far] in world units", m.loc) }
            case ("aerialRange", .list(let items)):
                guard items.count == 2 else { throw error(".ascii(aerialRange:) is [near, far] in world units", m.loc) }
            default:
                break
            }
            fields.append((label, e))
        }
        return .record(fields)
    }

    private static func setField(_ key: String, _ value: ExprAST, in fields: inout [(String, ExprAST)]) {
        if let i = fields.firstIndex(where: { $0.0 == key }) { fields[i].1 = value } else { fields.append((key, value)) }
    }

    private func validatedEnumCase(_ expr: ExprAST, allowed: Set<String>, subject: String, loc: Location) throws -> String {
        guard case let .enumCase(choice, _) = expr, allowed.contains(choice) else {
            throw error("\(subject) is one of \(allowed.sorted().map { "." + $0 }.joined(separator: ", "))", loc)
        }
        return choice
    }

    private func parse3DModifierFields(
        _ m: Modifier,
        name: String,
        allowed: Set<String>,
        positional: [String],
        rejectDuplicates: Bool = false,
        transform: (String, ExprAST) throws -> ExprAST = { _, expr in expr }
    ) throws -> [(String, ExprAST)] {
        var fields: [(String, ExprAST)] = []
        for (i, a) in m.args.enumerated() {
            guard case let .expr(e) = a.value else { throw error("\(name) takes values, not actions", a.loc ?? m.loc) }
            let label = a.label ?? (i < positional.count ? positional[i] : "")
            guard allowed.contains(label), !rejectDuplicates || !fields.contains(where: { $0.0 == label }) else {
                throw error("unknown \(name) argument \(label.isEmpty ? "#\(i + 1)" : label) (\(allowed.sorted().joined(separator: ", ")))", a.loc ?? m.loc)
            }
            fields.append((label, try transform(label, e)))
        }
        return fields
    }

    mutating func node3D(_ name: String, _ args: [Arg], _ children: [ViewAST]?, _ trailing: [StmtAST]?, _ modifiers: [Modifier], _ scope: Scope, _ loc: Location) throws -> [Int32]? {
        var fields: [(String, ExprAST)] = []
        switch name {
        case "Mesh":
            Self.setField("kind", .literal(.string("mesh")), in: &fields)
            for (i, a) in args.enumerated() {
                let loc = a.loc ?? loc
                guard case let .expr(e) = a.value else { throw error("Mesh takes values", loc) }
                if a.label == nil && i == 0 {
                    let shape = try validatedEnumCase(e, allowed: Codegen.meshShapes, subject: "Mesh shape", loc: loc)
                    Self.setField("shape", .literal(.string(shape)), in: &fields)
                } else if let label = a.label, ["size", "color", "material"].contains(label) {
                    Self.setField(label, label == "material" ? try material3D(e, loc) : e, in: &fields)
                } else if a.label == "geometry" {
                    if case let .record(geometry) = e, let key = geometry.map(\.0).first(where: { !Codegen.meshGeometryKeys.contains($0) }) {
                        throw error("Mesh(geometry:) takes \(Codegen.meshGeometryKeys.sorted().joined(separator: ", ")), not \(key)", loc)
                    }
                    Self.setField("geometry", e, in: &fields)
                } else {
                    throw error("Mesh takes a shape, then size:, color:, material: and geometry:", loc)
                }
            }
            if !fields.contains(where: { $0.0 == "shape" }) { Self.setField("shape", .literal(.string("box")), in: &fields) }
        case "Light":
            Self.setField("kind", .literal(.string("light")), in: &fields)
            for (i, a) in args.enumerated() {
                let loc = a.loc ?? loc
                guard case let .expr(e) = a.value else { throw error("Light takes values", loc) }
                if a.label == nil && i == 0 {
                    let kind = try validatedEnumCase(e, allowed: Codegen.lightKinds, subject: "Light", loc: loc)
                    Self.setField("light", .literal(.string(kind)), in: &fields)
                } else if let label = a.label, Codegen.lightLabels.contains(label) {
                    Self.setField(label, e, in: &fields)
                } else {
                    throw error("Light takes a kind, then \(Codegen.lightLabels.sorted().map { $0 + ":" }.joined(separator: ", "))", loc)
                }
            }
            if !fields.contains(where: { $0.0 == "light" }) { Self.setField("light", .literal(.string("directional")), in: &fields) }
        case "Terrain":
            Self.setField("kind", .literal(.string("terrain")), in: &fields)
            Self.setField("terrain", try terrainArguments(args, scope, loc), in: &fields)
        case "Voxels":
            Self.setField("kind", .literal(.string("voxels")), in: &fields)
            if args.count == 1, args[0].label == nil, case let .expr(e) = args[0].value {
                guard case let .literal(.string(model)) = e else { throw error("Voxels(\"name\") names a top-level voxels declaration", loc) }
                Self.setField("model", .literal(try namedVoxelModel(model, loc)), in: &fields)
            } else {
                Self.setField("model", .literal(try voxelModel(args, scope, loc)), in: &fields)
            }
        case "Model":
            Self.setField("kind", .literal(.string("model")), in: &fields)
            var hasAsset = false
            for (i, a) in args.enumerated() {
                let loc = a.loc ?? loc
                guard case let .expr(e) = a.value else { throw error("Model takes values", loc) }
                if (a.label == nil && i == 0) || a.label == "asset" {
                    Self.setField("asset", e, in: &fields)
                    hasAsset = true
                } else if let label = a.label, ["color", "material"].contains(label) {
                    Self.setField(label, label == "material" ? try material3D(e, loc) : e, in: &fields)
                } else {
                    throw error("Model takes an asset name, then optional color: and material:", loc)
                }
            }
            guard hasAsset else { throw error("Model(\"asset.usdz\") needs an asset name", loc) }
        case "Particles3D":
            Self.setField("kind", .literal(.string("particles")), in: &fields)
            Self.setField("particles", try particles3D(args, loc), in: &fields)
        case "Emitter3D":
            Self.setField("kind", .literal(.string("emitter")), in: &fields)
            Self.setField("emitter", try emitter3D(args, loc), in: &fields)
        case "GlyphGrass":
            Self.setField("kind", .literal(.string("grass")), in: &fields)
            Self.setField("grass", try glyphGrass(args, loc), in: &fields)
        case "NavGrid":
            return try navGridNode(args, children, trailing, modifiers, scope, loc)
        case "Group":
            Self.setField("kind", .literal(.string("group")), in: &fields)
            guard args.isEmpty else { throw error("Group takes no arguments inside Scene3D", loc) }
        case "Panel3D":
            Self.setField("kind", .literal(.string("panel")), in: &fields)
            var panel: [(String, ExprAST)] = [("mode", .literal(.string("layers")))]
            for (i, a) in args.enumerated() {
                let loc = a.loc ?? loc
                guard case let .expr(e) = a.value else { throw error("Panel3D takes values", loc) }
                if a.label == nil && i == 0 {
                    guard case let .enumCase(mode, _) = e, Codegen.panelModes.contains(mode) else { throw error("Panel3D mode is .layers or .texture", loc) }
                    panel[0].1 = .literal(.string(mode))
                } else if a.label == "width" {
                    panel.append(("width", e))
                } else if a.label == "depth" {
                    guard case let .enumCase(d, _) = e, Codegen.panelDepths.contains(d) else { throw error("Panel3D depth: is .auto, .front or .back", loc) }
                    panel.append(("depth", .literal(.string(d))))
                } else if a.label == "bevel" {
                    panel.append(("bevel", e))
                } else if a.label == "shade" {
                    panel.append(("shade", e))
                } else {
                    throw error("Panel3D takes a mode (.layers or .texture), then width:, depth:, bevel: and shade:", loc)
                }
            }
            guard let children else { throw error("Panel3D { … } needs its views", loc) }
            panel3D = true
            return try panel3DNode(fields: fields, panel: panel, children, trailing, modifiers, scope, loc)
        default:
            guard in3D else { return nil }
            throw error("only Mesh, Light, Voxels, Terrain, Model, GlyphGrass, NavGrid, Particles3D, Emitter3D, Group, Panel3D, for, if and components go inside Scene3D(camera:); \(name) is not a 3D node", loc)
        }
        guard name == "Group" || name == "Model" || children == nil else { throw error("\(name) takes no children", loc) }
        let (rest, all) = try node3DModifiers(modifiers, fields, terrain: name == "Terrain")
        if name != "Model", all.contains(where: { $0.0 == "materialColors" }) { throw error(".materialColors colours the glTF materials of a Model, not a \(name)", loc) }
        var props: [Prop] = [Prop(.node3d, try propValue(.record(all), scope))]
        var childIdx: [Int32] = []
        if let c = children {
            let was = in3D
            in3D = true
            defer { in3D = was }
            childIdx = try views(c, scope)
        }
        for m in rest { try modifier(m, props: &props, scope: scope) }
        if let t = trailing { props.append(Prop(.onTap, .action(try action(t, scope)))) }
        return [add(Node(kind: (name == "Group" || name == "Model") ? .zstack : .rect, props: Codegen.dedupe(props), children: childIdx))]
    }

    static let panel3DModifiers: Set<String> = ["position", "rotation", "scale", "move", "spin", "tag", "visible", "castShadow", "receiveShadow", "material", "attach", "ascii", "hoverable"]

    mutating func node3DModifiers(_ modifiers: [Modifier], _ input: [(String, ExprAST)], only: Set<String>? = nil, terrain: Bool = false) throws -> ([Modifier], [(String, ExprAST)]) {
        var fields = input
        var rest: [Modifier] = []
        var joints: [ExprAST] = []
        var mixes: [ExprAST] = []
        var springs: [ExprAST] = []
        for m in modifiers {
            if only == nil, let rig = try rig3D(m) {
                if m.name == "springBones" {
                    springs.append(rig)
                    guard springs.count <= Codegen.maxSpringChains3D else {
                        throw error("at most \(Codegen.maxSpringChains3D) .springBones chains per model, got \(modifiers.filter { $0.name == "springBones" }.count)", m.loc)
                    }
                    Self.setField("springs", .list(springs), in: &fields)
                } else {
                    Self.setField(m.name, rig, in: &fields)
                }
                continue
            }
            if m.name == "materialColors", only == nil {
                Self.setField("materialColors", try materialColors3D(m), in: &fields)
                continue
            }
            if m.name == "meshes", only == nil {
                var record: [(String, ExprAST)] = []
                for a in m.args {
                    guard case let .expr(e) = a.value, let label = a.label, ["hide", "show"].contains(label), !record.contains(where: { $0.0 == label }) else {
                        throw error(".meshes takes hide: and show: lists of glTF mesh node names or \"prefix.*\"", m.loc)
                    }
                    record.append((label, e))
                }
                Self.setField("meshes", .record(record), in: &fields)
                continue
            }
            if m.name == "sway", only == nil {
                var record: [(String, ExprAST)] = []
                for a in m.args {
                    guard case let .expr(e) = a.value, let label = a.label, Codegen.sway3DLabels.contains(label), !record.contains(where: { $0.0 == label }) else {
                        throw error(".sway takes \(Codegen.sway3DLabels.sorted().map { $0 + ":" }.joined(separator: ", "))", m.loc)
                    }
                    if case let .literal(v) = e, let d = v.asDouble {
                        switch label {
                        case "radius" where !(0.05...20).contains(d): throw error(".sway(radius:) is 0.05…20", m.loc)
                        case "stiffness" where !(0.5...40).contains(d): throw error(".sway(stiffness:) is 0.5…40", m.loc)
                        case "damping" where !(0...2).contains(d): throw error(".sway(damping:) is 0…2", m.loc)
                        case "amount" where !(0...4).contains(d): throw error(".sway(amount:) is 0…4", m.loc)
                        default: break
                        }
                    }
                    record.append((label, e))
                }
                Self.setField("sway", .record(record), in: &fields)
                continue
            }
            if m.name == "mix", only == nil {
                mixes.append(try mix3D(m))
                guard mixes.count <= 4 else { throw error("at most 4 .mix layers per model", m.loc) }
                Self.setField("mix", .list(mixes), in: &fields)
                continue
            }
            if m.name == "body3d", only == nil {
                Self.setField("body", try body3D(m, terrain: terrain), in: &fields)
                continue
            }
            if m.name == "joint3d", only == nil {
                joints.append(try joint3D(m))
                guard joints.count <= Codegen.maxJoints3DPerNode else { throw error("at most \(Codegen.maxJoints3DPerNode) joints per node", m.loc) }
                Self.setField("joints", .list(joints), in: &fields)
                continue
            }
            if m.name == "play", only == nil {
                Self.setField("play", try play3D(m), in: &fields)
                continue
            }
            if m.name == "stop", only == nil {
                if m.args.isEmpty {
                    Self.setField("stop", .literal(.bool(true)), in: &fields)
                } else if m.args.count == 1, m.args[0].label == nil, case let .expr(e) = m.args[0].value {
                    Self.setField("stop", e, in: &fields)
                } else {
                    throw error(".stop takes no arguments or one boolean", m.loc)
                }
                continue
            }
            if m.name == "ascii", only?.contains("ascii") ?? true {
                var args = m.args
                while let last = args.last, let label = last.label, Codegen.ascii3DNodeLabels[label] != nil, case let .expr(value) = last.value {
                    if case let .literal(v) = value, let d = v.asDouble {
                        switch label {
                        case "exposure" where !(0.25...2).contains(d): throw error(".ascii(exposure:) on a 3D node is 0.25…2", m.loc)
                        case "detail" where ![1, 2, 3, 4].contains(d): throw error(".ascii(detail:) on a 3D node is 1, 2, 3 or 4 (cells split 2, 3 or 4 ways)", m.loc)
                        case "tintMix" where !(0...1).contains(d): throw error(".ascii(tintMix:) on a 3D node is 0…1", m.loc)
                        case "fill" where !(0...1).contains(d): throw error(".ascii(fill:) on a 3D node is 0…1", m.loc)
                        default: break
                        }
                    }
                    Self.setField(Codegen.ascii3DNodeLabels[label] ?? label, value, in: &fields)
                    args.removeLast()
                }
                if args.isEmpty && m.args.count > 0 { continue }
                guard args.count == 1, args[0].label == nil, case let .expr(e) = args[0].value else {
                    throw error(".ascii on a 3D node takes one style: \(Codegen.ascii3DStyles.sorted().map { "." + $0 }.joined(separator: ", ")), then an optional exposure:", m.loc)
                }
                if case let .enumCase(style, _) = e {
                    guard Codegen.ascii3DStyles.contains(style) else { throw error(".ascii on a 3D node takes one style: \(Codegen.ascii3DStyles.sorted().map { "." + $0 }.joined(separator: ", "))", m.loc) }
                    Self.setField("ascii", .literal(.string(style)), in: &fields)
                } else {
                    Self.setField("ascii", e, in: &fields)
                }
                continue
            }
            if m.name == "attach", only?.contains("attach") ?? true {
                Self.setField("attach", try attach3D(m), in: &fields)
                continue
            }
            guard let key = Codegen.node3DModifiers[m.name], only?.contains(m.name) ?? true else {
                guard m.views == nil else { throw error(".\(m.name) { } doesn't apply to 3D nodes", m.loc) }
                rest.append(m)
                continue
            }
            var values: [ExprAST] = []
            for a in m.args {
                guard case let .expr(e) = a.value else { throw error(".\(m.name) takes values", m.loc) }
                if key == "move", a.label == "wrap" { Self.setField("wrap", e, in: &fields); continue }
                guard a.label == nil else { throw error(".\(m.name) takes unlabelled values\(key == "move" ? " and wrap:" : "")", m.loc) }
                values.append(e)
            }
            switch values.count {
            case 0: Self.setField(key, .literal(.bool(true)), in: &fields)
            case 1: Self.setField(key, key == "material" ? try material3D(values[0], m.loc) : values[0], in: &fields)
            default: Self.setField(key, .list(values), in: &fields)
            }
        }
        return (rest, fields)
    }

    mutating func panel3DNode(fields: [(String, ExprAST)], panel: [(String, ExprAST)], _ children: [ViewAST], _ trailing: [StmtAST]?, _ modifiers: [Modifier], _ scope: Scope, _ loc: Location) throws -> [Int32] {
        let (rest, all) = try node3DModifiers(modifiers, fields, only: Codegen.panel3DModifiers)
        var props: [Prop] = [Prop(.node3d, try propValue(.record(all), scope)), Prop(.panel3d, try propValue(.record(panel), scope))]
        let was = in3D
        in3D = false
        defer { in3D = was }
        let childIdx = try views(children, scope)
        for m in rest { try modifier(m, props: &props, scope: scope) }
        if let t = trailing { props.append(Prop(.onTap, .action(try action(t, scope)))) }
        return [add(Node(kind: .zstack, props: Codegen.dedupe(props), children: childIdx))]
    }

    mutating func body3D(_ m: Modifier, terrain: Bool) throws -> ExprAST {
        var terrainNonStatic = false
        var fields = try parse3DModifierFields(m, name: "body3d", allowed: Codegen.body3DLabels, positional: ["type"]) { label, expr in
            guard ["type", "shape", "material"].contains(label) else { return expr }
            let allowed = label == "type" ? Codegen.body3DTypes : (label == "material" ? Codegen.physicsMaterials : Codegen.body3DShapes)
            let choice = try validatedEnumCase(expr, allowed: allowed, subject: "body3d \(label)", loc: m.loc)
            if terrain && label == "type" && choice != "static" { terrainNonStatic = true }
            return .literal(.string(terrain && label == "type" ? "static" : choice))
        }
        if terrainNonStatic { warnings.append(error("Terrain uses a static heightfield body", m.loc)) }
        if !fields.contains(where: { $0.0 == "type" }) { fields.append(("type", .literal(.string(terrain ? "static" : "dynamic")))) }
        return .record(fields)
    }

    func joint3D(_ m: Modifier) throws -> ExprAST {
        var fields = try parse3DModifierFields(m, name: "joint3d", allowed: Codegen.joint3DLabels, positional: ["to"]) { label, expr in
            guard label == "kind" else { return expr }
            return .literal(.string(try validatedEnumCase(expr, allowed: Codegen.joint3DKinds, subject: "joint3d kind", loc: m.loc)))
        }
        if !fields.contains(where: { $0.0 == "kind" }) { fields.append(("kind", .literal(.string("ball")))) }
        return .record(fields)
    }

    func play3D(_ m: Modifier) throws -> ExprAST {
        let fields = try parse3DModifierFields(m, name: ".play", allowed: Codegen.play3DLabels, positional: ["clip"])
        guard fields.contains(where: { $0.0 == "clip" }) else {
            throw error(".play(\"clip\", loop:, blend:) needs a clip name", m.loc)
        }
        return .record(fields)
    }

    func mix3D(_ m: Modifier) throws -> ExprAST {
        let fields = try parse3DModifierFields(m, name: ".mix", allowed: Codegen.mix3DLabels, positional: ["clip", "weight"], rejectDuplicates: true)
        guard fields.contains(where: { $0.0 == "clip" }) else {
            throw error(".mix(\"clip\", weight:) needs a clip name", m.loc)
        }
        return .record(fields)
    }

    func rig3D(_ m: Modifier) throws -> ExprAST? {
        let name: String, allowed: Set<String>, first: String
        switch m.name {
        case "footIK": (name, allowed, first) = (".footIK", Codegen.footIK3DLabels, "feet")
        case "lookAt": (name, allowed, first) = (".lookAt", Codegen.lookAt3DLabels, "target")
        case "springBones": (name, allowed, first) = (".springBones", Codegen.springBones3DLabels, "joints")
        case "locomotion": (name, allowed, first) = (".locomotion", Codegen.locomotion3DLabels, "walk")
        default: return nil
        }
        guard m.views == nil else { throw error("\(name) { } takes no views", m.loc) }
        let fields = try parse3DModifierFields(m, name: name, allowed: allowed, positional: [first], rejectDuplicates: true)
        guard fields.contains(where: { $0.0 == first }) else {
            switch m.name {
            case "footIK": throw error(".footIK([\"foot_L\", \"foot_R\"]) needs the foot joints", m.loc)
            case "lookAt": throw error(".lookAt(target: [x, y, z] or \"id\") needs a target", m.loc)
            case "springBones": throw error(".springBones([\"joint_1\", \"joint_2\", …]) needs a joint chain", m.loc)
            default: throw error(".locomotion(walk: \"clip\") needs a walk clip", m.loc)
            }
        }
        return .record(fields)
    }

    func attach3D(_ m: Modifier) throws -> ExprAST {
        let fields = try parse3DModifierFields(m, name: ".attach", allowed: Codegen.attach3DLabels, positional: ["joint"])
        guard fields.contains(where: { $0.0 == "joint" || $0.0 == "to" }) else {
            throw error(".attach(\"joint\"), .attach(to: \"id\") or .attach(to: \"id\", joint: \"name\") needs a joint or a node", m.loc)
        }
        return .record(fields)
    }

    mutating func namedVoxelModel(_ name: String, _ loc: Location) throws -> Value {
        if let v = voxelCache[name] { return v }
        guard let decl = file.voxels.first(where: { $0.name == name }) else { throw error("unknown voxels \(name)", loc) }
        let v = try voxelModel(decl.args, Scope(parent: nil), decl.loc)
        voxelCache[name] = v
        return v
    }

    static func hexColor(_ v: Value) -> Int? {
        if case let .int(i) = v, i >= 0, i <= 0xFFFFFF { return i }
        guard case var .string(s) = v else { return nil }
        if s.hasPrefix("#") { s.removeFirst() }
        if s.count == 3 { s = s.map { "\($0)\($0)" }.joined() }
        guard s.count == 6, s.allSatisfy({ $0.isASCII && $0.isHexDigit }), let n = Int(s, radix: 16) else { return nil }
        return n
    }

    mutating func voxelModel(_ args: [Arg], _ scope: Scope, _ loc: Location) throws -> Value {
        var palette: [(String, Int)] = []
        var size: [Int] = []
        var data = ""
        var scale = 1.0 / 16
        for a in args {
            let loc = a.loc ?? loc
            guard let label = a.label, case let .expr(e) = a.value else { throw error("voxels take palette:, size:, data: and scale:", loc) }
            guard let v = try constant(e, scope) else { throw error("voxels \(label): must be a constant", loc) }
            switch label {
            case "palette":
                guard case let .record(r) = v else { throw error("voxels palette: is a record [\"a\": \"#rrggbb\", …]", loc) }
                for k in r.keys {
                    guard k.count == 1, k != ".", !(k.first?.isWhitespace ?? true), let value = r[k] else { throw error("voxels palette keys are single characters (not \".\" or space)", loc) }
                    guard let c = Codegen.hexColor(value) else { throw error("voxels palette colour for \(k) is \"#rrggbb\"", loc) }
                    palette.append((k, c))
                }
                guard palette.count <= Codegen.maxVoxelColors else { throw error("at most \(Codegen.maxVoxelColors) voxel colours", loc) }
            case "size":
                guard case let .list(l) = v, l.count == 3 else { throw error("voxels size: is [x, y, z]", loc) }
                size = l.compactMap { $0.asInt }
                guard size.count == 3, size.allSatisfy({ $0 >= 1 && $0 <= Codegen.maxVoxelSide }) else { throw error("voxels size: is [x, y, z], each 1…\(Codegen.maxVoxelSide)", loc) }
            case "data":
                guard case let .string(s) = v else { throw error("voxels data: is a string", loc) }
                data = s
            case "scale":
                guard let d = v.asDouble, d.isFinite, d > 0, d <= 100 else { throw error("voxels scale: is a positive number", loc) }
                scale = d
            default:
                throw error("unknown voxels argument \(label) (data, palette, scale, size)", loc)
            }
        }
        guard size.count == 3 else { throw error("voxels need size: [x, y, z]", loc) }
        guard !palette.isEmpty else { throw error("voxels need a palette:", loc) }
        var index: [Character: Int] = [:]
        for (i, p) in palette.enumerated() { index[Character(p.0)] = i + 1 }
        let total = size[0] * size[1] * size[2]
        var cells: [UInt8] = []
        cells.reserveCapacity(total)
        for ch in data where !ch.isWhitespace {
            if ch == "." { cells.append(0); continue }
            guard let i = index[ch] else { throw error("voxels data uses \"\(ch)\", which is not in the palette", loc) }
            cells.append(UInt8(i))
        }
        guard cells.count == total else { throw error("voxels data has \(cells.count) cells, size [\(size[0]), \(size[1]), \(size[2])] needs \(total)", loc) }
        var grid = ""
        var i = 0
        while i < cells.count {
            var j = i + 1
            while j < cells.count && cells[j] == cells[i] { j += 1 }
            if j - i > 1 { grid += String(j - i) }
            grid.unicodeScalars.append(UnicodeScalar(65 + cells[i]))
            i = j
        }
        return .record(LoomRecord([
            "size": .list(size.map { .int($0) }),
            "palette": .list([.int(0)] + palette.map { .int($0.1) }),
            "grid": .string(grid),
            "scale": .double(scale),
        ]))
    }
}
