import LoomCore

public enum LoomShaderLanguage {
    public static func compile(_ source: String, name: String) throws -> LoomShaderProgram {
        let syntax = try ShaderParser.parse(source)
        var checker = ShaderChecker()
        return try checker.program(syntax, name: name)
    }
}

enum ShaderTypes {
    static func named(_ n: String) -> LoomShaderType? {
        var name = Substring(n)
        let scalar: LoomShaderType.Scalar
        if name.hasPrefix("float") {
            scalar = .float
            name = name.dropFirst(5)
        } else if name.hasPrefix("half") {
            scalar = .float
            name = name.dropFirst(4)
        } else if name.hasPrefix("uint") {
            scalar = .uint
            name = name.dropFirst(4)
        } else if name.hasPrefix("int") {
            scalar = .int
            name = name.dropFirst(3)
        } else if name.hasPrefix("bool") {
            scalar = .bool
            name = name.dropFirst(4)
        } else {
            return nil
        }
        if name.isEmpty { return LoomShaderType(scalar) }
        let b = Array(name.utf8)
        if b.count == 1, (50 ... 52).contains(b[0]) { return LoomShaderType(scalar, Int(b[0] - 48)) }
        if scalar == .float, b.count == 3, b[1] == 120, (50 ... 52).contains(b[0]), b[0] == b[2] { return .matrix(Int(b[0] - 48)) }
        return nil
    }
}

private enum ShaderHandle {
    case uniforms, inputs, layer, instance, surface

    static func named(_ n: String) -> ShaderHandle? {
        switch n {
        case "LoomUniforms", "LoomSceneUniforms": .uniforms
        case "LoomShaderInputs": .inputs
        case "LoomContent": .layer
        case "LoomInstance": .instance
        case "LoomSurface": .surface
        default: nil
        }
    }
}

private struct Typed {
    var e: LoomShaderExpr
    var t: LoomShaderType
    var literal = false
}

private enum Binding {
    case local(Int, LoomShaderType, readOnly: Bool, constant: Int?)
    case global(Int, LoomShaderType, constant: Int?)
    case handle(ShaderHandle)
}

private struct Signature {
    var index: Int
    var parameters: [Either]
    var returns: LoomShaderType

    enum Either {
        case value(LoomShaderType)
        case handle(ShaderHandle)
    }
}

private struct ShaderChecker {
    var kind = LoomShaderKind.fill
    var globals: [LoomShaderType] = []
    var globalValues: [[LoomShaderExpr]] = []
    var functions: [LoomShaderFunction] = []
    var signatures: [String: Signature] = [:]
    var globalScope: [String: Binding] = [:]

    var locals: [LoomShaderType] = []
    var parameterCount = 0
    var scopes: [[String: Binding]] = []
    var loopSlots: Set<Int> = []
    var loopDepth = 0
    var iterations = 1
    var returns = LoomShaderType.float4
    var isEntry = false

    func fail(_ m: String, _ line: Int, _ column: Int) -> ShaderLanguageError { ShaderLanguageError(message: m, line: line, column: column) }
    func fail(_ m: String, _ e: ShaderSyntax.Expr) -> ShaderLanguageError { fail(m, e.line, e.column) }

    mutating func program(_ syntax: ShaderSyntax, name: String) throws -> LoomShaderProgram {
        let entries = syntax.items.compactMap { item -> ShaderSyntax.Entry? in
            if case let .entry(e) = item { return e }
            return nil
        }
        guard let entry = entries.first(where: { $0.name == name }) else {
            throw fail("shader \(name) must define LOOM_FILL(\(name)), LOOM_COLOR_EFFECT(\(name)), LOOM_DISTORTION_EFFECT(\(name)), LOOM_LAYER_EFFECT(\(name)), LOOM_INSTANCE(\(name)), LOOM_MATERIAL(\(name)) or LOOM_PLACE(\(name))", 1, 1)
        }
        if let other = entries.first(where: { $0.name != name }) { throw fail("a shader block holds one entry, named like the block; move \(other.name) into its own shader block", other.line, other.column) }
        kind = entry.kind
        globalScope["u"] = .handle(.uniforms)
        globalScope["inputs"] = .handle(.inputs)
        if kind == .layer { globalScope["layer"] = .handle(.layer) }
        if kind == .instance || kind == .place { globalScope["instance"] = .handle(.instance) }
        if kind == .material { globalScope["surface"] = .handle(.surface) }
        for item in syntax.items {
            switch item {
            case let .constant(s): try globalConstant(s)
            case let .function(f): try function(f)
            case .entry: break
            }
        }
        try entryFunction(entry)
        let program = LoomShaderProgram(kind: kind, globals: globals, globalValues: globalValues, functions: functions)
        do { try program.validate() } catch let e as LoomShaderProgramError { throw fail("internal shader check failed: \(e.message)", entry.line, entry.column) }
        return program
    }

    mutating func globalConstant(_ s: ShaderSyntax.Stmt) throws {
        guard case let .declare(typeName, _, declarators) = s.kind else { return }
        guard let type = ShaderTypes.named(typeName) else { throw fail("unknown type \(typeName)", s.line, s.column) }
        scopes = [globalScope]
        locals = []
        for d in declarators {
            guard globalScope[d.name] == nil, signatures[d.name] == nil else { throw fail("\(d.name) is declared twice", d.line, d.column) }
            globalScope[d.name] = try constant(d, type: type)
            scopes = [globalScope]
        }
    }

