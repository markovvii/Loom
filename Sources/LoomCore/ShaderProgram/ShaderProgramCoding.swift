public struct LoomShaderProgramError: Error, Equatable, CustomStringConvertible {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var description: String { message }
}

extension LoomShaderType {
    var code: Int { scalar.rawValue | size << 2 | columns << 5 | count << 8 }

    init(code: Int) throws {
        guard code >= 0, let scalar = Scalar(rawValue: code & 3) else { throw LoomShaderProgramError("bad shader type") }
        self.init(scalar, code >> 2 & 7, columns: code >> 5 & 7, count: code >> 8)
        guard isValid else { throw LoomShaderProgramError("bad shader type") }
    }
}

extension LoomShaderProgram {
    public static let version = 1

    public var value: Value {
        .record([
            "v": .int(Self.version),
            "kind": .string(kind.rawValue),
            "g": .list(globals.map { .int($0.code) }),
            "gv": .list(globalValues.map { .list($0.map(Self.encode)) }),
            "f": .list(functions.map { f in
                .record(["p": .int(f.parameters), "l": .list(f.locals.map { .int($0.code) }), "r": .int(f.returns.code), "b": .list(f.body.map(Self.encode))])
            }),
        ])
    }

    public init(value: Value) throws {
        guard case let .record(r) = value, r["v"]?.asInt == Self.version, let kindName = r["kind"]?.text, let kind = LoomShaderKind(rawValue: kindName),
              let g = r["g"]?.asList, let gv = r["gv"]?.asList, let f = r["f"]?.asList
        else { throw LoomShaderProgramError("not a Loom shader program") }
        var decoder = Decoder()
        let globals = try g.map { try LoomShaderType(code: try decoder.int($0)) }
        let values = try gv.map { item -> [LoomShaderExpr] in
            guard let list = item.asList else { throw LoomShaderProgramError("bad shader constant") }
            return try list.map { try decoder.expr($0, depth: 0) }
        }
        guard f.count <= LoomShaderLimits.functions else { throw LoomShaderProgramError("too many shader functions") }
        let functions = try f.map { item -> LoomShaderFunction in
            guard case let .record(fr) = item, let p = fr["p"]?.asInt, let l = fr["l"]?.asList, let rt = fr["r"]?.asInt, let b = fr["b"]?.asList else { throw LoomShaderProgramError("bad shader function") }
            guard l.count <= LoomShaderLimits.locals else { throw LoomShaderProgramError("too many shader locals") }
            return LoomShaderFunction(parameters: p, locals: try l.map { try LoomShaderType(code: try decoder.int($0)) }, returns: try LoomShaderType(code: rt), body: try decoder.block(b, depth: 0))
        }
        self.init(kind: kind, globals: globals, globalValues: values, functions: functions)
        try validate()
    }

    static func encode(_ e: LoomShaderExpr) -> Value {
        switch e {
        case let .float(v): .list([.int(0), .double(Double(v))])
        case let .int(v): .list([.int(1), .int(Int(v))])
        case let .uint(v): .list([.int(2), .int(Int(v))])
        case let .bool(v): .list([.int(3), .bool(v)])
        case let .local(i): .list([.int(4), .int(i)])
        case let .global(i): .list([.int(5), .int(i)])
        case let .input(i): .list([.int(6), .int(i.rawValue)])
        case let .argument(i): .list([.int(7), encode(i)])
        case let .unary(op, a): .list([.int(8), .int(op.rawValue), encode(a)])
        case let .binary(op, a, b): .list([.int(9), .int(op.rawValue), encode(a), encode(b)])
        case let .select(c, a, b): .list([.int(10), encode(c), encode(a), encode(b)])
        case let .call(f, args): .list([.int(11), .int(f)] + args.map(encode))
        case let .intrinsic(k, args): .list([.int(12), .int(k.rawValue)] + args.map(encode))
        case let .construct(t, args): .list([.int(13), .int(t.code)] + args.map(encode))
        case let .convert(s, a): .list([.int(14), .int(s.rawValue), encode(a)])
        case let .swizzle(a, c): .list([.int(15), encode(a), .list(c.map { .int($0) })])
        case let .index(a, i): .list([.int(16), encode(a), encode(i)])
        case let .sample(t, uv, lod): .list([.int(17), .int(t.rawValue), encode(uv)] + (lod.map { [encode($0)] } ?? []))
        }
    }

    static func encode(_ s: LoomShaderStmt) -> Value {
        switch s {
        case let .assign(slot, path, e):
            .list([.int(0), .int(slot), .list(path.map { step in
                switch step {
                case let .swizzle(c): .list([.int(0), .list(c.map { .int($0) })])
                case let .index(i): .list([.int(1), encode(i)])
                }
            }), encode(e)])
        case let .branch(c, a, b): .list([.int(1), encode(c), .list(a.map(encode)), .list(b.map(encode))])
        case let .loop(slot, start, count, step, body): .list([.int(2), .int(slot), .int(Int(start)), .int(count), .int(Int(step)), .list(body.map(encode))])
        case let .result(e): .list([.int(3)] + (e.map { [encode($0)] } ?? []))
        case .exit: .list([.int(4)])
        case .skip: .list([.int(5)])
        }
    }

    private struct Decoder {
        var nodes = 0

        mutating func count() throws {
            nodes += 1
            guard nodes <= LoomShaderLimits.nodes else { throw LoomShaderProgramError("shader program is too large") }
        }

        func int(_ v: Value) throws -> Int {
            guard case let .int(i) = v else { throw LoomShaderProgramError("bad shader program") }
            return i
        }

        func int32(_ v: Value) throws -> Int32 {
            guard let i = Int32(exactly: try int(v)) else { throw LoomShaderProgramError("bad shader integer") }
            return i
        }

