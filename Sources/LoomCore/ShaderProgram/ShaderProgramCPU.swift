import Foundation

typealias ShaderLanes = SIMD16<Float>
typealias ShaderIntLanes = SIMD16<Int32>
typealias ShaderLaneMask = SIMDMask<SIMD16<Int32>>

public final class LoomShaderMachine {
    public typealias Sampler = (LoomShaderImage, SIMD2<Float>, Float?) -> SIMD4<Float>

    typealias Code = (inout State) -> Void

    struct State {
        var f: [ShaderLanes] = []
        var i: [ShaderIntLanes] = []
        var live = ShaderLaneMask(repeating: true)
        var done = ShaderLaneMask(repeating: false)
        var broken = ShaderLaneMask(repeating: false)
    }

    final class SamplerBox {
        var sample: Sampler = { _, _, _ in .zero }
    }

    public static let lanes = 16
    public static let maxRegisters = 262_144
    static let maxLevels = 256
    private static let order = ShaderIntLanes(0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15)

    public let kind: LoomShaderKind
    private var state: State
    private let entry: Code
    private let result: Int
    private let inputs: [LoomShaderInput: Int]
    private let arguments: Int
    private let samplers = SamplerBox()

    public var sampler: Sampler {
        get { samplers.sample }
        set { samplers.sample = newValue }
    }

    public init(_ program: LoomShaderProgram) throws {
        var b = LoomShaderMachineBuilder(program: program, samplers: samplers)
        try b.build()
        kind = program.kind
        state = b.initial
        entry = b.entry
        result = b.result
        inputs = b.inputs
        arguments = b.arguments
    }

    public func set(_ input: LoomShaderInput, _ v: SIMD4<Float>) {
        guard let at = inputs[input] else { return }
        for k in 0 ..< min(4, input.type.components) { state.f[at + k] = ShaderLanes(repeating: v[k]) }
    }

    public func set(_ input: LoomShaderInput, _ values: [Float]) {
        guard let at = inputs[input] else { return }
        for k in 0 ..< min(values.count, input.type.components) { state.f[at + k] = ShaderLanes(repeating: values[k]) }
    }

    public func set(_ input: LoomShaderInput, lane: Int, _ v: SIMD4<Float>) {
        guard (0 ..< Self.lanes).contains(lane), let at = inputs[input] else { return }
        for k in 0 ..< min(4, input.type.components) { state.f[at + k][lane] = v[k] }
    }

    public func set(_ input: LoomShaderInput, _ x: SIMD16<Float>, _ y: SIMD16<Float>) {
        guard let at = inputs[input], input.type.components > 1 else { return }
        state.f[at] = x
        state.f[at + 1] = y
    }

    public func uses(_ input: LoomShaderInput) -> Bool { inputs[input] != nil }

    public func setArgument(_ index: Int, _ v: SIMD4<Float>) {
        guard (0 ..< 8).contains(index) else { return }
        for k in 0 ..< 4 { state.f[arguments + index * 4 + k] = ShaderLanes(repeating: v[k]) }
    }

    public func run(lanes count: Int) {
        state.live = Self.order .< Int32(clamping: count)
        state.done = ShaderLaneMask(repeating: false)
        state.broken = ShaderLaneMask(repeating: false)
        entry(&state)
    }

    public func color(_ lane: Int) -> SIMD4<Float> {
        if kind == .distortion { return SIMD4(state.f[result][lane], state.f[result + 1][lane], 0, 0) }
        return SIMD4(state.f[result][lane], state.f[result + 1][lane], state.f[result + 2][lane], state.f[result + 3][lane])
    }

    public func placed(_ lane: Int) -> [Float] {
        kind == .place ? (0 ..< 16).map { state.f[result + $0][lane] } : []
    }

    public func run() -> SIMD4<Float> {
        run(lanes: 1)
        return color(0)
    }

    public func place() -> [Float] {
        run(lanes: 1)
        return placed(0)
    }
}

@inline(__always) private func each(_ a: ShaderLanes, _ f: (Float) -> Float) -> ShaderLanes {
    var r = ShaderLanes()
    for l in 0 ..< 16 { r[l] = f(a[l]) }
    return r
}

@inline(__always) private func each(_ a: ShaderLanes, _ b: ShaderLanes, _ f: (Float, Float) -> Float) -> ShaderLanes {
    var r = ShaderLanes()
    for l in 0 ..< 16 { r[l] = f(a[l], b[l]) }
    return r
}

@inline(__always) private func each(_ a: ShaderIntLanes, _ b: ShaderIntLanes, _ f: (Int32, Int32) -> Int32) -> ShaderIntLanes {
    var r = ShaderIntLanes()
    for l in 0 ..< 16 { r[l] = f(a[l], b[l]) }
    return r
}