    mutating func constant(_ d: ShaderSyntax.Declarator, type: LoomShaderType) throws -> Binding {
        guard let value = d.value else { throw fail("constant \(d.name) needs a value", d.line, d.column) }
        guard globals.count < LoomShaderLimits.locals else { throw fail("too many constants", d.line, d.column) }
        var t = type
        var values: [LoomShaderExpr] = []
        var folded: Int?
        if let size = d.size {
            guard let n = constInt(size), n >= 1, n <= LoomShaderLimits.arrayLength else { throw fail("an array size is a constant from 1 to \(LoomShaderLimits.arrayLength)", size) }
            guard case let .list(items) = value.kind, items.count <= n else { throw fail("array \(d.name) takes a list of at most \(n) values", value) }
            t.count = n
            for item in items { values.append(try coerce(try expr(item), to: type, item)) }
            while values.count < n { values.append(zero(type)) }
        } else {
            if case let .list(items) = value.kind {
                guard items.count == 1 else { throw fail("\(d.name) takes one value", value) }
                values = [try coerce(try expr(items[0]), to: type, items[0])]
            } else {
                values = [try coerce(try expr(value), to: type, value)]
                if type == .int || type == .uint { folded = constInt(value) }
            }
        }
        if !values.allSatisfy(LoomShaderProgram.isConstant) { throw fail("constant \(d.name) takes literal values", value) }
        globals.append(t)
        globalValues.append(values)
        return .global(globals.count - 1, t, constant: folded)
    }

    func zero(_ t: LoomShaderType) -> LoomShaderExpr {
        switch t.scalar {
        case .float: t.isScalar ? .float(0) : .construct(t, [.float(0)])
        case .int: t.isScalar ? .int(0) : .construct(t, [.int(0)])
        case .uint: t.isScalar ? .uint(0) : .construct(t, [.uint(0)])
        case .bool: t.isScalar ? .bool(false) : .construct(t, [.bool(false)])
        }
    }

    mutating func begin(returns: LoomShaderType, entry: Bool) {
        locals = []
        parameterCount = 0
        scopes = [globalScope, [:]]
        loopSlots = []
        loopDepth = 0
        iterations = 1
        self.returns = returns
        isEntry = entry
    }

    mutating func allocate(_ t: LoomShaderType, _ line: Int, _ column: Int) throws -> Int {
        guard locals.count < LoomShaderLimits.locals else { throw fail("a shader function has at most \(LoomShaderLimits.locals) variables", line, column) }
        locals.append(t)
        return locals.count - 1
    }

    mutating func bind(_ name: String, _ b: Binding, _ line: Int, _ column: Int) throws {
        guard scopes[scopes.count - 1][name] == nil else { throw fail("\(name) is declared twice", line, column) }
        guard signatures[name] == nil, ShaderTypes.named(name) == nil else { throw fail("\(name) is the name of a type or function", line, column) }
        scopes[scopes.count - 1][name] = b
    }

    func lookup(_ name: String) -> Binding? {
        for scope in scopes.reversed() {
            if let b = scope[name] { return b }
        }
        return nil
    }

    mutating func function(_ f: ShaderSyntax.Function) throws {
        guard signatures[f.name] == nil, globalScope[f.name] == nil else { throw fail("\(f.name) is declared twice", f.line, f.column) }
        guard ShaderTypes.named(f.name) == nil, LoomShaderIntrinsic.byName[f.name] == nil, !["loom_color", "loom_arg", "select"].contains(f.name) else { throw fail("\(f.name) is the name of a built-in function", f.line, f.column) }
        guard functions.count < LoomShaderLimits.functions - 1 else { throw fail("a shader has at most \(LoomShaderLimits.functions - 1) functions", f.line, f.column) }
        guard let rt = ShaderTypes.named(f.returns) else {
            throw fail(f.returns == "void" ? "shader functions return a value" : "unknown type \(f.returns)", f.line, f.column)
        }
        begin(returns: rt, entry: false)
        var params: [Signature.Either] = []
        var valueParams: [(ShaderSyntax.Parameter, LoomShaderType)] = []
        for p in f.parameters {
            if let h = ShaderHandle.named(p.type) {
                params.append(.handle(h))
                continue
            }
            guard !p.reference else { throw fail("references are not part of Loom shaders; return a value instead", p.line, p.column) }
            guard let t = ShaderTypes.named(p.type) else { throw fail("unknown type \(p.type)", p.line, p.column) }
            params.append(.value(t))
            valueParams.append((p, t))
        }
        for (p, t) in valueParams {
            let slot = try allocate(t, p.line, p.column)
            try bind(p.name, .local(slot, t, readOnly: false, constant: nil), p.line, p.column)
        }
        for (p, h) in zip(f.parameters, params) {
            if case let .handle(h) = h { try bind(p.name, .handle(h), p.line, p.column) }
        }
        parameterCount = valueParams.count
        let body = try block(f.body)
        functions.append(LoomShaderFunction(parameters: parameterCount, locals: locals, returns: rt, body: body))
        signatures[f.name] = Signature(index: functions.count - 1, parameters: params, returns: rt)
    }

