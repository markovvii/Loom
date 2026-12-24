import Foundation

public final class LoomShaderMachine {
    public typealias Sampler = (LoomShaderImage, SIMD2<Float>, Float?) -> SIMD4<Float>

    typealias Code = (inout [Float]) -> Void
    typealias Block = (inout [Float]) -> Flow

    enum Flow {
        case next, exit, skip, done
    }

    final class SamplerBox {
        var sample: Sampler = { _, _, _ in .zero }
    }

    public static let maxRegisters = 262_144

    public let kind: LoomShaderKind
    var registers: [Float]
    private let entry: Block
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
        registers = b.initial
        entry = b.entry
        result = b.result
        inputs = b.inputs
        arguments = b.arguments
    }

    public func set(_ input: LoomShaderInput, _ v: SIMD4<Float>) {
        guard let at = inputs[input] else { return }
        for k in 0 ..< min(4, input.type.components) { registers[at + k] = v[k] }
    }

    public func set(_ input: LoomShaderInput, _ values: [Float]) {
        guard let at = inputs[input] else { return }
        for k in 0 ..< min(values.count, input.type.components) { registers[at + k] = values[k] }
    }

    public func uses(_ input: LoomShaderInput) -> Bool { inputs[input] != nil }

    public func setArgument(_ index: Int, _ v: SIMD4<Float>) {
        guard (0 ..< 8).contains(index) else { return }
        for k in 0 ..< 4 { registers[arguments + index * 4 + k] = v[k] }
    }

    public func place() -> [Float] {
        _ = entry(&registers)
        guard kind == .place else { return [] }
        return Array(registers[result ..< result + 16])
    }

    public func run() -> SIMD4<Float> {
        _ = entry(&registers)
        let r = registers
        if kind == .distortion { return SIMD4(r[result], r[result + 1], 0, 0) }
        return SIMD4(r[result], r[result + 1], r[result + 2], r[result + 3])
    }
}

private func bits(_ v: Int32) -> Float { Float(bitPattern: UInt32(bitPattern: v)) }
private func bits(_ v: UInt32) -> Float { Float(bitPattern: v) }
private func int(_ f: Float) -> Int32 { Int32(bitPattern: f.bitPattern) }
private func uint(_ f: Float) -> UInt32 { f.bitPattern }

struct LoomShaderMachineBuilder {
    typealias Code = LoomShaderMachine.Code
    typealias Block = LoomShaderMachine.Block
    typealias Flow = LoomShaderMachine.Flow

    let program: LoomShaderProgram
    let samplers: LoomShaderMachine.SamplerBox
    var initial: [Float] = []
    var entry: Block = { _ in .done }
    var result = 0
    var inputs: [LoomShaderInput: Int] = [:]
    var arguments = 0
    var globals: [Int] = []
    var functions: [(locals: [Int], result: Int, body: Block)] = []
    var function: LoomShaderFunction?
    var functionIndex = 0
    var locals: [Int] = []
    var returnSlot = 0

    init(program: LoomShaderProgram, samplers: LoomShaderMachine.SamplerBox) {
        self.program = program
        self.samplers = samplers
    }

    func fail() -> LoomShaderProgramError { LoomShaderProgramError("shader program does not fit the CPU evaluator") }

    mutating func alloc(_ n: Int) throws -> Int {
        let at = initial.count
        guard at + n <= LoomShaderMachine.maxRegisters else { throw fail() }
        initial += Array(repeating: 0, count: n)
        return at
    }

    mutating func build() throws {
        try program.validate()
        arguments = try alloc(32)
        for input in LoomShaderInput.allCases where input.available(in: program.kind) {
            inputs[input] = try alloc(input.type.components)
        }
        for (i, t) in program.globals.enumerated() {
            let at = try alloc(t.components)
            globals.append(at)
            var offset = at
            for v in program.globalValues[i] {
                let n = t.element.components
                try constant(v, into: offset, n)
                offset += n
            }
        }
        for (i, f) in program.functions.enumerated() {
            function = f
            functionIndex = i
            locals = try f.locals.map { try alloc($0.components) }
            returnSlot = try alloc(f.returns.components)
            let body = try block(f.body)
            functions.append((locals, returnSlot, body))
        }
        entry = functions[functions.count - 1].body
        result = functions[functions.count - 1].result
    }