@inline(__always) private func least(_ a: ShaderLanes, _ b: ShaderLanes) -> ShaderLanes { a.replacing(with: b, where: b .< a) }
@inline(__always) private func most(_ a: ShaderLanes, _ b: ShaderLanes) -> ShaderLanes { a.replacing(with: b, where: b .>= a) }
@inline(__always) private func flag(_ m: ShaderLaneMask) -> ShaderIntLanes { ShaderIntLanes(repeating: 0).replacing(with: 1, where: m) }
@inline(__always) private func order(_ a: ShaderIntLanes, _ unsigned: Bool) -> ShaderIntLanes { unsigned ? a ^ Int32.min : a }

struct LoomShaderMachineBuilder {
    typealias Code = LoomShaderMachine.Code
    typealias State = LoomShaderMachine.State

    let program: LoomShaderProgram
    let samplers: LoomShaderMachine.SamplerBox
    var initial = State()
    var entry: Code = { _ in }
    var result = 0
    var inputs: [LoomShaderInput: Int] = [:]
    var arguments = 0
    var globals: [Int] = []
    var functions: [(locals: [Int], result: Int, body: Code)] = []
    var function: LoomShaderFunction?
    var functionIndex = 0
    var locals: [Int] = []
    var returnSlot = 0
    var level = 0
    var deepest = 0
    var levels: [Int] = []

    init(program: LoomShaderProgram, samplers: LoomShaderMachine.SamplerBox) {
        self.program = program
        self.samplers = samplers
    }

    func fail() -> LoomShaderProgramError { LoomShaderProgramError("shader program does not fit the CPU evaluator") }

    mutating func alloc(_ t: LoomShaderType) throws -> Int {
        let n = t.components
        guard initial.f.count + initial.i.count + n <= LoomShaderMachine.maxRegisters else { throw fail() }
        if t.scalar == .float {
            initial.f += Array(repeating: ShaderLanes(), count: n)
            return initial.f.count - n
        }
        initial.i += Array(repeating: ShaderIntLanes(), count: n)
        return initial.i.count - n
    }

    mutating func build() throws {
        try program.validate()
        arguments = try alloc(LoomShaderType(.float, 4, count: 8))
        for input in LoomShaderInput.allCases where input.available(in: program.kind) { inputs[input] = try alloc(input.type) }
        for (i, t) in program.globals.enumerated() {
            let at = try alloc(t), n = t.element.components
            globals.append(at)
            for (k, v) in program.globalValues[i].enumerated() {
                let (code, src) = try expr(v)
                code?(&initial)
                Self.move(&initial, t.scalar == .float, src, at + k * n, n)
            }
        }
        for (i, f) in program.functions.enumerated() {
            function = f
            functionIndex = i
            locals = try f.locals.map { try alloc($0) }
            returnSlot = try alloc(f.returns)
            deepest = 0
            let body = try block(f.body)
            guard deepest <= LoomShaderMachine.maxLevels else { throw fail() }
            levels.append(deepest)
            functions.append((locals, returnSlot, body))
        }
        let last = functions[functions.count - 1], clears = spans(program.entry, last.locals, last.result), body = last.body
        entry = { s in
            Self.clear(&s, clears)
            body(&s)
        }
        result = last.result
    }

    mutating func nested<T>(_ make: (inout Self) throws -> T) rethrows -> T {
        level += 1
        deepest = max(deepest, level)
        defer { level -= 1 }
        return try make(&self)
    }

    func type(_ e: LoomShaderExpr) -> LoomShaderType {
        (try? program.type(of: e, in: function, function: functionIndex)) ?? .float
    }

    @inline(__always) static func move(_ s: inout State, _ real: Bool, _ src: Int, _ dst: Int, _ n: Int) {
        if real {
            for k in 0 ..< n { s.f[dst + k] = s.f[src + k] }
        } else {
            for k in 0 ..< n { s.i[dst + k] = s.i[src + k] }
        }
    }

    @inline(__always) static func store(_ s: inout State, _ real: Bool, _ src: Int, _ dst: Int) {
        if real {
            s.f[dst] = s.f[dst].replacing(with: s.f[src], where: s.live)
        } else {
            s.i[dst] = s.i[dst].replacing(with: s.i[src], where: s.live)
        }
    }

    @inline(__always) static func clamped(_ v: ShaderIntLanes, _ count: Int, _ unsigned: Bool) -> ShaderIntLanes {
        let top = ShaderIntLanes(repeating: Int32(count - 1)), low = v .< 0
        return v.replacing(with: unsigned ? top : ShaderIntLanes(), where: low).replacing(with: top, where: v .> top)
    }

    static func constant(_ e: LoomShaderExpr, _ count: Int) -> Int? {
        switch e {
        case let .int(v): max(0, min(Int(v), count - 1))
        case let .uint(v): min(Int(v), count - 1)
        default: nil
        }
    }