    mutating func entryFunction(_ entry: ShaderSyntax.Entry) throws {
        begin(returns: kind.returnType, entry: true)
        var prologue: [LoomShaderStmt] = []
        if kind != .material && kind != .place {
            let slot = try allocate(.float2, entry.line, entry.column)
            try bind("position", .local(slot, .float2, readOnly: false, constant: nil), entry.line, entry.column)
            prologue.append(.assign(slot, [], .input(.position)))
        }
        if kind == .color {
            let slot = try allocate(.float4, entry.line, entry.column)
            try bind("color", .local(slot, .float4, readOnly: false, constant: nil), entry.line, entry.column)
            prologue.append(.assign(slot, [], .input(.color)))
        }
        scopes.append([:])
        let body = try block(entry.body)
        functions.append(LoomShaderFunction(parameters: 0, locals: locals, returns: kind.returnType, body: prologue + body))
    }

    mutating func block(_ body: [ShaderSyntax.Stmt]) throws -> [LoomShaderStmt] {
        scopes.append([:])
        defer { scopes.removeLast() }
        var out: [LoomShaderStmt] = []
        for s in body { out += try stmt(s) }
        return out
    }

    mutating func stmt(_ s: ShaderSyntax.Stmt) throws -> [LoomShaderStmt] {
        switch s.kind {
        case let .block(b): return try block(b)
        case .empty: return []
        case let .declare(typeName, constant, declarators): return try declare(typeName, constant: constant, declarators, s)
        case let .assign(target, op, value): return [try assign(target, op, value)]
        case let .step(target, delta):
            let one = ShaderSyntax.Expr(kind: .int(1, unsigned: false), line: target.line, column: target.column)
            return [try assign(target, delta > 0 ? "+=" : "-=", one)]
        case let .branch(c, yes, no):
            let cond = try condition(c)
            let a = try block([yes])
            let b = try no.map { try block([$0]) } ?? []
            return [.branch(cond, a, b)]
        case let .loop(initial, cond, step, body): return [try loop(initial, cond, step, body, s)]
        case let .result(e):
            guard let e else { throw fail("return needs a value of type \(returns)", s.line, s.column) }
            return [.result(try coerce(try expr(e), to: returns, e))]
        case .exit, .skip:
            guard loopDepth > 0 else { throw fail("break and continue belong in a for loop", s.line, s.column) }
            if case .exit = s.kind { return [.exit] }
            return [.skip]
        }
    }

    mutating func condition(_ c: ShaderSyntax.Expr) throws -> LoomShaderExpr {
        let v = try expr(c)
        guard v.t == .bool else { throw fail("a condition is a bool; got \(v.t)", c) }
        return v.e
    }

    mutating func declare(_ typeName: String, constant: Bool, _ declarators: [ShaderSyntax.Declarator], _ s: ShaderSyntax.Stmt) throws -> [LoomShaderStmt] {
        guard let type = ShaderTypes.named(typeName) else {
            throw fail(ShaderHandle.named(typeName) != nil ? "\(typeName) values are provided by Loom; read u, inputs, layer, instance or surface directly" : "unknown type \(typeName)", s.line, s.column)
        }
        var out: [LoomShaderStmt] = []
        for d in declarators {
            if constant, d.size != nil, let value = d.value, case let .list(items) = value.kind, let hoisted = try? hoistable(d, type: type, items) {
                try bind(d.name, hoisted, d.line, d.column)
                continue
            }
            if let size = d.size {
                guard let n = constInt(size), n >= 1, n <= LoomShaderLimits.arrayLength else { throw fail("an array size is a constant from 1 to \(LoomShaderLimits.arrayLength)", size) }
                let slot = try allocate(LoomShaderType(type.scalar, type.size, columns: type.columns, count: n), d.line, d.column)
                if let value = d.value {
                    guard case let .list(items) = value.kind, items.count <= n else { throw fail("array \(d.name) takes a list of at most \(n) values", value) }
                    for k in 0 ..< n {
                        let v = k < items.count ? try coerce(try expr(items[k]), to: type, items[k]) : zero(type)
                        out.append(.assign(slot, [.index(.int(Int32(k)))], v))
                    }
                } else {
                    for k in 0 ..< n { out.append(.assign(slot, [.index(.int(Int32(k)))], zero(type))) }
                }
                try bind(d.name, .local(slot, locals[slot], readOnly: constant, constant: nil), d.line, d.column)
                continue
            }
            var value = zero(type)
            var folded: Int?
            if let v = d.value {
                if case let .list(items) = v.kind {
                    guard items.count == 1 else { throw fail("\(d.name) takes one value", v) }
                    value = try coerce(try expr(items[0]), to: type, items[0])
                } else {
                    value = try coerce(try expr(v), to: type, v)
                    if constant, type == .int || type == .uint { folded = constInt(v) }
                }
            } else if constant {
                throw fail("constant \(d.name) needs a value", d.line, d.column)
            }
            let slot = try allocate(type, d.line, d.column)
            out.append(.assign(slot, [], value))
            try bind(d.name, .local(slot, type, readOnly: constant, constant: folded), d.line, d.column)
        }
        return out
    }

