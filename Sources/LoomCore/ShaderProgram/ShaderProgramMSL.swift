extension LoomShaderProgram {
    public func metalSource(name: String) -> String {
        var emitter = LoomShaderMSL(program: self, prefix: "ls_\(name)_")
        return emitter.module(name: name)
    }
}

struct LoomShaderMSL {
    let program: LoomShaderProgram
    let prefix: String
    var out = ""
    var function: LoomShaderFunction?
    var functionIndex = 0
    var loopDepth = 0

    init(program: LoomShaderProgram, prefix: String) {
        self.program = program
        self.prefix = prefix
    }

    var isEntry: Bool { functionIndex == program.functions.count - 1 }

    static func type(_ t: LoomShaderType) -> String {
        let base: String
        switch t.scalar {
        case .float: base = "float"
        case .int: base = "int"
        case .uint: base = "uint"
        case .bool: base = "bool"
        }
        if t.columns > 1 { return "\(base)\(t.columns)x\(t.size)" }
        return t.size > 1 ? "\(base)\(t.size)" : base
    }

    static func float(_ v: Float) -> String {
        var s = "\(v)"
        if !s.contains(".") && !s.contains("e") { s += ".0" }
        return s + "f"
    }

    var handles: String {
        switch program.kind {
        case .material: "constant LoomSceneUniforms &u, LoomShaderInputs inputs, LoomSurface surface"
        case .layer: "constant LoomUniforms &u, LoomShaderInputs inputs, LoomContent layer"
        case .instance: "constant LoomUniforms &u, LoomShaderInputs inputs, LoomInstance instance"
        case .place: "constant LoomUniforms &u, LoomInstance instance"
        default: "constant LoomUniforms &u, LoomShaderInputs inputs"
        }
    }

    var handleArguments: String {
        switch program.kind {
        case .material: "u, inputs, surface"
        case .layer: "u, inputs, layer"
        case .instance: "u, inputs, instance"
        case .place: "u, instance"
        default: "u, inputs"
        }
    }

    mutating func module(name: String) -> String {
        for (i, t) in program.globals.enumerated() {
            let values = program.globalValues[i].map { expr($0) }.joined(separator: ", ")
            if t.isArray {
                out += "constant \(Self.type(t.element)) \(prefix)g\(i)[\(t.count)] = {\(values)};\n"
            } else {
                out += "constant \(Self.type(t)) \(prefix)g\(i) = \(values);\n"
            }
        }
        for (i, f) in program.functions.enumerated() {
            function = f
            functionIndex = i
            if isEntry {
                out += "LOOM_\(program.kind.macro)(\(name)) {\n"
            } else {
                let params = (0 ..< f.parameters).map { "\(Self.type(f.locals[$0])) v\($0)" } + [handles]
                out += "static \(Self.type(f.returns)) \(prefix)f\(i)(\(params.joined(separator: ", "))) {\n"
            }
            for slot in f.parameters ..< f.locals.count {
                let t = f.locals[slot]
                if t.isArray {
                    out += "    \(Self.type(t.element)) v\(slot)[\(t.count)] = {};\n"
                } else {
                    out += "    \(Self.type(t)) v\(slot) = \(zero(t));\n"
                }
            }
            block(f.body, indent: 1)
            out += "    " + ret(zero(f.returns)) + "\n}\n"
        }
        return out
    }

    func zero(_ t: LoomShaderType) -> String {
        t == .bool ? "false" : "\(Self.type(t))(0)"
    }

    func ret(_ value: String) -> String {
        isEntry && program.kind != .distortion && program.kind != .place ? "return half4(\(value));" : "return \(value);"
    }

    mutating func block(_ body: [LoomShaderStmt], indent: Int) {
        for s in body { stmt(s, indent: indent) }
    }

    mutating func stmt(_ s: LoomShaderStmt, indent: Int) {
        let pad = String(repeating: "    ", count: indent)
        switch s {
        case let .assign(slot, path, e):
            var target = "v\(slot)"
            var t = function!.locals[slot]
            for step in path {
                switch step {
                case let .swizzle(c):
                    target += "." + Self.swizzle(c)
                case let .index(i):
                    target += "[\(index(i, count: t.isArray ? t.count : t.isMatrix ? t.columns : t.size))]"
                    t = t.element
                }
            }
            out += "\(pad)\(target) = \(expr(e));\n"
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
        case let .loop(slot, start, count, step, body):
            let k = "lk\(loopDepth)"
            out += "\(pad)for (int \(k) = 0; \(k) < \(count); \(k)++) {\n"
            let t = function!.locals[slot]
            out += "\(pad)    v\(slot) = \(Self.type(t))(\(start) + \(k) * \(step));\n"
            loopDepth += 1
            block(body, indent: indent + 1)
            loopDepth -= 1
            out += "\(pad)}\n"
        case let .result(e):
            out += pad + ret(e.map { expr($0) } ?? "0") + "\n"
        case .exit:
            out += "\(pad)break;\n"
        case .skip:
            out += "\(pad)continue;\n"
        }
    }

    static func swizzle(_ c: [Int]) -> String {
        String(c.map { Array("xyzw")[$0] })
    }