    mutating func constant(_ e: LoomShaderExpr, into at: Int, _ n: Int) throws {
        let (code, src) = try expr(e)
        var r = initial
        code?(&r)
        for k in 0 ..< n { r[at + k] = r[src + k] }
        initial = r
    }

    func type(_ e: LoomShaderExpr) -> LoomShaderType {
        (try? program.type(of: e, in: function, function: functionIndex)) ?? .float
    }

    mutating func block(_ body: [LoomShaderStmt]) throws -> Block {
        let parts = try body.map { try stmt($0) }
        if parts.count == 1 { return parts[0] }
        return { r in
            for p in parts {
                let f = p(&r)
                if case .next = f { continue }
                return f
            }
            return .next
        }
    }

    mutating func stmt(_ s: LoomShaderStmt) throws -> Block {
        switch s {
        case let .assign(slot, path, e):
            var t = function!.locals[slot]
            let base = locals[slot]
            var steps: [(index: Code?, at: Int, count: Int, width: Int)] = []
            var lanes: [Int]?
            for step in path {
                switch step {
                case let .swizzle(c): lanes = c
                case let .index(i):
                    let (code, at) = try expr(i)
                    let count = t.isArray ? t.count : t.isMatrix ? t.columns : t.size
                    t = t.element
                    steps.append((code, at, count, t.components))
                }
            }
            let (code, src) = try expr(e)
            let n = type(e).components
            let indexTypes = path.compactMap { step -> Bool? in
                if case let .index(i) = step { return type(i).scalar == .uint }
                return nil
            }
            let map = lanes ?? Array(0 ..< n)
            return { r in
                code?(&r)
                var offset = base
                for (k, step) in steps.enumerated() {
                    step.index?(&r)
                    let raw = indexTypes[k] ? Int(min(uint(r[step.at]), UInt32(step.count - 1))) : Int(max(0, min(int(r[step.at]), Int32(step.count - 1))))
                    offset += raw * step.width
                }
                if map.count == 1 {
                    r[offset + map[0]] = r[src]
                } else {
                    var tmp = SIMD16<Float>()
                    for k in 0 ..< min(n, 16) { tmp[k] = r[src + k] }
                    if n <= 16 {
                        for (k, lane) in map.enumerated() { r[offset + lane] = tmp[k] }
                    } else {
                        for k in 0 ..< n { r[offset + k] = r[src + k] }
                    }
                }
                return .next
            }
        case let .branch(c, a, b):
            let (code, at) = try expr(c)
            let yes = try block(a), no = try block(b)
            return { r in
                code?(&r)
                return r[at] != 0 ? yes(&r) : no(&r)
            }
        case let .loop(slot, start, count, step, body):
            let at = locals[slot]
            let unsigned = function!.locals[slot] == .uint
            let inner = try block(body)
            return { r in
                for k in 0 ..< count {
                    let v = start &+ Int32(k) &* step
                    r[at] = unsigned ? bits(UInt32(bitPattern: v)) : bits(v)
                    switch inner(&r) {
                    case .exit: return .next
                    case .done: return .done
                    default: continue
                    }
                }
                return .next
            }
        case let .result(e):
            guard let e else { return { _ in .done } }
            let (code, src) = try expr(e)
            let n = function!.returns.components
            let dst = returnSlot
            return { r in
                code?(&r)
                for k in 0 ..< n { r[dst + k] = r[src + k] }
                return .done
            }
        case .exit: return { _ in .exit }
        case .skip: return { _ in .skip }
        }
    }