    mutating func hoistable(_ d: ShaderSyntax.Declarator, type: LoomShaderType, _ items: [ShaderSyntax.Expr]) throws -> Binding? {
        guard let size = d.size, let n = constInt(size), n >= 1, n <= LoomShaderLimits.arrayLength, items.count <= n else { return nil }
        var values: [LoomShaderExpr] = []
        for item in items {
            let v = try coerce(try expr(item), to: type, item)
            guard LoomShaderProgram.isConstant(v) else { return nil }
            values.append(v)
        }
        while values.count < n { values.append(zero(type)) }
        guard globals.count < LoomShaderLimits.locals else { return nil }
        globals.append(LoomShaderType(type.scalar, type.size, columns: type.columns, count: n))
        globalValues.append(values)
        return .global(globals.count - 1, globals[globals.count - 1], constant: nil)
    }

    mutating func loop(_ initial: ShaderSyntax.Stmt, _ cond: ShaderSyntax.Expr, _ step: ShaderSyntax.Stmt, _ body: ShaderSyntax.Stmt, _ s: ShaderSyntax.Stmt) throws -> LoomShaderStmt {
        let shape = "a for loop counts with constants: for (int i = 0; i < 8; i++); for a bound known only at run time, loop to a constant maximum and break"
        guard case let .declare(typeName, _, declarators) = initial.kind, declarators.count == 1, let type = ShaderTypes.named(typeName), type == .int || type == .uint,
              let d = declarators.first, d.size == nil, let initValue = d.value, let start = constInt(initValue)
        else { throw fail(shape, s.line, s.column) }
        guard case let .binary(op, lhs, rhs) = cond.kind else { throw fail(shape, cond) }
        var comparison = op
        var bound: Int
        if case let .name(n) = lhs.kind, n == d.name, let k = constInt(rhs) {
            bound = k
        } else if case let .name(n) = rhs.kind, n == d.name, let k = constInt(lhs) {
            bound = k
            comparison = ["<": ">", "<=": ">=", ">": "<", ">=": "<=", "!=": "!="][op] ?? op
        } else {
            throw fail(shape, cond)
        }
        var delta: Int
        switch step.kind {
        case let .step(target, dd):
            guard case let .name(n) = target.kind, n == d.name else { throw fail(shape, s.line, s.column) }
            delta = dd
        case let .assign(target, op, value):
            guard case let .name(n) = target.kind, n == d.name, op == "+=" || op == "-=", let k = constInt(value), k != 0 else { throw fail(shape, s.line, s.column) }
            delta = op == "+=" ? k : -k
        default:
            throw fail(shape, s.line, s.column)
        }
        var count: Int
        switch comparison {
        case "<" where delta > 0: count = start < bound ? (bound - start + delta - 1) / delta : 0
        case "<=" where delta > 0: count = start <= bound ? (bound - start) / delta + 1 : 0
        case ">" where delta < 0: count = start > bound ? (start - bound - delta - 1) / -delta : 0
        case ">=" where delta < 0: count = start >= bound ? (start - bound) / -delta + 1 : 0
        case "!=" where (bound - start) % delta == 0 && (bound - start) / delta >= 0: count = (bound - start) / delta
        default: throw fail("this for loop never ends or never runs; count towards its bound", cond)
        }
        if type == .uint, start < 0 { throw fail("a uint counter starts at 0 or more", initValue) }
        guard count <= LoomShaderLimits.loopIterations else { throw fail("a for loop runs at most \(LoomShaderLimits.loopIterations) times; this one runs \(count)", s.line, s.column) }
        guard iterations * max(count, 1) <= LoomShaderLimits.nestedIterations else { throw fail("nested for loops run at most \(LoomShaderLimits.nestedIterations) times in all", s.line, s.column) }
        guard let start32 = Int32(exactly: start), let delta32 = Int32(exactly: delta), Int32(exactly: start + count * delta) != nil else { throw fail("loop bounds are out of range", s.line, s.column) }
        scopes.append([:])
        defer { scopes.removeLast() }
        let slot = try allocate(type, d.line, d.column)
        try bind(d.name, .local(slot, type, readOnly: true, constant: nil), d.line, d.column)
        loopSlots.insert(slot)
        loopDepth += 1
        let saved = iterations
        iterations *= max(count, 1)
        defer {
            loopDepth -= 1
            iterations = saved
            loopSlots.remove(slot)
        }
        return .loop(slot, start: start32, count: count, step: delta32, try block([body]))
    }

    func constInt(_ e: ShaderSyntax.Expr) -> Int? {
        switch e.kind {
        case let .int(v, _): return Int(v)
        case let .name(n):
            switch lookup(n) {
            case let .local(_, _, _, c)?: return c
            case let .global(_, _, c)?: return c
            default: return nil
            }
        case let .unary("-", a): return constInt(a).map { -$0 }
        case let .binary(op, a, b):
            guard let x = constInt(a), let y = constInt(b), abs(x) < 1 << 31, abs(y) < 1 << 31 else { return nil }
            switch op {
            case "+": return x + y
            case "-": return x - y
            case "*": return x * y
            case "/": return y == 0 ? nil : x / y
            case "%": return y == 0 ? nil : x % y
            default: return nil
            }
        default: return nil
        }
    }

