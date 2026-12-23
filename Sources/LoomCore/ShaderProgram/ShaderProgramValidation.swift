extension LoomShaderProgram {
    public func validate() throws {
        guard !functions.isEmpty, functions.count <= LoomShaderLimits.functions else { throw LoomShaderProgramError("a shader program needs an entry function") }
        guard globals.count == globalValues.count, globals.count <= LoomShaderLimits.locals else { throw LoomShaderProgramError("bad shader constants") }
        for (t, values) in zip(globals, globalValues) {
            guard t.isValid, t.columns == 1, values.count == max(t.count, 1) else { throw LoomShaderProgramError("bad shader constant") }
            for v in values {
                guard Self.isConstant(v), try type(of: v, in: nil, function: functions.count) == t.element else { throw LoomShaderProgramError("bad shader constant") }
            }
        }
        for (index, f) in functions.enumerated() {
            guard f.parameters >= 0, f.parameters <= f.locals.count, f.locals.count <= LoomShaderLimits.locals, f.returns.isValid, !f.returns.isArray else { throw LoomShaderProgramError("bad shader function") }
            for (slot, t) in f.locals.enumerated() {
                guard t.isValid, slot >= f.parameters || !t.isArray else { throw LoomShaderProgramError("bad shader local") }
            }
            if index == functions.count - 1 {
                guard f.parameters == 0, f.returns == kind.returnType else { throw LoomShaderProgramError("the shader entry returns \(kind.returnType)") }
            }
            var checker = Checker(program: self, function: f, index: index)
            try checker.block(f.body, loops: [], iterations: 1)
        }
    }

    public static func isConstant(_ e: LoomShaderExpr) -> Bool {
        switch e {
        case .float, .int, .uint, .bool: true
        case let .construct(_, args): args.allSatisfy(isConstant)
        case let .unary(.negate, a): isConstant(a)
        default: false
        }
    }

    private struct Checker {
        let program: LoomShaderProgram
        let function: LoomShaderFunction
        let index: Int

        mutating func block(_ body: [LoomShaderStmt], loops: [Int], iterations: Int) throws {
            for s in body { try stmt(s, loops: loops, iterations: iterations) }
        }

        mutating func stmt(_ s: LoomShaderStmt, loops: [Int], iterations: Int) throws {
            switch s {
            case let .assign(slot, path, e):
                guard function.locals.indices.contains(slot), !loops.contains(slot) else { throw LoomShaderProgramError("bad shader assignment") }
                var t = function.locals[slot]
                for (i, step) in path.enumerated() {
                    switch step {
                    case let .swizzle(c):
                        guard t.isVector, i == path.count - 1, Set(c).count == c.count, c.allSatisfy({ $0 < t.size }) else { throw LoomShaderProgramError("bad shader assignment") }
                        t = LoomShaderType(t.scalar, c.count)
                    case let .index(e):
                        guard try integer(e), t.isArray || t.isVector || t.isMatrix else { throw LoomShaderProgramError("bad shader assignment") }
                        t = t.element
                    }
                }
                guard try type(e) == t, !t.isArray else { throw LoomShaderProgramError("assigned value does not match \(t)") }
            case let .branch(c, a, b):
                guard try type(c) == .bool else { throw LoomShaderProgramError("a condition is a bool") }
                try block(a, loops: loops, iterations: iterations)
                try block(b, loops: loops, iterations: iterations)
            case let .loop(slot, start, count, step, body):
                guard function.locals.indices.contains(slot), !loops.contains(slot), function.locals[slot] == .int || function.locals[slot] == .uint,
                      count >= 0, count <= LoomShaderLimits.loopIterations, step != 0, Int32(exactly: Int(start) + count * Int(step)) != nil
                else { throw LoomShaderProgramError("bad shader loop") }
                let total = iterations * max(count, 1)
                guard total <= LoomShaderLimits.nestedIterations else { throw LoomShaderProgramError("nested shader loops run at most \(LoomShaderLimits.nestedIterations) times") }
                try block(body, loops: loops + [slot], iterations: total)
            case let .result(e):
                guard let e, try type(e) == function.returns else { throw LoomShaderProgramError("a return value must be \(function.returns)") }
            case .exit, .skip:
                guard !loops.isEmpty else { throw LoomShaderProgramError("break and continue belong in a loop") }
            }
        }

        func integer(_ e: LoomShaderExpr) throws -> Bool {
            let t = try type(e)
            return t == .int || t == .uint
        }

        func type(_ e: LoomShaderExpr) throws -> LoomShaderType {
            try program.type(of: e, in: function, function: index)
        }
    }

    public func type(of e: LoomShaderExpr, in function: LoomShaderFunction?, function index: Int) throws -> LoomShaderType {
        func t(_ e: LoomShaderExpr) throws -> LoomShaderType { try type(of: e, in: function, function: index) }
        func fail(_ m: String = "bad shader expression") -> LoomShaderProgramError { LoomShaderProgramError(m) }
        switch e {
        case .float: return .float
        case .int: return .int
        case .uint: return .uint
        case .bool: return .bool
        case let .local(slot):
            guard let function, function.locals.indices.contains(slot) else { throw fail() }
            return function.locals[slot]
        case let .global(i):
            guard globals.indices.contains(i) else { throw fail() }
            return globals[i]
        case let .input(i):
            guard i.available(in: kind), i != .position && i != .color || index == functions.count - 1 else { throw fail("\(i) is not available in a \(kind.rawValue) shader") }
            return i.type
        case let .argument(i):
            let it = try t(i)
            guard it == .int || it == .uint else { throw fail() }
            return .float4
        case let .unary(op, a):
            let at = try t(a)
            switch op {
            case .negate: guard at.isNumeric, at.scalar != .uint else { throw fail() }
            case .not: guard at == .bool else { throw fail() }
            case .bitNot: guard at.isInteger else { throw fail() }
            }
            return at
        case let .binary(op, a, b):
            let at = try t(a), bt = try t(b)
            guard !at.isArray, !bt.isArray else { throw fail() }
            switch op {
            case .add, .subtract, .divide:
                guard at.isNumeric, at.scalar == bt.scalar, !at.isMatrix || at == bt || op == .divide && bt.isScalar else { throw fail() }
                if at == bt { return at }
                if at.isScalar && bt.isVector { return bt }
                if bt.isScalar && (at.isVector || at.isMatrix) { return at }
                throw fail()
            case .multiply:
                guard at.isNumeric, at.scalar == bt.scalar else { throw fail() }
                if at == bt && !at.isMatrix { return at }
                if at.isMatrix && bt.isMatrix && at == bt { return at }
                if at.isMatrix && bt.isVector && bt.size == at.columns { return LoomShaderType(.float, at.size) }
                if at.isVector && bt.isMatrix && at.size == bt.size { return LoomShaderType(.float, bt.columns) }
                if at.isScalar && (bt.isVector || bt.isMatrix) { return bt }
                if bt.isScalar && (at.isVector || at.isMatrix) { return at }
                throw fail()
            case .remainder:
                guard at.isInteger, at == bt else { throw fail() }
                return at
            case .less, .lessEqual, .greater, .greaterEqual:
                guard at.isScalar, at.isNumeric, at == bt else { throw fail() }
                return .bool
            case .equal, .notEqual:
                guard at.isScalar, at == bt else { throw fail() }
                return .bool
            case .and, .or:
                guard at == .bool, bt == .bool else { throw fail() }
                return .bool
            case .bitAnd, .bitOr, .bitXor, .shiftLeft, .shiftRight:
                guard at.isInteger, at == bt else { throw fail() }
                return at
            }
        case let .select(c, a, b):
            let at = try t(a)
            guard try t(c) == .bool, try t(b) == at, !at.isArray else { throw fail() }
            return at
        case let .call(f, args):
            guard f >= 0, f < index else { throw fail("shader functions call only functions declared before them") }
            let callee = functions[f]
            guard args.count == callee.parameters else { throw fail() }
            for (i, a) in args.enumerated() where try t(a) != callee.locals[i] { throw fail() }
            return callee.returns
        case let .intrinsic(k, args):
            guard let r = k.result(try args.map(t)) else { throw fail("bad arguments to \(k.name)") }
            return r
        case let .construct(type, args):
            guard type.isValid, !type.isArray, !args.isEmpty else { throw fail() }
            let ts = try args.map(t)
            guard ts.allSatisfy({ !$0.isArray && $0.scalar == type.scalar }) else { throw fail("constructor arguments must be \(type.scalar)") }
            if type.isMatrix {
                if ts.count == type.columns, ts.allSatisfy({ $0 == LoomShaderType(.float, type.size) }) { return type }
                if ts.count == type.components, ts.allSatisfy(\.isScalar) { return type }
                throw fail()
            }
            if ts.count == 1, ts[0].isScalar { return type }
            guard ts.allSatisfy({ !$0.isMatrix }), ts.reduce(0, { $0 + $1.size }) == type.size else { throw fail() }
            return type
        case let .convert(s, a):
            let at = try t(a)
            guard !at.isArray, !at.isMatrix, s != .bool, at.scalar != .bool else { throw fail() }
            return at.with(s)
        case let .swizzle(a, c):
            let at = try t(a)
            guard at.isVector, !c.isEmpty, c.count <= 4, c.allSatisfy({ $0 < at.size }) else { throw fail() }
            return LoomShaderType(at.scalar, c.count)
        case let .index(a, i):
            let at = try t(a), it = try t(i)
            guard it == .int || it == .uint, at.isArray || at.isVector || at.isMatrix else { throw fail() }
            return at.element
        case let .sample(tex, uv, lod):
            guard tex.available(in: kind), try t(uv) == .float2, try lod.map(t) ?? .float == .float else { throw fail("this texture is not available in a \(kind.rawValue) shader") }
            if tex == .layer || tex == .source, lod != nil { throw fail() }
            return .float4
        }
    }
}