    mutating func expr(_ e: LoomShaderExpr) throws -> (Code?, Int) {
        switch e {
        case let .float(v):
            let at = try alloc(1)
            initial[at] = v
            return (nil, at)
        case let .int(v):
            let at = try alloc(1)
            initial[at] = bits(v)
            return (nil, at)
        case let .uint(v):
            let at = try alloc(1)
            initial[at] = bits(v)
            return (nil, at)
        case let .bool(v):
            let at = try alloc(1)
            initial[at] = v ? 1 : 0
            return (nil, at)
        case let .local(slot): return (nil, locals[slot])
        case let .global(i): return (nil, globals[i])
        case let .input(i): return (nil, inputs[i] ?? 0)
        case let .argument(i):
            let (code, at) = try expr(i)
            let unsigned = type(i).scalar == .uint
            let dst = try alloc(4), base = arguments
            return ({ r in
                code?(&r)
                let k = unsigned ? Int(min(uint(r[at]), 7)) : Int(max(0, min(int(r[at]), 7)))
                for c in 0 ..< 4 { r[dst + c] = r[base + k * 4 + c] }
            }, dst)
        case let .unary(op, a):
            let t = type(a)
            let (code, at) = try expr(a)
            let n = t.components, dst = try alloc(n)
            let f: (Float) -> Float
            switch (op, t.scalar) {
            case (.negate, .float): f = { -$0 }
            case (.negate, _): f = { bits(0 &- int($0)) }
            case (.not, _): f = { $0 == 0 ? 1 : 0 }
            case (.bitNot, _): f = { bits(~uint($0)) }
            }
            return ({ r in
                code?(&r)
                for k in 0 ..< n { r[dst + k] = f(r[at + k]) }
            }, dst)
        case let .binary(op, a, b): return try binary(op, a, b, type(e))
        case let .select(c, a, b):
            let (cc, ca) = try expr(c), (ac, aa) = try expr(a), (bc, ba) = try expr(b)
            let n = type(e).components, dst = try alloc(n)
            return ({ r in
                cc?(&r)
                let src: Int
                if r[ca] != 0 {
                    ac?(&r)
                    src = aa
                } else {
                    bc?(&r)
                    src = ba
                }
                for k in 0 ..< n { r[dst + k] = r[src + k] }
            }, dst)
        case let .call(f, args):
            let callee = functions[f]
            var codes: [(Code?, Int, Int, Int)] = []
            for (i, a) in args.enumerated() {
                let (code, at) = try expr(a)
                codes.append((code, at, callee.locals[i], program.functions[f].locals[i].components))
            }
            let body = callee.body, src = callee.result, n = program.functions[f].returns.components
            let dst = try alloc(n)
            let zeroLocals = (args.count ..< program.functions[f].locals.count).map { (callee.locals[$0], program.functions[f].locals[$0].components) }
            let width = codes.reduce(0) { $0 + $1.3 }
            let stage = try alloc(width)
            return ({ r in
                var o = stage
                for (code, at, _, w) in codes {
                    code?(&r)
                    for k in 0 ..< w { r[o + k] = r[at + k] }
                    o += w
                }
                o = stage
                for (_, _, slot, w) in codes {
                    for k in 0 ..< w { r[slot + k] = r[o + k] }
                    o += w
                }
                for (slot, w) in zeroLocals { for k in 0 ..< w { r[slot + k] = 0 } }
                for k in 0 ..< n { r[src + k] = 0 }
                _ = body(&r)
                for k in 0 ..< n { r[dst + k] = r[src + k] }
            }, dst)
        case let .intrinsic(k, args): return try intrinsic(k, args, type(e))
        case let .construct(t, args):
            let dst = try alloc(t.components)
            var parts: [(Code?, Int, Int)] = []
            for a in args {
                let (code, at) = try expr(a)
                parts.append((code, at, type(a).components))
            }
            let total = t.components
            if args.count == 1, parts[0].2 == 1 {
                let (code, at, _) = parts[0]
                let diagonal = t.isMatrix ? t.size : 0
                return ({ r in
                    code?(&r)
                    let v = r[at]
                    if diagonal > 0 {
                        for k in 0 ..< total { r[dst + k] = k % (diagonal + 1) == 0 ? v : 0 }
                    } else {
                        for k in 0 ..< total { r[dst + k] = v }
                    }
                }, dst)
            }
            return ({ r in
                var o = dst
                for (code, at, width) in parts {
                    code?(&r)
                    for k in 0 ..< width { r[o + k] = r[at + k] }
                    o += width
                }
            }, dst)
        case let .convert(s, a):
            let from = type(a).scalar
            let (code, at) = try expr(a)
            let n = type(a).components, dst = try alloc(n)
            let f: (Float) -> Float
            switch (from, s) {
            case (.float, .int): f = { $0.isNaN ? 0 : bits(Int32(max(-2_147_483_648, min(2_147_483_520, $0)))) }
            case (.float, .uint): f = { $0.isNaN ? 0 : bits(UInt32(max(0, min(4_294_967_040, $0)))) }
            case (.int, .float): f = { Float(int($0)) }
            case (.uint, .float): f = { Float(uint($0)) }
            case (.bool, .float): f = { $0 }
            case (.bool, .int), (.bool, .uint): f = { $0 != 0 ? bits(Int32(1)) : 0 }
            default: f = { $0 }
            }
            return ({ r in
                code?(&r)
                for k in 0 ..< n { r[dst + k] = f(r[at + k]) }
            }, dst)
        case let .swizzle(a, c):
            let (code, at) = try expr(a)
            let dst = try alloc(c.count)
            return ({ r in
                code?(&r)
                for (k, lane) in c.enumerated() { r[dst + k] = r[at + lane] }
            }, dst)
        case let .index(a, i):
            let t = type(a)
            let (ac, aa) = try expr(a), (ic, ia) = try expr(i)
            let count = t.isArray ? t.count : t.isMatrix ? t.columns : t.size
            let width = t.element.components, dst = try alloc(width)
            let unsigned = type(i).scalar == .uint
            return ({ r in
                ac?(&r)
                ic?(&r)
                let k = unsigned ? Int(min(uint(r[ia]), UInt32(count - 1))) : Int(max(0, min(int(r[ia]), Int32(count - 1))))
                for c in 0 ..< width { r[dst + c] = r[aa + k * width + c] }
            }, dst)
        case let .sample(texture, uv, lod):
            let (uc, ua) = try expr(uv)
            var lc: Code?
            var la = -1
            if let lod { (lc, la) = try expr(lod) }
            let dst = try alloc(4)
            let box = samplers
            return ({ r in
                uc?(&r)
                lc?(&r)
                let v = box.sample(texture, SIMD2(r[ua], r[ua + 1]), la >= 0 ? r[la] : nil)
                for c in 0 ..< 4 { r[dst + c] = v[c] }
            }, dst)
        }
    }