    private func spans(_ f: LoomShaderFunction, _ locals: [Int], _ result: Int) -> [(real: Bool, at: Int, count: Int)] {
        zip(f.locals, locals).dropFirst(f.parameters).map { ($0.scalar == .float, $1, $0.components) } + [(f.returns.scalar == .float, result, f.returns.components)]
    }

    @inline(__always) static func clear(_ s: inout State, _ spans: [(real: Bool, at: Int, count: Int)]) {
        for c in spans {
            if c.real {
                for k in 0 ..< c.count { s.f[c.at + k] = ShaderLanes() }
            } else {
                for k in 0 ..< c.count { s.i[c.at + k] = ShaderIntLanes() }
            }
        }
    }

    mutating func block(_ body: [LoomShaderStmt]) throws -> Code {
        let parts = try nested { b in try body.map { s -> (Code, Bool) in
            if case .assign = s { return (try b.stmt(s), false) }
            return (try b.stmt(s), true)
        } }
        if parts.count == 1 { return parts[0].0 }
        return { s in
            for (code, stops) in parts {
                code(&s)
                if stops, !any(s.live) { return }
            }
        }
    }

    mutating func stmt(_ statement: LoomShaderStmt) throws -> Code {
        let none = ShaderLaneMask(repeating: false)
        switch statement {
        case let .assign(slot, path, e): return try assign(slot, path, e)
        case let .branch(c, a, b):
            let (code, at) = try expr(c)
            let yes = try block(a), no = b.isEmpty ? nil : try block(b)
            return { s in
                code?(&s)
                let before = s.live, on = before .& (s.i[at] .!= 0), off = before .& .!on
                var after = off
                if any(on) {
                    s.live = on
                    yes(&s)
                    after = s.live .| off
                }
                if let no, any(off) {
                    let kept = any(on) ? s.live : none
                    s.live = off
                    no(&s)
                    after = kept .| s.live
                }
                s.live = after
            }
        case let .loop(slot, start, count, step, body):
            let at = locals[slot], inner = try block(body)
            return { s in
                let before = s.live, broken = s.broken
                var active = before
                s.broken = none
                for k in 0 ..< count {
                    s.live = active
                    s.i[at] = s.i[at].replacing(with: start &+ Int32(k) &* step, where: active)
                    inner(&s)
                    active = active .& .!(s.broken .| s.done)
                    if !any(active) { break }
                }
                s.broken = broken
                s.live = before .& .!s.done
            }
        case let .result(e):
            guard let e else { return { s in
                s.done = s.done .| s.live
                s.live = none
            } }
            let (code, src) = try expr(e)
            let t = function!.returns, n = t.components, real = t.scalar == .float, dst = returnSlot
            return { s in
                code?(&s)
                for k in 0 ..< n { Self.store(&s, real, src + k, dst + k) }
                s.done = s.done .| s.live
                s.live = none
            }
        case .exit: return { s in
                s.broken = s.broken .| s.live
                s.live = none
            }
        case .skip: return { s in s.live = none }
        }
    }

    mutating func assign(_ slot: Int, _ path: [LoomShaderPathStep], _ e: LoomShaderExpr) throws -> Code {
        var t = function!.locals[slot], base = locals[slot], lanes: [Int]?
        var steps: [(index: Code?, at: Int, count: Int, width: Int, unsigned: Bool)] = []
        for step in path {
            switch step {
            case let .swizzle(c): lanes = c
            case let .index(i):
                let count = t.isArray ? t.count : t.isMatrix ? t.columns : t.size
                t = t.element
                if let k = Self.constant(i, count) {
                    base += k * t.components
                } else {
                    let (code, at) = try expr(i)
                    steps.append((code, at, count, t.components, type(i).scalar == .uint))
                }
            }
        }
        let value = type(e), n = value.components, real = value.scalar == .float
        var (code, src) = try expr(e)
        if lanes != nil, n > 1 {
            let from = src, to = try alloc(value), before = code
            code = { s in
                before?(&s)
                Self.move(&s, real, from, to, n)
            }
            src = to
        }
        let map = lanes ?? Array(0 ..< n), first = map[0], single = n == 1
        if steps.isEmpty {
            if single {
                return { s in
                    code?(&s)
                    Self.store(&s, real, src, base + first)
                }
            }
            return { s in
                code?(&s)
                for k in 0 ..< n { Self.store(&s, real, src + k, base + map[k]) }
            }
        }
        return { s in
            code?(&s)
            var offset = ShaderIntLanes(repeating: Int32(base))
            for step in steps {
                step.index?(&s)
                offset = offset &+ Self.clamped(s.i[step.at], step.count, step.unsigned) &* Int32(step.width)
            }
            for l in 0 ..< 16 where s.live[l] {
                let at = Int(offset[l])
                if real {
                    for k in 0 ..< n { s.f[at + map[k]][l] = s.f[src + k][l] }
                } else {
                    for k in 0 ..< n { s.i[at + map[k]][l] = s.i[src + k][l] }
                }
            }
        }
    }