        func components(_ v: Value) throws -> [Int] {
            guard let list = v.asList, (1 ... 4).contains(list.count) else { throw LoomShaderProgramError("bad shader swizzle") }
            return try list.map {
                let c = try int($0)
                guard (0 ... 3).contains(c) else { throw LoomShaderProgramError("bad shader swizzle") }
                return c
            }
        }

        mutating func block(_ list: [Value], depth: Int) throws -> [LoomShaderStmt] {
            try list.map { try stmt($0, depth: depth + 1) }
        }

        mutating func stmt(_ v: Value, depth: Int) throws -> LoomShaderStmt {
            try count()
            guard depth <= LoomShaderLimits.depth, let l = v.asList, let tag = l.first.flatMap({ try? int($0) }) else { throw LoomShaderProgramError("bad shader statement") }
            switch (tag, l.count) {
            case (0, 4):
                guard let steps = l[2].asList, steps.count <= 4 else { throw LoomShaderProgramError("bad shader assignment") }
                let path = try steps.map { step -> LoomShaderPathStep in
                    guard let s = step.asList, s.count == 2 else { throw LoomShaderProgramError("bad shader assignment") }
                    switch try int(s[0]) {
                    case 0: return .swizzle(try components(s[1]))
                    case 1: return .index(try expr(s[1], depth: depth + 1))
                    default: throw LoomShaderProgramError("bad shader assignment")
                    }
                }
                return .assign(try int(l[1]), path, try expr(l[3], depth: depth + 1))
            case (1, 4):
                guard let a = l[2].asList, let b = l[3].asList else { throw LoomShaderProgramError("bad shader branch") }
                return .branch(try expr(l[1], depth: depth + 1), try block(a, depth: depth), try block(b, depth: depth))
            case (2, 6):
                guard let body = l[5].asList else { throw LoomShaderProgramError("bad shader loop") }
                return .loop(try int(l[1]), start: try int32(l[2]), count: try int(l[3]), step: try int32(l[4]), try block(body, depth: depth))
            case (3, 1): return .result(nil)
            case (3, 2): return .result(try expr(l[1], depth: depth + 1))
            case (4, 1): return .exit
            case (5, 1): return .skip
            default: throw LoomShaderProgramError("bad shader statement")
            }
        }

        mutating func expr(_ v: Value, depth: Int) throws -> LoomShaderExpr {
            try count()
            guard depth <= LoomShaderLimits.depth * 4, let l = v.asList, let tag = l.first.flatMap({ try? int($0) }) else { throw LoomShaderProgramError("bad shader expression") }
            let d = depth + 1
            func rest(_ from: Int) throws -> [LoomShaderExpr] {
                guard l.count - from <= 16 else { throw LoomShaderProgramError("bad shader expression") }
                var out: [LoomShaderExpr] = []
                for i in from ..< l.count { out.append(try expr(l[i], depth: d)) }
                return out
            }
            switch (tag, l.count) {
            case (0, 2):
                guard let x = l[1].asDouble, x.isFinite, abs(x) <= Double(Float.greatestFiniteMagnitude) else { throw LoomShaderProgramError("bad shader float") }
                return .float(Float(x))
            case (1, 2): return .int(try int32(l[1]))
            case (2, 2):
                guard let u = UInt32(exactly: try int(l[1])) else { throw LoomShaderProgramError("bad shader integer") }
                return .uint(u)
            case (3, 2):
                guard case let .bool(b) = l[1] else { throw LoomShaderProgramError("bad shader bool") }
                return .bool(b)
            case (4, 2): return .local(try int(l[1]))
            case (5, 2): return .global(try int(l[1]))
            case (6, 2):
                guard let i = LoomShaderInput(rawValue: try int(l[1])) else { throw LoomShaderProgramError("bad shader input") }
                return .input(i)
            case (7, 2): return .argument(try expr(l[1], depth: d))
            case (8, 3):
                guard let op = LoomShaderUnary(rawValue: try int(l[1])) else { throw LoomShaderProgramError("bad shader operator") }
                return .unary(op, try expr(l[2], depth: d))
            case (9, 4):
                guard let op = LoomShaderBinary(rawValue: try int(l[1])) else { throw LoomShaderProgramError("bad shader operator") }
                return .binary(op, try expr(l[2], depth: d), try expr(l[3], depth: d))
            case (10, 4): return .select(try expr(l[1], depth: d), try expr(l[2], depth: d), try expr(l[3], depth: d))
            case (11, 2...): return .call(try int(l[1]), try rest(2))
            case (12, 2...):
                guard let k = LoomShaderIntrinsic(rawValue: try int(l[1])) else { throw LoomShaderProgramError("bad shader function") }
                return .intrinsic(k, try rest(2))
            case (13, 2...): return .construct(try LoomShaderType(code: try int(l[1])), try rest(2))
            case (14, 3):
                guard let s = LoomShaderType.Scalar(rawValue: try int(l[1])) else { throw LoomShaderProgramError("bad shader conversion") }
                return .convert(s, try expr(l[2], depth: d))
            case (15, 3): return .swizzle(try expr(l[1], depth: d), try components(l[2]))
            case (16, 3): return .index(try expr(l[1], depth: d), try expr(l[2], depth: d))
            case (17, 3), (17, 4):
                guard let t = LoomShaderImage(rawValue: try int(l[1])) else { throw LoomShaderProgramError("bad shader texture") }
                return .sample(t, try expr(l[2], depth: d), l.count == 4 ? try expr(l[3], depth: d) : nil)
            default: throw LoomShaderProgramError("bad shader expression")
            }
        }
    }
}
