extension LoomShaderProgram {
    public func wgslSource() -> String {
        var emitter = LoomShaderWGSL(program: self)
        return emitter.module()
    }
}

struct LoomShaderWGSL {
    let program: LoomShaderProgram
    var out = ""
    var function: LoomShaderFunction?
    var functionIndex = 0
    var loopDepth = 0
    var temporaries = 0

    init(program: LoomShaderProgram) {
        self.program = program
    }

    var isEntry: Bool { functionIndex == program.functions.count - 1 }

    static func type(_ t: LoomShaderType) -> String {
        let base: String
        switch t.scalar {
        case .float: base = "f32"
        case .int: base = "i32"
        case .uint: base = "u32"
        case .bool: base = "bool"
        }
        let shape = t.columns > 1 ? "mat\(t.columns)x\(t.size)<\(base)>" : t.size > 1 ? "vec\(t.size)<\(base)>" : base
        return t.count > 0 ? "array<\(shape), \(t.count)>" : shape
    }

    static func float(_ v: Float) -> String {
        var s = "\(v)"
        if !s.contains(".") && !s.contains("e") { s += ".0" }
        return s + "f"
    }

    static let prelude2D = """
    diagnostic(off, derivative_uniformity);

    struct LoomUniforms {
        size: vec2<f32>,
        time: f32,
        scale: f32,
        args: array<vec4<f32>, 8>,
        contentScale: f32,
        sourceScale: f32,
        targetSize: vec2<f32>,
        origin: vec2<f32>,
        lodBias: vec2<f32>,
    }

    struct LoomInstance {
        uv: vec2<f32>,
        cellUV: vec2<f32>,
        opacity: f32,
        cell: f32,
        index: f32,
        args: vec4<f32>,
        cellRect: vec4<f32>,
        cellBox: vec4<f32>,
    }

    @group(0) @binding(0) var<uniform> u: LoomUniforms;
    @group(0) @binding(1) var loom_content: texture_2d<f32>;
    @group(0) @binding(2) var loom_first: texture_2d<f32>;
    @group(0) @binding(3) var loom_second: texture_2d<f32>;
    @group(0) @binding(4) var loom_source: texture_2d<f32>;
    @group(0) @binding(5) var loom_sampler0: sampler;
    @group(0) @binding(6) var loom_sampler1: sampler;
    @group(0) @binding(7) var loom_linear: sampler;

    var<private> loom_instance: LoomInstance;

    fn loom_pixel(t: texture_2d<f32>, p: vec2<f32>, scale: f32) -> vec4<f32> {
        let size = vec2<f32>(textureDimensions(t));
        let px = p * scale;
        let inside = px.x >= 0.0 && px.y >= 0.0 && px.x <= size.x && px.y <= size.y;
        return select(vec4<f32>(0.0), textureSampleLevel(t, loom_linear, px / max(size, vec2<f32>(1.0)), 0.0), inside);
    }

    struct LoomVertexOut {
        @builtin(position) position: vec4<f32>,
    }

    @vertex fn loom_vertex(@builtin(vertex_index) index: u32) -> LoomVertexOut {
        let corner = vec2<f32>(f32(index & 1u), f32(index >> 1u));
        let pixels = u.origin + corner * u.size * u.scale;
        let clip = pixels / max(u.targetSize, vec2<f32>(1.0)) * vec2<f32>(2.0, -2.0) + vec2<f32>(-1.0, 1.0);
        return LoomVertexOut(vec4<f32>(clip, 0.0, 1.0));
    }

    """

    static let preludeScene = """
    diagnostic(off, derivative_uniformity);

    struct LoomSceneUniforms {
        camera: vec4<f32>,
        light: vec4<f32>,
        viewport: vec2<f32>,
        time: f32,
        scale: f32,
        args: array<vec4<f32>, 8>,
    }

    struct LoomSurface {
        world: vec3<f32>,
        normal: vec3<f32>,
        color: vec4<f32>,
        view: vec3<f32>,
        screen: vec2<f32>,
        local: vec3<f32>,
        localNormal: vec3<f32>,
        localView: vec3<f32>,
        model: mat3x3<f32>,
    }

    @group(0) @binding(0) var<uniform> u: LoomSceneUniforms;
    @group(0) @binding(2) var loom_first: texture_2d<f32>;
    @group(0) @binding(3) var loom_second: texture_2d<f32>;
    @group(0) @binding(5) var loom_sampler0: sampler;
    @group(0) @binding(6) var loom_sampler1: sampler;

    var<private> loom_surface: LoomSurface;

    """