    mutating func assign(_ target: ShaderSyntax.Expr, _ op: String, _ value: ShaderSyntax.Expr) throws -> LoomShaderStmt {
        var path: [LoomShaderPathStep] = []
        var node = target
        while true {
            switch node.kind {
            case let .member(base, name):
                let bt = try lvalueType(base)
                guard bt.isVector, let c = swizzle(name, size: bt.size) else { throw fail("only variables and their components can be assigned", node) }
                guard Set(c).count == c.count else { throw fail("an assigned swizzle names each component once", node) }
                guard path.isEmpty else { throw fail("assign one swizzle at a time", node) }
                path.insert(.swizzle(c), at: 0)
                node = base
                continue
            case let .index(base, i):
                let it = try expr(i)
                guard it.t.isInteger, it.t.isScalar else { throw fail("an index is an int", i) }
                path.insert(.index(it.e), at: 0)
                node = base
                continue
            case let .name(n):
                guard case let .local(slot, _, readOnly, _)? = lookup(n) else {
                    throw fail(lookup(n) == nil ? "unknown name \(n)" : "\(n) can't be assigned", node)
                }
                guard !readOnly else { throw fail(loopSlots.contains(slot) ? "the counter of a for loop is read-only" : "\(n) is a constant", node) }
                let current = try expr(target)
                var result = try expr(value)
                if op != "=" {
                    let symbol = String(op.dropLast())
                    result = try binary(symbol, current, result, value)
                }
                return .assign(slot, path, try coerce(result, to: current.t, value))
            default:
                throw fail("only variables and their components can be assigned", node)
            }
        }
    }

    func lvalueType(_ e: ShaderSyntax.Expr) throws -> LoomShaderType {
        var copy = self
        return try copy.expr(e).t
    }

    func swizzle(_ name: String, size: Int) -> [Int]? {
        let b = Array(name.utf8)
        guard (1 ... 4).contains(b.count) else { return nil }
        let xyzw: [UInt8] = [120, 121, 122, 119], rgba: [UInt8] = [114, 103, 98, 97]
        for set in [xyzw, rgba] {
            let c = b.compactMap { set.firstIndex(of: $0) }
            if c.count == b.count, c.allSatisfy({ $0 < size }) { return c }
        }
        return nil
    }

    func infer(_ e: LoomShaderExpr, _ at: ShaderSyntax.Expr, _ message: @autoclosure () -> String) throws -> LoomShaderType {
        let f = LoomShaderFunction(parameters: parameterCount, locals: locals, returns: returns, body: [])
        let program = LoomShaderProgram(kind: kind, globals: globals, globalValues: globalValues, functions: functions + [f])
        guard let t = try? program.type(of: e, in: f, function: functions.count) else { throw fail(message(), at) }
        return t
    }

    func coerce(_ v: Typed, to t: LoomShaderType, _ at: ShaderSyntax.Expr) throws -> LoomShaderExpr {
        if v.t == t { return v.e }
        let mismatch = "expected \(t), got \(v.t)"
        guard v.t.scalar != .bool, t.scalar != .bool, !v.t.isArray, !t.isArray else { throw fail(mismatch, at) }
        if v.t.isScalar {
            let s = scalar(v, to: t.scalar)
            if t.isScalar { return s }
            if t.isVector { return .construct(t, [s]) }
            throw fail(mismatch, at)
        }
        if v.t.isVector, t.isVector, v.t.size == t.size { return .convert(t.scalar, v.e) }
        throw fail(mismatch, at)
    }

    func scalar(_ v: Typed, to s: LoomShaderType.Scalar) -> LoomShaderExpr {
        if v.t.scalar == s { return v.e }
        if v.literal {
            switch (v.e, s) {
            case let (.int(i), .float): return .float(Float(i))
            case let (.uint(i), .float): return .float(Float(i))
            case let (.int(i), .uint) where i >= 0: return .uint(UInt32(i))
            case let (.uint(i), .int) where i <= UInt32(Int32.max): return .int(Int32(i))
            default: break
            }
        }
        return .convert(s, v.e)
    }

    func reshape(_ v: Typed, _ s: LoomShaderType.Scalar) -> Typed {
        if v.t.scalar == s { return v }
        if v.t.isScalar { return Typed(e: scalar(v, to: s), t: LoomShaderType(s), literal: v.literal) }
        return Typed(e: .convert(s, v.e), t: v.t.with(s))
    }

    func unifiedScalar(_ values: [Typed]) -> LoomShaderType.Scalar {
        let typed = values.filter { !$0.literal }
        let pool = typed.isEmpty ? values : typed
        if pool.contains(where: { $0.t.scalar == .float }) || values.contains(where: { $0.t.scalar == .float }) { return .float }
        if pool.contains(where: { $0.t.scalar == .uint }) { return .uint }
        return pool.first?.t.scalar ?? .float
    }

    static let binaryOps: [String: LoomShaderBinary] = [
        "+": .add, "-": .subtract, "*": .multiply, "/": .divide, "%": .remainder, "<": .less, "<=": .lessEqual, ">": .greater, ">=": .greaterEqual,
        "==": .equal, "!=": .notEqual, "&&": .and, "||": .or, "&": .bitAnd, "|": .bitOr, "^": .bitXor, "<<": .shiftLeft, ">>": .shiftRight,
    ]