    mutating func binary(_ op: LoomShaderBinary, _ a: LoomShaderExpr, _ b: LoomShaderExpr, _ t: LoomShaderType) throws -> (Code?, Int) {
        let at = type(a), bt = type(b)
        let (ac, aa) = try expr(a), (bc, ba) = try expr(b)
        let dst = try alloc(t.components)
        if op == .multiply, at.isMatrix || bt.isMatrix, !(at.isScalar || bt.isScalar) {
            let rows = at.isMatrix ? at.size : 1
            let inner = at.isMatrix ? at.columns : at.size
            let cols = bt.isMatrix ? bt.columns : 1
            let rowsOut = at.isMatrix ? at.size : 1
            let vectorLeft = !at.isMatrix
            return ({ r in
                ac?(&r)
                bc?(&r)
                if vectorLeft {
                    for c in 0 ..< cols {
                        var s: Float = 0
                        for k in 0 ..< inner { s += r[aa + k] * r[ba + c * bt.size + k] }
                        r[dst + c] = s
                    }
                } else {
                    for c in 0 ..< cols {
                        for row in 0 ..< rowsOut {
                            var s: Float = 0
                            for k in 0 ..< inner { s += r[aa + k * rows + row] * r[ba + c * inner + k] }
                            r[dst + c * rowsOut + row] = s
                        }
                    }
                }
            }, dst)
        }
        let n = max(at.components, bt.components)
        let sa = at.components == 1 ? 0 : 1, sb = bt.components == 1 ? 0 : 1
        let f: (Float, Float) -> Float
        switch (op, at.scalar) {
        case (.add, .float): f = { $0 + $1 }
        case (.subtract, .float): f = { $0 - $1 }
        case (.multiply, .float): f = { $0 * $1 }
        case (.divide, .float): f = { $0 / $1 }
        case (.add, .int), (.add, .uint): f = { bits(uint($0) &+ uint($1)) }
        case (.subtract, .int), (.subtract, .uint): f = { bits(uint($0) &- uint($1)) }
        case (.multiply, .int), (.multiply, .uint): f = { bits(uint($0) &* uint($1)) }
        case (.divide, .int): f = { int($1) == 0 || int($1) == -1 && int($0) == .min ? $0 : bits(int($0) / int($1)) }
        case (.divide, .uint): f = { uint($1) == 0 ? $0 : bits(uint($0) / uint($1)) }
        case (.remainder, .int): f = { int($1) == 0 || int($1) == -1 ? 0 : bits(int($0) % int($1)) }
        case (.remainder, .uint): f = { uint($1) == 0 ? 0 : bits(uint($0) % uint($1)) }
        case (.less, .float): f = { $0 < $1 ? 1 : 0 }
        case (.lessEqual, .float): f = { $0 <= $1 ? 1 : 0 }
        case (.greater, .float): f = { $0 > $1 ? 1 : 0 }
        case (.greaterEqual, .float): f = { $0 >= $1 ? 1 : 0 }
        case (.less, .int): f = { int($0) < int($1) ? 1 : 0 }
        case (.lessEqual, .int): f = { int($0) <= int($1) ? 1 : 0 }
        case (.greater, .int): f = { int($0) > int($1) ? 1 : 0 }
        case (.greaterEqual, .int): f = { int($0) >= int($1) ? 1 : 0 }
        case (.less, _): f = { uint($0) < uint($1) ? 1 : 0 }
        case (.lessEqual, _): f = { uint($0) <= uint($1) ? 1 : 0 }
        case (.greater, _): f = { uint($0) > uint($1) ? 1 : 0 }
        case (.greaterEqual, _): f = { uint($0) >= uint($1) ? 1 : 0 }
        case (.equal, .float), (.equal, .bool): f = { $0 == $1 ? 1 : 0 }
        case (.notEqual, .float), (.notEqual, .bool): f = { $0 != $1 ? 1 : 0 }
        case (.equal, _): f = { $0.bitPattern == $1.bitPattern ? 1 : 0 }
        case (.notEqual, _): f = { $0.bitPattern != $1.bitPattern ? 1 : 0 }
        case (.bitAnd, _): f = { bits(uint($0) & uint($1)) }
        case (.bitOr, _): f = { bits(uint($0) | uint($1)) }
        case (.bitXor, _): f = { bits(uint($0) ^ uint($1)) }
        case (.shiftLeft, _): f = { bits(uint($0) << (uint($1) & 31)) }
        case (.shiftRight, .int): f = { bits(int($0) >> Int32(uint($1) & 31)) }
        case (.shiftRight, _): f = { bits(uint($0) >> (uint($1) & 31)) }
        default: f = { _, _ in 0 }
        }
        if op == .and || op == .or {
            let isAnd = op == .and
            return ({ r in
                ac?(&r)
                if (r[aa] != 0) == isAnd {
                    bc?(&r)
                    r[dst] = r[ba] != 0 ? 1 : 0
                } else {
                    r[dst] = isAnd ? 0 : 1
                }
            }, dst)
        }
        return ({ r in
            ac?(&r)
            bc?(&r)
            for k in 0 ..< n { r[dst + k] = f(r[aa + k * sa], r[ba + k * sb]) }
        }, dst)
    }