    mutating func module() -> String {
        out = program.kind == .material ? Self.preludeScene : Self.prelude2D
        for (i, t) in program.globals.enumerated() {
            let values = program.globalValues[i].map { expr($0) }.joined(separator: ", ")
            if t.isArray {
                out += "var<private> lg\(i): \(Self.type(t)) = \(Self.type(t))(\(values));\n"
            } else {
                out += "const lg\(i): \(Self.type(t)) = \(values);\n"
            }
        }
        for (i, f) in program.functions.enumerated() {
            function = f
            functionIndex = i
            if isEntry {
                entryHeader()
            } else {
                let params = (0 ..< f.parameters).map { "p\($0): \(Self.type(f.locals[$0]))" }
                out += "fn lf\(i)(\(params.joined(separator: ", "))) -> \(Self.type(f.returns)) {\n"
            }
            for slot in f.locals.indices {
                out += slot < f.parameters ? "    var v\(slot): \(Self.type(f.locals[slot])) = p\(slot);\n" : "    var v\(slot): \(Self.type(f.locals[slot]));\n"
            }
            block(f.body, indent: 1)
            out += "    " + ret("\(Self.type(f.returns))()") + "\n}\n"
        }
        if program.kind == .place { out += Self.placeVertex }
        return out
    }

    static let placeVertex = """

    struct LoomPlaced {
        @builtin(position) position: vec4<f32>,
        @location(0) uv: vec2<f32>,
        @location(1) cellUV: vec2<f32>,
        @location(2) @interpolate(flat) misc: vec4<f32>,
        @location(3) @interpolate(flat) args: vec4<f32>,
        @location(4) @interpolate(flat) cellRect: vec4<f32>,
        @location(5) @interpolate(flat) cellBox: vec4<f32>,
    }

    @vertex fn loom_place(@builtin(vertex_index) vid: u32, @builtin(instance_index) iid: u32) -> LoomPlaced {
        loom_instance = LoomInstance(vec2<f32>(0.0), vec2<f32>(0.0), 1.0, 0.0, f32(iid), vec4<f32>(0.0), vec4<f32>(0.0, 0.0, 1.0, 1.0), vec4<f32>(0.0));
        let p = loom_place_body();
        let corner = vec2<f32>(f32(vid & 1u), f32(vid >> 1u));
        let side = select(0.0, p[0].z, p[3].x > 0.0 && p[0].z > 0.0);
        let local = (corner - vec2<f32>(0.5)) * side;
        let c = cos(p[0].w);
        let s = sin(p[0].w);
        let q = p[0].xy + vec2<f32>(local.x * c - local.y * s, local.x * s + local.y * c);
        let pixels = u.origin + q * u.scale;
        let clip = pixels / max(u.targetSize, vec2<f32>(1.0)) * vec2<f32>(2.0, -2.0) + vec2<f32>(-1.0, 1.0);
        return LoomPlaced(vec4<f32>(clip, 0.0, 1.0), corner, corner, vec4<f32>(clamp(p[3].x, 0.0, 1.0), p[3].y, f32(iid), 0.0), p[1], vec4<f32>(0.0, 0.0, 1.0, 1.0), p[2]);
    }

    """

    mutating func entryHeader() {
        switch program.kind {
        case .material:
            out += "@fragment fn loom_fragment(@builtin(position) loom_frag: vec4<f32>, @location(0) world: vec3<f32>, @location(1) normal: vec3<f32>, @location(2) color: vec4<f32>, @location(3) local: vec3<f32>, @location(4) localNormal: vec3<f32>, @location(5) @interpolate(flat) localCamera: vec3<f32>, @location(6) @interpolate(flat) modelX: vec3<f32>, @location(7) @interpolate(flat) modelY: vec3<f32>, @location(8) @interpolate(flat) modelZ: vec3<f32>) -> @location(0) vec4<f32> {\n"
            out += "    loom_surface = LoomSurface(world, normalize(normal), color, normalize(u.camera.xyz - world), loom_frag.xy / max(u.viewport, vec2<f32>(1.0)), local, normalize(localNormal), normalize(localCamera - local), mat3x3<f32>(modelX, modelY, modelZ));\n"
        case .place:
            out += "fn loom_place_body() -> mat4x4<f32> {\n"
        case .instance:
            out += "@fragment fn loom_fragment(@builtin(position) loom_frag: vec4<f32>, @location(0) uv: vec2<f32>, @location(1) cellUV: vec2<f32>, @location(2) @interpolate(flat) misc: vec4<f32>, @location(3) @interpolate(flat) args: vec4<f32>, @location(4) @interpolate(flat) cellRect: vec4<f32>, @location(5) @interpolate(flat) cellBox: vec4<f32>) -> @location(0) vec4<f32> {\n"
            out += "    loom_instance = LoomInstance(uv, cellUV, misc.x, misc.y, misc.z, args, cellRect, cellBox);\n"
            out += "    let loom_position = (loom_frag.xy - u.origin) / u.scale;\n"
        default:
            out += "@fragment fn loom_fragment(@builtin(position) loom_frag: vec4<f32>) -> @location(0) vec4<f32> {\n"
            out += "    let loom_position = (loom_frag.xy - u.origin) / u.scale;\n"
            if program.kind == .color { out += "    let loom_color = loom_pixel(loom_content, loom_position, u.contentScale);\n" }
        }
    }