    mutating func expr(_ e: LoomShaderExpr) throws -> (Code?, Int) { try nested { try $0.code(e) } }

    private mutating func leaf(_ v: Int32, _ t: LoomShaderType) throws -> (Code?, Int) {
        let at = try alloc(t)
        initial.i[at] = ShaderIntLanes(repeating: v)
        return (nil, at)
    }

    private func pick(_ code: Code?, _ index: Code?, _ at: Int, _ count: Int, _ unsigned: Bool, _ from: Int, _ to: Int, _ width: Int, _ real: Bool) -> Code {
        { s in
            code?(&s)
            index?(&s)
            let k = Self.clamped(s.i[at], count, unsigned)
            if all(k .== k[0]) { return Self.move(&s, real, from + Int(k[0]) * width, to, width) }
            for l in 0 ..< 16 {
                let src = from + Int(k[l]) * width
                if real {
                    for c in 0 ..< width { s.f[to + c][l] = s.f[src + c][l] }
                } else {
                    for c in 0 ..< width { s.i[to + c][l] = s.i[src + c][l] }
                }
            }
        }
    }

    private mutating func code(_ e: LoomShaderExpr) throws -> (Code?, Int) {
        switch e {
        case let .float(v):
            let at = try alloc(.float)
            initial.f[at] = ShaderLanes(repeating: v)
            return (nil, at)
        case let .int(v): return try leaf(v, .int)
        case let .uint(v): return try leaf(Int32(bitPattern: v), .uint)
        case let .bool(v): return try leaf(v ? 1 : 0, .bool)
        case let .local(slot): return (nil, locals[slot])
        case let .global(i): return (nil, globals[i])
        case let .input(i): return (nil, inputs[i] ?? 0)
        case let .argument(i):
            if let k = Self.constant(i, 8) { return (nil, arguments + k * 4) }
            let (code, at) = try expr(i), dst = try alloc(.float4)
            return (pick(nil, code, at, 8, type(i).scalar == .uint, arguments, dst, 4, true), dst)
        case let .unary(op, a):
            let t = type(a), n = t.components
            let (code, at) = try expr(a), dst = try alloc(t)
            func ints(_ f: @escaping (ShaderIntLanes) -> ShaderIntLanes) -> (Code?, Int) {
                ({ s in
                    code?(&s)
                    for k in 0 ..< n { s.i[dst + k] = f(s.i[at + k]) }
                }, dst)
            }
            switch (op, t.scalar) {
            case (.negate, .float):
                return ({ s in
                    code?(&s)
                    for k in 0 ..< n { s.f[dst + k] = ShaderLanes(repeating: -0.0) - s.f[at + k] }
                }, dst)
            case (.negate, _): return ints { ShaderIntLanes() &- $0 }
            case (.not, _): return ints { flag($0 .== 0) }
            case (.bitNot, _): return ints { ~$0 }
            }
        case let .binary(op, a, b): return try binary(op, a, b, type(e))
        case let .select(c, a, b):
            let (cc, ca) = try expr(c), (ac, aa) = try expr(a), (bc, ba) = try expr(b)
            let t = type(e), n = t.components, real = t.scalar == .float, dst = try alloc(t)
            return ({ s in
                cc?(&s)
                let before = s.live, choice = s.i[ca] .!= 0, on = before .& choice, off = before .& .!choice
                let yes = any(on), no = any(off)
                if yes, let ac {
                    s.live = on
                    ac(&s)
                }
                if no, let bc {
                    s.live = off
                    bc(&s)
                }
                s.live = before
                if !no { return Self.move(&s, real, aa, dst, n) }
                if !yes { return Self.move(&s, real, ba, dst, n) }
                if real {
                    for k in 0 ..< n { s.f[dst + k] = s.f[ba + k].replacing(with: s.f[aa + k], where: choice) }
                } else {
                    for k in 0 ..< n { s.i[dst + k] = s.i[ba + k].replacing(with: s.i[aa + k], where: choice) }
                }
            }, dst)
        case let .call(f, args): return try call(f, args)
        case let .intrinsic(k, args): return try intrinsic(k, args, type(e))
        case let .construct(t, args): return try construct(t, args)
        case let .convert(to, a):
            let from = type(a), n = from.components
            if (from.scalar == .float) == (to == .float) { return try expr(a) }
            let (code, at) = try expr(a), dst = try alloc(from.with(to))
            if to == .float {
                let unsigned = from.scalar == .uint
                return ({ s in
                    code?(&s)
                    for k in 0 ..< n {
                        let v = s.i[at + k]
                        var r = ShaderLanes()
                        for l in 0 ..< 16 { r[l] = unsigned ? Float(UInt32(bitPattern: v[l])) : Float(v[l]) }
                        s.f[dst + k] = r
                    }
                }, dst)
            }
            let unsigned = to == .uint
            return ({ s in
                code?(&s)
                for k in 0 ..< n {
                    let v = s.f[at + k]
                    var r = ShaderIntLanes()
                    for l in 0 ..< 16 {
                        let x = v[l]
                        r[l] = x.isNaN ? 0 : unsigned ? Int32(bitPattern: UInt32(max(0, min(4_294_967_040, x)))) : Int32(max(-2_147_483_648, min(2_147_483_520, x)))
                    }
                    s.i[dst + k] = r
                }
            }, dst)
        case let .swizzle(a, c):
            let t = type(a), (code, at) = try expr(a)
            if zip(c, c.dropFirst()).allSatisfy({ $1 == $0 + 1 }) { return (code, at + c[0]) }
            let dst = try alloc(LoomShaderType(t.scalar, c.count)), real = t.scalar == .float
            return ({ s in
                code?(&s)
                for k in 0 ..< c.count { Self.move(&s, real, at + c[k], dst + k, 1) }
            }, dst)
        case let .index(a, i):
            let t = type(a), (ac, aa) = try expr(a)
            let count = t.isArray ? t.count : t.isMatrix ? t.columns : t.size, width = t.element.components
            if let k = Self.constant(i, count) { return (ac, aa + k * width) }
            let (ic, ia) = try expr(i), dst = try alloc(t.element)
            return (pick(ac, ic, ia, count, type(i).scalar == .uint, aa, dst, width, t.scalar == .float), dst)
        case let .sample(texture, uv, lod):
            let (uc, ua) = try expr(uv)
            var lc: Code?
            var la = -1
            if let lod { (lc, la) = try expr(lod) }
            let dst = try alloc(.float4), box = samplers
            return ({ s in
                uc?(&s)
                lc?(&s)
                for l in 0 ..< 16 where s.live[l] {
                    let v = box.sample(texture, SIMD2(s.f[ua][l], s.f[ua + 1][l]), la >= 0 ? s.f[la][l] : nil)
                    for c in 0 ..< 4 { s.f[dst + c][l] = v[c] }
                }
            }, dst)
        }
    }