    func binary(_ op: String, _ a: Typed, _ b: Typed, _ at: ShaderSyntax.Expr) throws -> Typed {
        guard let code = Self.binaryOps[op] else { throw fail("unknown operator \(op)", at) }
        let message = "\(op) does not apply to \(a.t) and \(b.t)"
        if code == .and || code == .or {
            guard a.t == .bool, b.t == .bool else { throw fail("\(op) takes bools; compare numbers with == or != first", at) }
            return Typed(e: .binary(code, a.e, b.e), t: .bool)
        }
        if code == .remainder, a.t.scalar == .float || b.t.scalar == .float { throw fail("% takes integers; use fmod(x, y) or mod(x, y) for floats", at) }
        guard a.t.scalar != .bool || code == .equal || code == .notEqual, b.t.scalar != .bool || code == .equal || code == .notEqual else { throw fail(message, at) }
        let s = a.t.scalar == .bool ? LoomShaderType.Scalar.bool : unifiedScalar([a, b])
        let x = reshape(a, s), y = reshape(b, s)
        let e = LoomShaderExpr.binary(code, x.e, y.e)
        let t = try infer(e, at, message)
        let literal = a.literal && b.literal && t.isScalar
        if literal, let folded = fold(code, x.e, y.e) { return Typed(e: folded, t: t, literal: true) }
        return Typed(e: e, t: t)
    }

    func fold(_ op: LoomShaderBinary, _ a: LoomShaderExpr, _ b: LoomShaderExpr) -> LoomShaderExpr? {
        switch (a, b) {
        case let (.float(x), .float(y)):
            let r: Float
            switch op {
            case .add: r = x + y
            case .subtract: r = x - y
            case .multiply: r = x * y
            case .divide: r = x / y
            default: return nil
            }
            return r.isFinite ? .float(r) : nil
        case let (.int(x), .int(y)):
            switch op {
            case .add: return x.addingReportingOverflow(y).overflow ? nil : .int(x + y)
            case .subtract: return x.subtractingReportingOverflow(y).overflow ? nil : .int(x - y)
            case .multiply: return x.multipliedReportingOverflow(by: y).overflow ? nil : .int(x * y)
            default: return nil
            }
        default: return nil
        }
    }

    mutating func expr(_ e: ShaderSyntax.Expr) throws -> Typed {
        switch e.kind {
        case let .int(v, unsigned):
            if unsigned { return Typed(e: .uint(UInt32(v)), t: .uint, literal: true) }
            if v <= UInt64(Int32.max) { return Typed(e: .int(Int32(v)), t: .int, literal: true) }
            return Typed(e: .uint(UInt32(v)), t: .uint, literal: true)
        case let .float(v):
            return Typed(e: .float(Float(v)), t: .float, literal: true)
        case let .name(n):
            switch n {
            case "true": return Typed(e: .bool(true), t: .bool)
            case "false": return Typed(e: .bool(false), t: .bool)
            case "M_PI_F", "M_PI_H": return Typed(e: .float(Float.pi), t: .float, literal: true)
            case "M_PI_2_F", "M_PI_2_H": return Typed(e: .float(Float.pi / 2), t: .float, literal: true)
            case "M_PI_4_F", "M_PI_4_H": return Typed(e: .float(Float.pi / 4), t: .float, literal: true)
            case "M_1_PI_F", "M_1_PI_H": return Typed(e: .float(1 / Float.pi), t: .float, literal: true)
            case "FLT_MAX", "HALF_MAX": return Typed(e: .float(n == "FLT_MAX" ? Float.greatestFiniteMagnitude : 65504), t: .float, literal: true)
            default: break
            }
            switch lookup(n) {
            case let .local(slot, t, _, _)?: return Typed(e: .local(slot), t: t)
            case let .global(i, t, _)?: return Typed(e: .global(i), t: t)
            case .handle?: throw fail("\(n) is not a value; read one of its fields, such as u.time", e)
            case nil:
                if n == "position" || n == "color" { throw fail("\(n) is a parameter of the entry; pass it to helper functions", e) }
                throw fail("unknown name \(n)", e)
            }
        case let .member(base, name):
            if case let .name(n) = base.kind, case let .handle(h)? = lookup(n) { return try field(h, name, e) }
            let b = try expr(base)
            guard b.t.isVector, let c = swizzle(name, size: b.t.size) else { throw fail(b.t.isScalar ? "a \(b.t) has no components" : "\(b.t) has no member \(name)", e) }
            return Typed(e: .swizzle(b.e, c), t: LoomShaderType(b.t.scalar, c.count))
        case let .index(base, i):
            let it = try expr(i)
            guard it.t.isInteger, it.t.isScalar else { throw fail("an index is an int", i) }
            if case let .member(h, "args") = base.kind, case let .name(n) = h.kind, case .handle(.uniforms)? = lookup(n) {
                return Typed(e: .argument(it.e), t: .float4)
            }
            let b = try expr(base)
            guard b.t.isArray || b.t.isVector || b.t.isMatrix else { throw fail("\(b.t) can't be indexed", e) }
            return Typed(e: .index(b.e, it.e), t: b.t.element)
        case let .method(base, name, args):
            guard case let .name(n) = base.kind, case let .handle(h)? = lookup(n) else {
                if case let .name(n) = base.kind, lookup(n) == nil { throw fail("unknown name \(n)", base) }
                throw fail("only inputs and layer have methods", e)
            }
            return try sample(h, name, args, e)
        case let .call(name, args):
            return try call(name, args, e)
        case let .unary(op, a):
            let v = try expr(a)
            switch op {
            case "-":
                guard v.t.isNumeric else { throw fail("- takes a number", e) }
                if v.t.scalar == .uint { throw fail("- does not apply to uint", e) }
                if case let .float(x) = v.e { return Typed(e: .float(-x), t: .float, literal: true) }
                if case let .int(x) = v.e, x != Int32.min { return Typed(e: .int(-x), t: .int, literal: true) }
                return Typed(e: .unary(.negate, v.e), t: v.t)
            case "!":
                guard v.t == .bool else { throw fail("! takes a bool", e) }
                return Typed(e: .unary(.not, v.e), t: .bool)
            default:
                guard v.t.isInteger else { throw fail("~ takes an integer", e) }
                return Typed(e: .unary(.bitNot, v.e), t: v.t)
            }
        case let .binary(op, a, b):
            return try binary(op, try expr(a), try expr(b), e)
        case let .ternary(c, a, b):
            let cond = try condition(c)
            let x = try expr(a), y = try expr(b)
            var t = x.t
            if x.t != y.t {
                if x.literal && !y.literal { t = y.t } else if !x.literal && y.literal { t = x.t } else if x.t.scalar == .float || y.t.scalar == .float { t = x.t.size >= y.t.size ? x.t.with(.float) : y.t.with(.float) }
            }
            return Typed(e: .select(cond, try coerce(x, to: t, a), try coerce(y, to: t, b)), t: t)
        case .list:
            throw fail("a { … } list initialises an array or a variable", e)
        }
    }