    func ret(_ value: String) -> String {
        isEntry && program.kind == .distortion ? "return loom_pixel(loom_content, \(value), u.contentScale);" : "return \(value);"
    }

    mutating func block(_ body: [LoomShaderStmt], indent: Int) {
        for s in body { stmt(s, indent: indent) }
    }

    func count(of t: LoomShaderType) -> Int { t.isArray ? t.count : t.isMatrix ? t.columns : t.size }

    mutating func stmt(_ s: LoomShaderStmt, indent: Int) {
        let pad = String(repeating: "    ", count: indent)
        switch s {
        case let .assign(slot, path, e):
            var target = "v\(slot)"
            var t = function!.locals[slot]
            var lanes: [Int]?
            for step in path {
                switch step {
                case let .swizzle(c):
                    if c.count == 1 { target += "." + LoomShaderMSL.swizzle(c) } else { lanes = c }
                case let .index(i):
                    target += "[\(index(i, count: count(of: t)))]"
                    t = t.element
                }
            }
            if let lanes {
                temporaries += 1
                let name = "lt\(temporaries)"
                out += "\(pad){\n\(pad)    let \(name) = \(expr(e));\n"
                for (j, c) in lanes.enumerated() {
                    out += "\(pad)    \(target).\(LoomShaderMSL.swizzle([c])) = \(name).\(LoomShaderMSL.swizzle([j]));\n"
                }
                out += "\(pad)}\n"
            } else {
                out += "\(pad)\(target) = \(expr(e));\n"
            }
        case let .branch(c, a, b):
            out += "\(pad)if (\(expr(c))) {\n"
            block(a, indent: indent + 1)
            if b.isEmpty {
                out += "\(pad)}\n"
            } else {
                out += "\(pad)} else {\n"
                block(b, indent: indent + 1)
                out += "\(pad)}\n"
            }
        case let .loop(slot, start, n, step, body):
            let k = "lk\(loopDepth)"
            out += "\(pad)for (var \(k): i32 = 0i; \(k) < \(n)i; \(k)++) {\n"
            out += "\(pad)    v\(slot) = \(Self.type(function!.locals[slot]))(\(start)i + \(k) * \(step)i);\n"
            loopDepth += 1
            block(body, indent: indent + 1)
            loopDepth -= 1
            out += "\(pad)}\n"
        case let .result(e):
            out += pad + ret(e.map { expr($0) } ?? "\(Self.type(function!.returns))()") + "\n"
        case .exit:
            out += "\(pad)break;\n"
        case .skip:
            out += "\(pad)continue;\n"
        }
    }

    func index(_ i: LoomShaderExpr, count: Int) -> String {
        switch i {
        case let .int(v) where v >= 0 && Int(v) < count: "\(v)"
        case let .uint(v) where Int(v) < count: "\(v)"
        default: "clamp(i32(\(expr(i))), 0i, \(count - 1)i)"
        }
    }

    func typeOf(_ e: LoomShaderExpr) -> LoomShaderType {
        (try? program.type(of: e, in: function, function: functionIndex)) ?? .float
    }