    private mutating func call(_ f: Int, _ args: [LoomShaderExpr]) throws -> (Code?, Int) {
        let callee = functions[f], source = program.functions[f]
        deepest = max(deepest, level + levels[f])
        var codes: [Code] = [], moves: [(real: Bool, from: Int, to: Int, count: Int)] = []
        for (i, a) in args.enumerated() {
            let (code, at) = try expr(a), t = source.locals[i]
            if let code { codes.append(code) }
            moves.append((t.scalar == .float, at, callee.locals[i], t.components))
        }
        let clears = spans(source, callee.locals, callee.result)
        let body = callee.body, src = callee.result, n = source.returns.components, real = source.returns.scalar == .float, dst = try alloc(source.returns)
        return ({ s in
            for code in codes { code(&s) }
            for m in moves { Self.move(&s, m.real, m.from, m.to, m.count) }
            Self.clear(&s, clears)
            let live = s.live, done = s.done, broken = s.broken
            s.done = ShaderLaneMask(repeating: false)
            body(&s)
            s.live = live
            s.done = done
            s.broken = broken
            Self.move(&s, real, src, dst, n)
        }, dst)
    }

    private mutating func construct(_ t: LoomShaderType, _ args: [LoomShaderExpr]) throws -> (Code?, Int) {
        let dst = try alloc(t), real = t.scalar == .float, total = t.components
        var codes: [Code] = [], moves: [(from: Int, to: Int)] = []
        for a in args {
            let (code, at) = try expr(a)
            if let code { codes.append(code) }
            for k in 0 ..< type(a).components { moves.append((at + k, dst + moves.count)) }
        }
        if moves.count == 1 {
            let from = moves[0].from
            if t.isMatrix {
                let diagonal = t.size + 1
                return ({ s in
                    for code in codes { code(&s) }
                    for k in 0 ..< total { s.f[dst + k] = k % diagonal == 0 ? s.f[from] : ShaderLanes() }
                }, dst)
            }
            moves = (0 ..< total).map { (from, dst + $0) }
        }
        return ({ s in
            for code in codes { code(&s) }
            if real {
                for m in moves { s.f[m.to] = s.f[m.from] }
            } else {
                for m in moves { s.i[m.to] = s.i[m.from] }
            }
        }, dst)
    }

