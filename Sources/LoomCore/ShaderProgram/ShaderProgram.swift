public struct LoomShaderType: Hashable, Sendable, CustomStringConvertible {
    public enum Scalar: Int, Sendable {
        case float, int, uint, bool
    }

    public var scalar: Scalar
    public var size: Int
    public var columns: Int
    public var count: Int

    public init(_ scalar: Scalar, _ size: Int = 1, columns: Int = 1, count: Int = 0) {
        self.scalar = scalar
        self.size = size
        self.columns = columns
        self.count = count
    }

    public static let float = LoomShaderType(.float)
    public static let float2 = LoomShaderType(.float, 2)
    public static let float3 = LoomShaderType(.float, 3)
    public static let float4 = LoomShaderType(.float, 4)
    public static let int = LoomShaderType(.int)
    public static let uint = LoomShaderType(.uint)
    public static let bool = LoomShaderType(.bool)

    public static func vector(_ scalar: Scalar, _ size: Int) -> LoomShaderType { LoomShaderType(scalar, size) }
    public static func matrix(_ size: Int) -> LoomShaderType { LoomShaderType(.float, size, columns: size) }

    public var isArray: Bool { count > 0 }
    public var isMatrix: Bool { columns > 1 && count == 0 }
    public var isScalar: Bool { size == 1 && columns == 1 && count == 0 }
    public var isVector: Bool { size > 1 && columns == 1 && count == 0 }
    public var isNumeric: Bool { scalar != .bool && count == 0 }
    public var isFloating: Bool { scalar == .float && count == 0 }
    public var isInteger: Bool { (scalar == .int || scalar == .uint) && columns == 1 && count == 0 }
    public var element: LoomShaderType { isArray ? LoomShaderType(scalar, size, columns: columns) : isMatrix ? LoomShaderType(scalar, size) : LoomShaderType(scalar) }
    public var components: Int { size * columns * max(count, 1) }
    public func with(_ scalar: Scalar) -> LoomShaderType { LoomShaderType(scalar, size, columns: columns, count: count) }

    public var isValid: Bool {
        guard (1 ... 4).contains(size), count >= 0, count <= LoomShaderLimits.arrayLength else { return false }
        if columns == 1 { return true }
        return scalar == .float && columns == size && size >= 2
    }

    public var description: String {
        let base: String
        switch scalar {
        case .float: base = "float"
        case .int: base = "int"
        case .uint: base = "uint"
        case .bool: base = "bool"
        }
        let shape = columns > 1 ? "\(base)\(columns)x\(size)" : size > 1 ? "\(base)\(size)" : base
        return count > 0 ? "\(shape)[\(count)]" : shape
    }
}

public enum LoomShaderLimits {
    public static let arrayLength = 256
    public static let loopIterations = 1024
    public static let nestedIterations = 65_536
    public static let functions = 128
    public static let locals = 1024
    public static let nodes = 200_000
    public static let depth = 64
}

public enum LoomShaderKind: String, CaseIterable, Sendable {
    case color, distortion, layer, fill, instance, material, place

    public var returnType: LoomShaderType { self == .distortion ? .float2 : self == .place ? .matrix(4) : .float4 }
    public var macro: String {
        switch self {
        case .color: "COLOR_EFFECT"
        case .distortion: "DISTORTION_EFFECT"
        case .layer: "LAYER_EFFECT"
        case .fill: "FILL"
        case .instance: "INSTANCE"
        case .material: "MATERIAL"
        case .place: "PLACE"
        }
    }
}

public enum LoomShaderInput: Int, CaseIterable, Sendable {
    case position, color, size, time, scale, targetSize
    case instanceUV, instanceCellUV, instanceOpacity, instanceCell, instanceIndex, instanceArgs, instanceCellRect, instanceCellBox
    case surfaceWorld, surfaceNormal, surfaceColor, surfaceView, surfaceScreen
    case camera, light, viewport
    case surfaceLocal, surfaceLocalNormal, surfaceLocalView, surfaceModel