    func input(_ i: LoomShaderInput) -> String {
        switch i {
        case .position: "loom_position"
        case .color: "loom_color"
        case .size: "u.size"
        case .time: "u.time"
        case .scale: "u.scale"
        case .targetSize: "u.targetSize"
        case .instanceUV: "loom_instance.uv"
        case .instanceCellUV: "loom_instance.cellUV"
        case .instanceOpacity: "loom_instance.opacity"
        case .instanceCell: "loom_instance.cell"
        case .instanceIndex: "loom_instance.index"
        case .instanceArgs: "loom_instance.args"
        case .instanceCellRect: "loom_instance.cellRect"
        case .instanceCellBox: "loom_instance.cellBox"
        case .surfaceWorld: "loom_surface.world"
        case .surfaceNormal: "loom_surface.normal"
        case .surfaceColor: "loom_surface.color"
        case .surfaceView: "loom_surface.view"
        case .surfaceScreen: "loom_surface.screen"
        case .surfaceLocal: "loom_surface.local"
        case .surfaceLocalNormal: "loom_surface.localNormal"
        case .surfaceLocalView: "loom_surface.localView"
        case .surfaceModel: "loom_surface.model"
        case .camera: "u.camera"
        case .light: "u.light"
        case .viewport: "u.viewport"
        }
    }

    func expr(_ e: LoomShaderExpr) -> String {
        switch e {
        case let .float(v): return Self.float(v)
        case let .int(v): return v == Int32.min ? "i32(-2147483648)" : "\(v)i"
        case let .uint(v): return "\(v)u"
        case let .bool(v): return v ? "true" : "false"
        case let .local(slot): return "v\(slot)"
        case let .global(i): return "lg\(i)"
        case let .input(i): return input(i)
        case let .argument(i): return "u.args[\(index(i, count: 8))]"
        case let .unary(op, a):
            switch op {
            case .negate: return "(-\(expr(a)))"
            case .not: return "(!\(expr(a)))"
            case .bitNot: return "(~\(expr(a)))"
            }
        case let .binary(op, a, b):
            if op == .shiftLeft || op == .shiftRight {
                let t = typeOf(b)
                let amount = t.size > 1 ? "(vec\(t.size)<u32>(\(expr(b))) & vec\(t.size)<u32>(31u))" : "(u32(\(expr(b))) & 31u)"
                return "(\(expr(a)) \(LoomShaderMSL.binarySymbols[op]!) \(amount))"
            }
            return "(\(expr(a)) \(LoomShaderMSL.binarySymbols[op]!) \(expr(b)))"
        case let .select(c, a, b): return "select(\(expr(b)), \(expr(a)), \(expr(c)))"
        case let .call(f, args): return "lf\(f)(\(args.map { expr($0) }.joined(separator: ", ")))"
        case let .intrinsic(k, args): return intrinsic(k, args.map { expr($0) })
        case let .construct(t, args):
            if t.isMatrix, args.count == 1 {
                let s = expr(args[0])
                let values = (0 ..< t.columns).flatMap { c in (0 ..< t.size).map { r in r == c ? s : "0.0f" } }
                return "\(Self.type(t))(\(values.joined(separator: ", ")))"
            }
            return "\(Self.type(t))(\(args.map { expr($0) }.joined(separator: ", ")))"
        case let .convert(s, a): return "\(Self.type(typeOf(a).with(s)))(\(expr(a)))"
        case let .swizzle(a, c): return "\(expr(a)).\(LoomShaderMSL.swizzle(c))"
        case let .index(a, i): return "\(expr(a))[\(index(i, count: count(of: typeOf(a))))]"
        case let .sample(tex, uv, lod):
            switch tex {
            case .input0: return lod.map { "textureSampleLevel(loom_first, loom_sampler0, \(expr(uv)), \(expr($0)))" } ?? "textureSample(loom_first, loom_sampler0, \(expr(uv)))"
            case .input1: return lod.map { "textureSampleLevel(loom_second, loom_sampler1, \(expr(uv)), \(expr($0)))" } ?? "textureSample(loom_second, loom_sampler1, \(expr(uv)))"
            case .layer: return "loom_pixel(loom_content, \(expr(uv)), u.contentScale)"
            case .source: return "loom_pixel(loom_source, \(expr(uv)), u.sourceScale)"
            }
        }
    }

    func intrinsic(_ k: LoomShaderIntrinsic, _ a: [String]) -> String {
        switch k {
        case .rsqrt: return "inverseSqrt(\(a[0]))"
        case .round: return "(sign(\(a[0])) * floor(abs(\(a[0])) + 0.5f))"
        case .fmod: return "(\(a[0]) - \(a[1]) * trunc(\(a[0]) / \(a[1])))"
        case .mod: return "(\(a[0]) - \(a[1]) * floor(\(a[0]) / \(a[1])))"
        case .dfdx: return "dpdx(\(a[0]))"
        case .dfdy: return "dpdy(\(a[0]))"
        case .faceforward: return "faceForward(\(a.joined(separator: ", ")))"
        default: return "\(k.name)(\(a.joined(separator: ", ")))"
        }
    }
}