    func index(_ i: LoomShaderExpr, count: Int) -> String {
        switch i {
        case let .int(v) where v >= 0 && Int(v) < count: "\(v)"
        case let .uint(v) where Int(v) < count: "\(v)"
        default: "clamp(int(\(expr(i))), 0, \(count - 1))"
        }
    }

    func typeOf(_ e: LoomShaderExpr) -> LoomShaderType {
        (try? program.type(of: e, in: function, function: functionIndex)) ?? .float
    }

    func input(_ i: LoomShaderInput) -> String {
        switch i {
        case .position: "position"
        case .color: "float4(color)"
        case .size: "u.size"
        case .time: "u.time"
        case .scale: "u.scale"
        case .targetSize: "u.targetSize"
        case .instanceUV: "instance.uv"
        case .instanceCellUV: "instance.cellUV"
        case .instanceOpacity: "instance.opacity"
        case .instanceCell: "instance.cell"
        case .instanceIndex: "instance.index"
        case .instanceArgs: "instance.args"
        case .instanceCellRect: "instance.cellRect"
        case .instanceCellBox: "instance.cellBox"
        case .surfaceWorld: "surface.world"
        case .surfaceNormal: "surface.normal"
        case .surfaceColor: "surface.color"
        case .surfaceView: "surface.view"
        case .surfaceScreen: "surface.screen"
        case .surfaceLocal: "surface.local"
        case .surfaceLocalNormal: "surface.localNormal"
        case .surfaceLocalView: "surface.localView"
        case .surfaceModel: "surface.model"
        case .camera: "u.camera"
        case .light: "u.light"
        case .viewport: "u.viewport"
        }
    }

    static let binarySymbols: [LoomShaderBinary: String] = [
        .add: "+", .subtract: "-", .multiply: "*", .divide: "/", .remainder: "%", .less: "<", .lessEqual: "<=", .greater: ">", .greaterEqual: ">=",
        .equal: "==", .notEqual: "!=", .and: "&&", .or: "||", .bitAnd: "&", .bitOr: "|", .bitXor: "^", .shiftLeft: "<<", .shiftRight: ">>",
    ]

    func expr(_ e: LoomShaderExpr) -> String {
        switch e {
        case let .float(v): return Self.float(v)
        case let .int(v): return v == Int32.min ? "(-2147483647 - 1)" : "\(v)"
        case let .uint(v): return "\(v)u"
        case let .bool(v): return v ? "true" : "false"
        case let .local(slot): return "v\(slot)"
        case let .global(i): return "\(prefix)g\(i)"
        case let .input(i): return input(i)
        case let .argument(i): return "u.args[\(index(i, count: 8))]"
        case let .unary(op, a):
            switch op {
            case .negate: return "(-\(expr(a)))"
            case .not: return "(!\(expr(a)))"
            case .bitNot: return "(~\(expr(a)))"
            }
        case let .binary(op, a, b):
            let t = typeOf(b)
            if (op == .divide || op == .remainder), t.isInteger {
                let one = "\(Self.type(t))(1)", z = "\(Self.type(t))(0)"
                return "(\(expr(a)) \(Self.binarySymbols[op]!) select(\(expr(b)), \(one), \(expr(b)) == \(z)))"
            }
            if op == .shiftLeft || op == .shiftRight {
                return "(\(expr(a)) \(Self.binarySymbols[op]!) (\(expr(b)) & \(Self.type(t))(31)))"
            }
            return "(\(expr(a)) \(Self.binarySymbols[op]!) \(expr(b)))"
        case let .select(c, a, b): return "(\(expr(c)) ? \(expr(a)) : \(expr(b)))"
        case let .call(f, args): return "\(prefix)f\(f)(\((args.map { expr($0) } + [handleArguments]).joined(separator: ", ")))"
        case let .intrinsic(k, args): return intrinsic(k, args.map { expr($0) })
        case let .construct(t, args): return "\(Self.type(t))(\(args.map { expr($0) }.joined(separator: ", ")))"
        case let .convert(s, a):
            let t = typeOf(a).with(s)
            return "\(Self.type(t))(\(expr(a)))"
        case let .swizzle(a, c): return "\(expr(a)).\(Self.swizzle(c))"
        case let .index(a, i):
            let t = typeOf(a)
            return "\(expr(a))[\(index(i, count: t.isArray ? t.count : t.isMatrix ? t.columns : t.size))]"
        case let .sample(tex, uv, lod):
            switch tex {
            case .input0: return lod.map { "float4(inputs.sample0(\(expr(uv)), \(expr($0))))" } ?? "float4(inputs.sample0(\(expr(uv))))"
            case .input1: return lod.map { "float4(inputs.sample1(\(expr(uv)), \(expr($0))))" } ?? "float4(inputs.sample1(\(expr(uv))))"
            case .layer: return "float4(layer.sample(\(expr(uv))))"
            case .source: return "float4(inputs.source(\(expr(uv))))"
            }
        }
    }

    func intrinsic(_ k: LoomShaderIntrinsic, _ a: [String]) -> String {
        switch k {
        case .mod: return "(\(a[0]) - \(a[1]) * floor(\(a[0]) / \(a[1])))"
        case .radians: return "(\(a[0]) * 0.017453292f)"
        case .degrees: return "(\(a[0]) * 57.29578f)"
        default: return "\(k.name)(\(a.joined(separator: ", ")))"
        }
    }
}