    mutating func binary(_ op: LoomShaderBinary, _ a: LoomShaderExpr, _ b: LoomShaderExpr, _ t: LoomShaderType) throws -> (Code?, Int) {
        let at = type(a), bt = type(b)
        let (ac, aa) = try expr(a), (bc, ba) = try expr(b), dst = try alloc(t)
        if op == .multiply, at.isMatrix || bt.isMatrix, !(at.isScalar || bt.isScalar) {
            let rows = at.isMatrix ? at.size : 1, inner = at.isMatrix ? at.columns : at.size, columns = bt.isMatrix ? bt.columns : 1
            return ({ s in
                ac?(&s)
                bc?(&s)
                for c in 0 ..< columns {
                    for row in 0 ..< rows {
                        var sum = ShaderLanes()
                        for k in 0 ..< inner { sum += s.f[aa + k * rows + row] * s.f[ba + c * inner + k] }
                        s.f[dst + c * rows + row] = sum
                    }
                }
            }, dst)
        }
        if op == .and || op == .or {
            let isAnd = op == .and
            return ({ s in
                ac?(&s)
                let before = s.live, first = s.i[aa] .!= 0, wants = before .& (isAnd ? first : .!first)
                if any(wants), let bc {
                    s.live = wants
                    bc(&s)
                    s.live = before
                }
                s.i[dst] = flag(isAnd ? wants .& (s.i[ba] .!= 0) : first .| (wants .& (s.i[ba] .!= 0)))
            }, dst)
        }
        let n = max(at.components, bt.components), sa = at.components == 1 ? 0 : 1, sb = bt.components == 1 ? 0 : 1
        let unsigned = at.scalar != .int
        @inline(__always) func real(_ f: @escaping (ShaderLanes, ShaderLanes) -> ShaderLanes) -> (Code?, Int) {
            if n == 1 {
                return ({ s in
                    ac?(&s)
                    bc?(&s)
                    s.f[dst] = f(s.f[aa], s.f[ba])
                }, dst)
            }
            return ({ s in
                ac?(&s)
                bc?(&s)
                for k in 0 ..< n { s.f[dst + k] = f(s.f[aa + k * sa], s.f[ba + k * sb]) }
            }, dst)
        }
        @inline(__always) func ints(_ f: @escaping (ShaderIntLanes, ShaderIntLanes) -> ShaderIntLanes) -> (Code?, Int) {
            ({ s in
                ac?(&s)
                bc?(&s)
                for k in 0 ..< n { s.i[dst + k] = f(s.i[aa + k * sa], s.i[ba + k * sb]) }
            }, dst)
        }
        @inline(__always) func compare(_ f: @escaping (ShaderLanes, ShaderLanes) -> ShaderLaneMask) -> (Code?, Int) {
            ({ s in
                ac?(&s)
                bc?(&s)
                s.i[dst] = flag(f(s.f[aa], s.f[ba]))
            }, dst)
        }
        func uint(_ v: Int32) -> UInt32 { UInt32(bitPattern: v) }
        switch (op, at.scalar) {
        case (.add, .float): return real { $0 + $1 }
        case (.subtract, .float): return real { $0 - $1 }
        case (.multiply, .float): return real { $0 * $1 }
        case (.divide, .float): return real { $0 / $1 }
        case (.less, .float): return compare { $0 .< $1 }
        case (.lessEqual, .float): return compare { $0 .<= $1 }
        case (.greater, .float): return compare { $0 .> $1 }
        case (.greaterEqual, .float): return compare { $0 .>= $1 }
        case (.equal, .float): return compare { $0 .== $1 }
        case (.notEqual, .float): return compare { $0 .!= $1 }
        case (.add, _): return ints { $0 &+ $1 }
        case (.subtract, _): return ints { $0 &- $1 }
        case (.multiply, _): return ints { $0 &* $1 }
        case (.divide, .int): return ints { each($0, $1) { $1 == 0 || $1 == -1 && $0 == .min ? $0 : $0 / $1 } }
        case (.divide, _): return ints { each($0, $1) { $1 == 0 ? $0 : Int32(bitPattern: uint($0) / uint($1)) } }
        case (.remainder, .int): return ints { each($0, $1) { $1 == 0 || $1 == -1 ? 0 : $0 % $1 } }
        case (.remainder, _): return ints { each($0, $1) { $1 == 0 ? 0 : Int32(bitPattern: uint($0) % uint($1)) } }
        case (.less, _): return ints { flag(order($0, unsigned) .< order($1, unsigned)) }
        case (.lessEqual, _): return ints { flag(order($0, unsigned) .<= order($1, unsigned)) }
        case (.greater, _): return ints { flag(order($0, unsigned) .> order($1, unsigned)) }
        case (.greaterEqual, _): return ints { flag(order($0, unsigned) .>= order($1, unsigned)) }
        case (.equal, _): return ints { flag($0 .== $1) }
        case (.notEqual, _): return ints { flag($0 .!= $1) }
        case (.bitAnd, _): return ints { $0 & $1 }
        case (.bitOr, _): return ints { $0 | $1 }
        case (.bitXor, _): return ints { $0 ^ $1 }
        case (.shiftLeft, _): return ints { $0 &<< $1 }
        case (.shiftRight, .int): return ints { $0 &>> $1 }
        case (.shiftRight, _): return ints { each($0, $1) { Int32(bitPattern: uint($0) >> (uint($1) & 31)) } }
        case (.and, _), (.or, _): throw fail()
        }
    }