    func field(_ h: ShaderHandle, _ name: String, _ e: ShaderSyntax.Expr) throws -> Typed {
        let input: LoomShaderInput?
        switch (h, name) {
        case (.uniforms, "size"): input = .size
        case (.uniforms, "time"): input = .time
        case (.uniforms, "scale"): input = .scale
        case (.uniforms, "targetSize"): input = .targetSize
        case (.uniforms, "camera"): input = .camera
        case (.uniforms, "light"): input = .light
        case (.uniforms, "viewport"): input = .viewport
        case (.instance, "uv"): input = .instanceUV
        case (.instance, "cellUV"): input = .instanceCellUV
        case (.instance, "opacity"): input = .instanceOpacity
        case (.instance, "cell"): input = .instanceCell
        case (.instance, "index"): input = .instanceIndex
        case (.instance, "args"): input = .instanceArgs
        case (.instance, "cellRect"): input = .instanceCellRect
        case (.instance, "cellBox"): input = .instanceCellBox
        case (.surface, "world"): input = .surfaceWorld
        case (.surface, "normal"): input = .surfaceNormal
        case (.surface, "color"): input = .surfaceColor
        case (.surface, "view"): input = .surfaceView
        case (.surface, "screen"): input = .surfaceScreen
        case (.surface, "local"): input = .surfaceLocal
        case (.surface, "localNormal"): input = .surfaceLocalNormal
        case (.surface, "localView"): input = .surfaceLocalView
        case (.surface, "model"): input = .surfaceModel
        case (.uniforms, "args"): throw fail("read an argument as u.args[i]", e)
        default: input = nil
        }
        guard let input, input.available(in: kind) else { throw fail("\(name) is not available in a \(kind.rawValue) shader", e) }
        return Typed(e: .input(input), t: input.type)
    }

    mutating func sample(_ h: ShaderHandle, _ name: String, _ args: [ShaderSyntax.Expr], _ e: ShaderSyntax.Expr) throws -> Typed {
        let texture: LoomShaderImage
        switch (h, name) {
        case (.inputs, "sample0"): texture = .input0
        case (.inputs, "sample1"): texture = .input1
        case (.inputs, "source"): texture = .source
        case (.layer, "sample"): texture = .layer
        default: throw fail("unknown method \(name); inputs has sample0, sample1 and source, layer has sample", e)
        }
        guard texture.available(in: kind) else { throw fail("\(name) is not available in a \(kind.rawValue) shader", e) }
        let lodAllowed = texture == .input0 || texture == .input1
        guard args.count == 1 || lodAllowed && args.count == 2 else { throw fail(lodAllowed ? "\(name) takes a position and an optional level" : "\(name) takes a position", e) }
        let uv = try coerce(try expr(args[0]), to: .float2, args[0])
        let lod = args.count == 2 ? try coerce(try expr(args[1]), to: .float, args[1]) : nil
        return Typed(e: .sample(texture, uv, lod), t: .float4)
    }