    public var type: LoomShaderType {
        switch self {
        case .position, .size, .targetSize, .instanceUV, .instanceCellUV, .surfaceScreen, .viewport: .float2
        case .time, .scale, .instanceOpacity, .instanceCell, .instanceIndex: .float
        case .surfaceModel: .matrix(3)
        case .color, .instanceArgs, .instanceCellRect, .instanceCellBox, .surfaceColor, .camera, .light: .float4
        case .surfaceWorld, .surfaceNormal, .surfaceView, .surfaceLocal, .surfaceLocalNormal, .surfaceLocalView: .float3
        }
    }

    public func available(in kind: LoomShaderKind) -> Bool {
        switch self {
        case .position: kind != .material && kind != .place
        case .color: kind == .color
        case .size, .targetSize: kind != .material
        case .time, .scale: true
        case .instanceUV, .instanceCellUV: kind == .instance
        case .instanceOpacity, .instanceCell, .instanceIndex, .instanceArgs, .instanceCellRect, .instanceCellBox: kind == .instance || kind == .place
        case .surfaceWorld, .surfaceNormal, .surfaceColor, .surfaceView, .surfaceScreen, .camera, .light, .viewport, .surfaceLocal, .surfaceLocalNormal, .surfaceLocalView, .surfaceModel: kind == .material
        }
    }
}

public enum LoomShaderImage: Int, CaseIterable, Sendable {
    case input0, input1, layer, source

    public func available(in kind: LoomShaderKind) -> Bool {
        switch self {
        case .input0, .input1: kind != .place
        case .layer: kind == .layer
        case .source: kind != .material && kind != .instance && kind != .place
        }
    }
}

public enum LoomShaderUnary: Int, Sendable {
    case negate, not, bitNot
}

public enum LoomShaderBinary: Int, Sendable {
    case add, subtract, multiply, divide, remainder
    case less, lessEqual, greater, greaterEqual, equal, notEqual
    case and, or
    case bitAnd, bitOr, bitXor, shiftLeft, shiftRight
}

public enum LoomShaderIntrinsic: Int, CaseIterable, Sendable {
    case abs, sign, floor, ceil, round, trunc, fract, sqrt, rsqrt, exp, exp2, log, log2
    case sin, cos, tan, asin, acos, atan, sinh, cosh, tanh, saturate, radians, degrees
    case fwidth, dfdx, dfdy
    case length, normalize, distance, dot, cross, reflect, refract, faceforward
    case pow, atan2, fmod, mod, min, max, step, clamp, mix, smoothstep, fma
    case transpose, determinant

    public var name: String {
        switch self {
        case .abs: "abs"
        case .sign: "sign"
        case .floor: "floor"
        case .ceil: "ceil"
        case .round: "round"
        case .trunc: "trunc"
        case .fract: "fract"
        case .sqrt: "sqrt"
        case .rsqrt: "rsqrt"
        case .exp: "exp"
        case .exp2: "exp2"
        case .log: "log"
        case .log2: "log2"
        case .sin: "sin"
        case .cos: "cos"
        case .tan: "tan"
        case .asin: "asin"
        case .acos: "acos"
        case .atan: "atan"
        case .sinh: "sinh"
        case .cosh: "cosh"
        case .tanh: "tanh"
        case .saturate: "saturate"
        case .radians: "radians"
        case .degrees: "degrees"
        case .fwidth: "fwidth"
        case .dfdx: "dfdx"
        case .dfdy: "dfdy"
        case .length: "length"
        case .normalize: "normalize"
        case .distance: "distance"
        case .dot: "dot"
        case .cross: "cross"
        case .reflect: "reflect"
        case .refract: "refract"
        case .faceforward: "faceforward"
        case .pow: "pow"
        case .atan2: "atan2"
        case .fmod: "fmod"
        case .mod: "mod"
        case .min: "min"
        case .max: "max"
        case .step: "step"
        case .clamp: "clamp"
        case .mix: "mix"
        case .smoothstep: "smoothstep"
        case .fma: "fma"
        case .transpose: "transpose"
        case .determinant: "determinant"
        }
    }