    mutating func intrinsic(_ k: LoomShaderIntrinsic, _ args: [LoomShaderExpr], _ t: LoomShaderType) throws -> (Code?, Int) {
        var codes: [Code?] = []
        var at: [Int] = []
        for a in args {
            let (c, o) = try expr(a)
            codes.append(c)
            at.append(o)
        }
        let first = type(args[0])
        let n = first.components
        let dst = try alloc(t.components)
        let integer = first.scalar != .float
        func run(_ body: @escaping (inout [Float]) -> Void) -> (Code?, Int) {
            ({ r in
                for c in codes { c?(&r) }
                body(&r)
            }, dst)
        }
        let a = at[0], b = at.count > 1 ? at[1] : 0, c = at.count > 2 ? at[2] : 0
        func map1(_ f: @escaping (Float) -> Float) -> (Code?, Int) { run { r in for i in 0 ..< n { r[dst + i] = f(r[a + i]) } } }
        func map2(_ f: @escaping (Float, Float) -> Float) -> (Code?, Int) { run { r in for i in 0 ..< n { r[dst + i] = f(r[a + i], r[b + i]) } } }
        func map3(_ f: @escaping (Float, Float, Float) -> Float) -> (Code?, Int) { run { r in for i in 0 ..< n { r[dst + i] = f(r[a + i], r[b + i], r[c + i]) } } }
        func dot(_ r: [Float], _ x: Int, _ y: Int) -> Float {
            var s: Float = 0
            for i in 0 ..< n { s += r[x + i] * r[y + i] }
            return s
        }
        let unsigned = first.scalar == .uint
        switch k {
        case .abs: return integer ? map1 { unsigned ? $0 : bits(int($0) == .min ? .min : abs(int($0))) } : map1 { abs($0) }
        case .min: return integer ? map2 { unsigned ? (uint($0) < uint($1) ? $0 : $1) : (int($0) < int($1) ? $0 : $1) } : map2 { Swift.min($0, $1) }
        case .max: return integer ? map2 { unsigned ? (uint($0) > uint($1) ? $0 : $1) : (int($0) > int($1) ? $0 : $1) } : map2 { Swift.max($0, $1) }
        case .clamp:
            if integer {
                return map3 { x, lo, hi in
                    unsigned ? bits(Swift.min(Swift.max(uint(x), uint(lo)), uint(hi))) : bits(Swift.min(Swift.max(int(x), int(lo)), int(hi)))
                }
            }
            return map3 { Swift.min(Swift.max($0, $1), $2) }
        case .sign: return map1 { $0 > 0 ? 1 : $0 < 0 ? -1 : 0 }
        case .floor: return map1 { $0.rounded(.down) }
        case .ceil: return map1 { $0.rounded(.up) }
        case .round: return map1 { $0.rounded(.toNearestOrAwayFromZero) }
        case .trunc: return map1 { $0.rounded(.towardZero) }
        case .fract: return map1 { $0 - $0.rounded(.down) }
        case .sqrt: return map1 { $0.squareRoot() }
        case .rsqrt: return map1 { 1 / $0.squareRoot() }
        case .exp: return map1 { Foundation.exp($0) }
        case .exp2: return map1 { Foundation.exp2($0) }
        case .log: return map1 { Foundation.log($0) }
        case .log2: return map1 { Foundation.log2($0) }
        case .sin: return map1 { Foundation.sin($0) }
        case .cos: return map1 { Foundation.cos($0) }
        case .tan: return map1 { Foundation.tan($0) }
        case .asin: return map1 { Foundation.asin($0) }
        case .acos: return map1 { Foundation.acos($0) }
        case .atan: return map1 { Foundation.atan($0) }
        case .sinh: return map1 { Foundation.sinh($0) }
        case .cosh: return map1 { Foundation.cosh($0) }
        case .tanh: return map1 { Foundation.tanh($0) }
        case .saturate: return map1 { Swift.min(Swift.max($0, 0), 1) }
        case .radians: return map1 { $0 * 0.017453292 }
        case .degrees: return map1 { $0 * 57.29578 }
        case .fwidth, .dfdx, .dfdy: return map1 { _ in 0 }
        case .pow: return map2 { Foundation.pow($0, $1) }
        case .atan2: return map2 { Foundation.atan2($0, $1) }
        case .fmod: return map2 { $0 - $1 * ($0 / $1).rounded(.towardZero) }
        case .mod: return map2 { $0 - $1 * ($0 / $1).rounded(.down) }
        case .step: return map2 { $1 < $0 ? 0 : 1 }
        case .mix: return map3 { $0 + ($1 - $0) * $2 }
        case .fma: return map3 { $0 * $1 + $2 }
        case .smoothstep: return map3 { e0, e1, x in
                let t = Swift.min(Swift.max((x - e0) / (e1 - e0), 0), 1)
                return t * t * (3 - 2 * t)
            }
        case .length: return run { r in r[dst] = dot(r, a, a).squareRoot() }
        case .dot: return run { r in r[dst] = dot(r, a, b) }
        case .distance: return run { r in
                var s: Float = 0
                for i in 0 ..< n {
                    let d = r[a + i] - r[b + i]
                    s += d * d
                }
                r[dst] = s.squareRoot()
            }
        case .normalize: return run { r in
                let l = 1 / dot(r, a, a).squareRoot()
                for i in 0 ..< n { r[dst + i] = r[a + i] * l }
            }
        case .cross: return run { r in
                let x0 = r[a], y0 = r[a + 1], z0 = r[a + 2], x1 = r[b], y1 = r[b + 1], z1 = r[b + 2]
                r[dst] = y0 * z1 - z0 * y1
                r[dst + 1] = z0 * x1 - x0 * z1
                r[dst + 2] = x0 * y1 - y0 * x1
            }
        case .reflect: return run { r in
                let d = 2 * dot(r, b, a)
                for i in 0 ..< n { r[dst + i] = r[a + i] - d * r[b + i] }
            }
        case .faceforward: return run { r in
                let flip: Float = dot(r, c, b) < 0 ? 1 : -1
                for i in 0 ..< n { r[dst + i] = r[a + i] * flip }
            }
        case .refract: return run { r in
                let eta = r[c], d = dot(r, b, a)
                let kk = 1 - eta * eta * (1 - d * d)
                for i in 0 ..< n { r[dst + i] = kk < 0 ? 0 : eta * r[a + i] - (eta * d + kk.squareRoot()) * r[b + i] }
            }
        case .transpose:
            let size = first.size
            return run { r in
                for col in 0 ..< size { for row in 0 ..< size { r[dst + row * size + col] = r[a + col * size + row] } }
            }
        case .determinant:
            let size = first.size
            return run { r in
                func m(_ col: Int, _ row: Int) -> Float { r[a + col * size + row] }
                switch size {
                case 2: r[dst] = m(0, 0) * m(1, 1) - m(1, 0) * m(0, 1)
                case 3: r[dst] = m(0, 0) * (m(1, 1) * m(2, 2) - m(2, 1) * m(1, 2)) - m(1, 0) * (m(0, 1) * m(2, 2) - m(2, 1) * m(0, 2)) + m(2, 0) * (m(0, 1) * m(1, 2) - m(1, 1) * m(0, 2))
                default:
                    var s: Float = 0
                    for j in 0 ..< 4 {
                        var minor: [Float] = []
                        for col in 1 ..< 4 { for row in 0 ..< 4 where row != j { minor.append(m(col, row)) } }
                        let d3 = minor[0] * (minor[4] * minor[8] - minor[7] * minor[5]) - minor[3] * (minor[1] * minor[8] - minor[7] * minor[2]) + minor[6] * (minor[1] * minor[5] - minor[4] * minor[2])
                        s += (j % 2 == 0 ? 1 : -1) * m(0, j) * d3
                    }
                    r[dst] = s
                }
            }
        }
    }
}