    mutating func call(_ name: String, _ args: [ShaderSyntax.Expr], _ e: ShaderSyntax.Expr) throws -> Typed {
        if let t = ShaderTypes.named(name) { return try construct(t, args, e) }
        switch name {
        case "loom_color":
            guard args.count == 1 else { throw fail("loom_color takes one colour", e) }
            let c = try coerce(try expr(args[0]), to: .float4, args[0])
            let a = LoomShaderExpr.swizzle(c, [3])
            return Typed(e: .construct(.float4, [.binary(.multiply, .swizzle(c, [0, 1, 2]), a), a]), t: .float4)
        case "loom_arg":
            guard args.count == 3, case let .name(n) = args[0].kind, case .handle(.uniforms)? = lookup(n) else { throw fail("loom_arg takes u, an argument index and a fallback", e) }
            let i = try expr(args[1])
            guard i.t.isInteger, i.t.isScalar else { throw fail("an argument index is an int", args[1]) }
            let fallback = try coerce(try expr(args[2]), to: .float, args[2])
            let x = LoomShaderExpr.swizzle(.argument(i.e), [0])
            return Typed(e: .select(.binary(.notEqual, x, .float(0)), x, fallback), t: .float)
        case "select":
            guard args.count == 3 else { throw fail("select takes the value when false, the value when true and a bool", e) }
            let c = try condition(args[2])
            let a = try expr(args[0]), b = try expr(args[1])
            let t = a.literal ? b.t : a.t
            return Typed(e: .select(c, try coerce(b, to: t, args[1]), try coerce(a, to: t, args[0])), t: t)
        default:
            break
        }
        if let k = LoomShaderIntrinsic.byName[name] { return try intrinsic(k, args, e) }
        guard let sig = signatures[name] else {
            if name == "discard_fragment" { throw fail("discard_fragment is not part of Loom shaders; return a transparent colour", e) }
            throw fail("unknown function \(name)", e)
        }
        guard args.count == sig.parameters.count else { throw fail("\(name) takes \(sig.parameters.count) argument\(sig.parameters.count == 1 ? "" : "s")", e) }
        var values: [LoomShaderExpr] = []
        for (p, a) in zip(sig.parameters, args) {
            switch p {
            case let .handle(h):
                guard case let .name(n) = a.kind, case let .handle(given)? = lookup(n), given == h else { throw fail("this argument passes a Loom value through (u, inputs, layer, instance or surface)", a) }
            case let .value(t):
                values.append(try coerce(try expr(a), to: t, a))
            }
        }
        return Typed(e: .call(sig.index, values), t: sig.returns)
    }

    mutating func construct(_ t: LoomShaderType, _ args: [ShaderSyntax.Expr], _ e: ShaderSyntax.Expr) throws -> Typed {
        guard !args.isEmpty else { return Typed(e: zero(t), t: t) }
        let values = try args.map { try expr($0) }
        if values.count == 1 {
            let v = values[0]
            if v.t == t { return v }
            if v.t.isScalar, v.t.scalar != .bool || t.scalar == .bool {
                guard t.scalar != .bool || v.t.scalar == .bool else { throw fail("bool values come from comparisons", e) }
                let s = scalar(v, to: t.scalar)
                return Typed(e: t.isScalar ? s : .construct(t, [s]), t: t, literal: t.isScalar && v.literal)
            }
            if v.t.isVector, t.isVector, v.t.size == t.size, v.t.scalar != .bool, t.scalar != .bool { return Typed(e: .convert(t.scalar, v.e), t: t) }
        }
        guard !t.isScalar else { throw fail("\(t) takes one value", e) }
        var parts: [LoomShaderExpr] = []
        for (v, a) in zip(values, args) {
            guard !v.t.isArray, v.t.scalar != .bool || t.scalar == .bool, t.scalar != .bool || v.t.scalar == .bool else { throw fail("\(t) does not take \(v.t)", a) }
            if t.isMatrix && v.t.isVector { parts.append(v.t.scalar == .float ? v.e : .convert(.float, v.e)) } else if v.t.isScalar { parts.append(scalar(v, to: t.scalar)) } else if v.t.isVector, !t.isMatrix { parts.append(v.t.scalar == t.scalar ? v.e : .convert(t.scalar, v.e)) } else { throw fail("\(t) does not take \(v.t)", a) }
        }
        let c = LoomShaderExpr.construct(t, parts)
        return Typed(e: c, t: try infer(c, e, "\(t) needs \(t.isMatrix ? "\(t.columns) columns or \(t.components) numbers" : "\(t.size) components in all")"))
    }

    static let splatting: Set<LoomShaderIntrinsic> = [.min, .max, .clamp, .mix, .step, .smoothstep, .pow, .atan2, .fmod, .mod, .fma]

    mutating func intrinsic(_ k: LoomShaderIntrinsic, _ args: [ShaderSyntax.Expr], _ e: ShaderSyntax.Expr) throws -> Typed {
        guard args.count == k.arity else { throw fail("\(k.name) takes \(k.arity) argument\(k.arity == 1 ? "" : "s")", e) }
        let values = try args.map { try expr($0) }
        let integer = k.acceptsIntegers && values.allSatisfy { $0.t.scalar == .int || $0.t.scalar == .uint }
        let s: LoomShaderType.Scalar = integer ? unifiedScalar(values) : .float
        var shaped = values.map { reshape($0, s) }
        let wide = shaped.max(by: { $0.t.size < $1.t.size })?.t ?? .float
        if Self.splatting.contains(k), wide.isVector {
            shaped = shaped.map { $0.t.isScalar ? Typed(e: .construct(wide, [$0.e]), t: wide) : $0 }
        }
        let call = LoomShaderExpr.intrinsic(k, shaped.map(\.e))
        return Typed(e: call, t: try infer(call, e, "\(k.name) does not take \(values.map { $0.t.description }.joined(separator: ", "))"))
    }
}