    public static let byName: [String: LoomShaderIntrinsic] = Dictionary(uniqueKeysWithValues: allCases.map { ($0.name, $0) })

    public var arity: Int {
        switch self {
        case .distance, .dot, .cross, .reflect, .pow, .atan2, .fmod, .mod, .min, .max, .step: 2
        case .refract, .faceforward, .clamp, .mix, .smoothstep, .fma: 3
        default: 1
        }
    }

    public var acceptsIntegers: Bool { self == .abs || self == .min || self == .max || self == .clamp }

    public func result(_ args: [LoomShaderType]) -> LoomShaderType? {
        guard args.count == arity, let first = args.first else { return nil }
        if self == .transpose { return first.isMatrix ? first : nil }
        if self == .determinant { return first.isMatrix ? .float : nil }
        guard args.allSatisfy({ $0 == first }), first.columns == 1, first.count == 0 else {
            if self == .refract, args.count == 3, args[0] == args[1], args[0].isFloating, args[0].columns == 1, args[2] == .float { return args[0] }
            return nil
        }
        if first.scalar != .float { return acceptsIntegers && first.scalar != .bool ? first : nil }
        switch self {
        case .length, .distance, .dot: return .float
        case .cross: return first == .float3 ? first : nil
        case .reflect, .faceforward, .normalize: return first.isVector ? first : nil
        case .refract: return nil
        default: return first
        }
    }
}

public indirect enum LoomShaderExpr: Hashable, Sendable {
    case float(Float)
    case int(Int32)
    case uint(UInt32)
    case bool(Bool)
    case local(Int)
    case global(Int)
    case input(LoomShaderInput)
    case argument(LoomShaderExpr)
    case unary(LoomShaderUnary, LoomShaderExpr)
    case binary(LoomShaderBinary, LoomShaderExpr, LoomShaderExpr)
    case select(LoomShaderExpr, LoomShaderExpr, LoomShaderExpr)
    case call(Int, [LoomShaderExpr])
    case intrinsic(LoomShaderIntrinsic, [LoomShaderExpr])
    case construct(LoomShaderType, [LoomShaderExpr])
    case convert(LoomShaderType.Scalar, LoomShaderExpr)
    case swizzle(LoomShaderExpr, [Int])
    case index(LoomShaderExpr, LoomShaderExpr)
    case sample(LoomShaderImage, LoomShaderExpr, LoomShaderExpr?)
}

public enum LoomShaderPathStep: Hashable, Sendable {
    case swizzle([Int])
    case index(LoomShaderExpr)
}

public indirect enum LoomShaderStmt: Hashable, Sendable {
    case assign(Int, [LoomShaderPathStep], LoomShaderExpr)
    case branch(LoomShaderExpr, [LoomShaderStmt], [LoomShaderStmt])
    case loop(Int, start: Int32, count: Int, step: Int32, [LoomShaderStmt])
    case result(LoomShaderExpr?)
    case exit
    case skip
}

public struct LoomShaderFunction: Hashable, Sendable {
    public var parameters: Int
    public var locals: [LoomShaderType]
    public var returns: LoomShaderType
    public var body: [LoomShaderStmt]

    public init(parameters: Int, locals: [LoomShaderType], returns: LoomShaderType, body: [LoomShaderStmt]) {
        self.parameters = parameters
        self.locals = locals
        self.returns = returns
        self.body = body
    }
}

public struct LoomShaderProgram: Hashable, Sendable {
    public var kind: LoomShaderKind
    public var globals: [LoomShaderType]
    public var globalValues: [[LoomShaderExpr]]
    public var functions: [LoomShaderFunction]

    public init(kind: LoomShaderKind, globals: [LoomShaderType], globalValues: [[LoomShaderExpr]], functions: [LoomShaderFunction]) {
        self.kind = kind
        self.globals = globals
        self.globalValues = globalValues
        self.functions = functions
    }

    public var entry: LoomShaderFunction { functions[functions.count - 1] }
}