    mutating func intrinsic(_ k: LoomShaderIntrinsic, _ args: [LoomShaderExpr], _ t: LoomShaderType) throws -> (Code?, Int) {
        var codes: [Code] = []
        var at: [Int] = []
        for a in args {
            let (c, o) = try expr(a)
            if let c { codes.append(c) }
            at.append(o)
        }
        let first = type(args[0]), n = first.components, dst = try alloc(t)
        let a = at[0], b = at.count > 1 ? at[1] : 0, c = at.count > 2 ? at[2] : 0
        @inline(__always) func run(_ body: @escaping Code) -> (Code?, Int) {
            ({ s in
                for code in codes { code(&s) }
                body(&s)
            }, dst)
        }
        if first.scalar != .float {
            let unsigned = first.scalar == .uint
            func less(_ x: Int32, _ y: Int32) -> Bool { unsigned ? UInt32(bitPattern: x) < UInt32(bitPattern: y) : x < y }
            switch k {
            case .abs: return run { s in for i in 0 ..< n { s.i[dst + i] = unsigned ? s.i[a + i] : each(s.i[a + i], s.i[a + i]) { x, _ in x < 0 ? 0 &- x : x } } }
            case .min: return run { s in for i in 0 ..< n { s.i[dst + i] = each(s.i[a + i], s.i[b + i]) { less($0, $1) ? $0 : $1 } } }
            case .max: return run { s in for i in 0 ..< n { s.i[dst + i] = each(s.i[a + i], s.i[b + i]) { less($1, $0) ? $0 : $1 } } }
            case .clamp: return run { s in
                    for i in 0 ..< n {
                        let low = each(s.i[a + i], s.i[b + i]) { less($1, $0) ? $0 : $1 }
                        s.i[dst + i] = each(low, s.i[c + i]) { less($1, $0) ? $1 : $0 }
                    }
                }
            default: throw fail()
            }
        }
        @inline(__always) func map1(_ f: @escaping (ShaderLanes) -> ShaderLanes) -> (Code?, Int) { run { s in for i in 0 ..< n { s.f[dst + i] = f(s.f[a + i]) } } }
        @inline(__always) func map2(_ f: @escaping (ShaderLanes, ShaderLanes) -> ShaderLanes) -> (Code?, Int) {
            run { s in for i in 0 ..< n { s.f[dst + i] = f(s.f[a + i], s.f[b + i]) } }
        }
        @inline(__always) func map3(_ f: @escaping (ShaderLanes, ShaderLanes, ShaderLanes) -> ShaderLanes) -> (Code?, Int) {
            run { s in for i in 0 ..< n { s.f[dst + i] = f(s.f[a + i], s.f[b + i], s.f[c + i]) } }
        }
        @inline(__always) func dot(_ s: State, _ x: Int, _ y: Int) -> ShaderLanes {
            var sum = ShaderLanes()
            for i in 0 ..< n { sum += s.f[x + i] * s.f[y + i] }
            return sum
        }
        let zero = ShaderLanes(), one = ShaderLanes(repeating: 1)
        switch k {
        case .abs: return map1 { each($0) { abs($0) } }
        case .min: return map2 { least($0, $1) }
        case .max: return map2 { most($0, $1) }
        case .clamp: return map3 { least(most($0, $1), $2) }
        case .sign: return map1 { zero.replacing(with: 1, where: $0 .> 0).replacing(with: -1, where: $0 .< 0) }
        case .floor: return map1 { $0.rounded(.down) }
        case .ceil: return map1 { $0.rounded(.up) }
        case .round: return map1 { $0.rounded(.toNearestOrAwayFromZero) }
        case .trunc: return map1 { $0.rounded(.towardZero) }
        case .fract: return map1 { $0 - $0.rounded(.down) }
        case .sqrt: return map1 { $0.squareRoot() }
        case .rsqrt: return map1 { one / $0.squareRoot() }
        case .exp: return map1 { each($0) { Foundation.exp($0) } }
        case .exp2: return map1 { each($0) { Foundation.exp2($0) } }
        case .log: return map1 { each($0) { Foundation.log($0) } }
        case .log2: return map1 { each($0) { Foundation.log2($0) } }
        case .sin: return map1 { each($0) { Foundation.sin($0) } }
        case .cos: return map1 { each($0) { Foundation.cos($0) } }
        case .tan: return map1 { each($0) { Foundation.tan($0) } }
        case .asin: return map1 { each($0) { Foundation.asin($0) } }
        case .acos: return map1 { each($0) { Foundation.acos($0) } }
        case .atan: return map1 { each($0) { Foundation.atan($0) } }
        case .sinh: return map1 { each($0) { Foundation.sinh($0) } }
        case .cosh: return map1 { each($0) { Foundation.cosh($0) } }
        case .tanh: return map1 { each($0) { Foundation.tanh($0) } }
        case .saturate: return map1 { least(most($0, zero), one) }
        case .radians: return map1 { $0 * 0.017453292 }
        case .degrees: return map1 { $0 * 57.29578 }
        case .fwidth, .dfdx, .dfdy: return map1 { _ in zero }
        case .pow: return map2 { each($0, $1) { Foundation.pow($0, $1) } }
        case .atan2: return map2 { each($0, $1) { Foundation.atan2($0, $1) } }
        case .fmod: return map2 { $0 - $1 * ($0 / $1).rounded(.towardZero) }
        case .mod: return map2 { $0 - $1 * ($0 / $1).rounded(.down) }
        case .step: return map2 { one.replacing(with: 0, where: $1 .< $0) }
        case .mix: return map3 { $0 + ($1 - $0) * $2 }
        case .fma: return map3 { $0 * $1 + $2 }
        case .smoothstep: return map3 { e0, e1, x in
                let v = least(most((x - e0) / (e1 - e0), zero), one)
                return v * v * (3 - 2 * v)
            }
        case .length: return run { s in s.f[dst] = dot(s, a, a).squareRoot() }
        case .dot: return run { s in s.f[dst] = dot(s, a, b) }
        case .distance: return run { s in
                var sum = ShaderLanes()
                for i in 0 ..< n {
                    let d = s.f[a + i] - s.f[b + i]
                    sum += d * d
                }
                s.f[dst] = sum.squareRoot()
            }
        case .normalize: return run { s in
                let l = one / dot(s, a, a).squareRoot()
                for i in 0 ..< n { s.f[dst + i] = s.f[a + i] * l }
            }
        case .cross: return run { s in
                let x0 = s.f[a], y0 = s.f[a + 1], z0 = s.f[a + 2], x1 = s.f[b], y1 = s.f[b + 1], z1 = s.f[b + 2]
                s.f[dst] = y0 * z1 - z0 * y1
                s.f[dst + 1] = z0 * x1 - x0 * z1
                s.f[dst + 2] = x0 * y1 - y0 * x1
            }
        case .reflect: return run { s in
                let d = 2 * dot(s, b, a)
                for i in 0 ..< n { s.f[dst + i] = s.f[a + i] - d * s.f[b + i] }
            }
        case .faceforward: return run { s in
                let flip = ShaderLanes(repeating: -1).replacing(with: 1, where: dot(s, c, b) .< 0)
                for i in 0 ..< n { s.f[dst + i] = s.f[a + i] * flip }
            }
        case .refract: return run { s in
                let eta = s.f[c], d = dot(s, b, a), rest = one - eta * eta * (one - d * d), slope = eta * d + rest.squareRoot()
                for i in 0 ..< n { s.f[dst + i] = (eta * s.f[a + i] - slope * s.f[b + i]).replacing(with: 0, where: rest .< 0) }
            }
        case .transpose:
            let size = first.size
            return run { s in
                for col in 0 ..< size { for row in 0 ..< size { s.f[dst + row * size + col] = s.f[a + col * size + row] } }
            }
        case .determinant:
            let size = first.size
            return run { s in
                func m(_ col: Int, _ row: Int) -> ShaderLanes { s.f[a + col * size + row] }
                func minor(_ c: (Int, Int, Int), _ r: (Int, Int, Int)) -> ShaderLanes {
                    let x = m(c.0, r.0) * (m(c.1, r.1) * m(c.2, r.2) - m(c.2, r.1) * m(c.1, r.2))
                    let y = m(c.1, r.0) * (m(c.0, r.1) * m(c.2, r.2) - m(c.2, r.1) * m(c.0, r.2))
                    let z = m(c.2, r.0) * (m(c.0, r.1) * m(c.1, r.2) - m(c.1, r.1) * m(c.0, r.2))
                    return x - y + z
                }
                switch size {
                case 2: s.f[dst] = m(0, 0) * m(1, 1) - m(1, 0) * m(0, 1)
                case 3: s.f[dst] = minor((0, 1, 2), (0, 1, 2))
                default:
                    var sum = ShaderLanes()
                    for j in 0 ..< 4 {
                        let r = [0, 1, 2, 3].filter { $0 != j }, part = m(0, j) * (j % 2 == 0 ? 1 : -1) * minor((1, 2, 3), (r[0], r[1], r[2]))
                        sum += part
                    }
                    s.f[dst] = sum
                }
            }
        }
    }
}
