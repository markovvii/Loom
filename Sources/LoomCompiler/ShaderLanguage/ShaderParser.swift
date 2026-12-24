import LoomCore

struct ShaderSyntax {
    struct Expr {
        indirect enum Kind {
            case int(UInt64, unsigned: Bool)
            case float(Double)
            case name(String)
            case member(Expr, String)
            case index(Expr, Expr)
            case call(String, [Expr])
            case method(Expr, String, [Expr])
            case unary(String, Expr)
            case binary(String, Expr, Expr)
            case ternary(Expr, Expr, Expr)
            case list([Expr])
        }

        var kind: Kind
        var line: Int
        var column: Int
    }

    struct Declarator {
        var name: String
        var size: Expr?
        var value: Expr?
        var line: Int
        var column: Int
    }

    struct Stmt {
        indirect enum Kind {
            case block([Stmt])
            case declare(type: String, constant: Bool, [Declarator])
            case assign(Expr, String, Expr)
            case step(Expr, Int)
            case branch(Expr, Stmt, Stmt?)
            case loop(initial: Stmt, condition: Expr, step: Stmt, body: Stmt)
            case result(Expr?)
            case exit
            case skip
            case empty
        }

        var kind: Kind
        var line: Int
        var column: Int
    }

    struct Parameter {
        var type: String
        var reference: Bool
        var name: String
        var line: Int
        var column: Int
    }

    struct Function {
        var returns: String
        var name: String
        var parameters: [Parameter]
        var body: [Stmt]
        var line: Int
        var column: Int
    }

    struct Entry {
        var kind: LoomShaderKind
        var name: String
        var body: [Stmt]
        var line: Int
        var column: Int
    }

    enum Item {
        case function(Function)
        case entry(Entry)
        case constant(Stmt)
    }

    var items: [Item] = []
}

struct ShaderParser {
    private let tokens: [ShaderToken]
    private var p = 0
    private var depth = 0

    static let qualifiers: Set<String> = ["static", "inline", "const", "constexpr", "constant", "thread"]
    static let maxDepth = 96

    init(_ tokens: [ShaderToken]) {
        self.tokens = tokens
    }

    static func parse(_ source: String) throws -> ShaderSyntax {
        var parser = ShaderParser(try ShaderLexer.tokens(source))
        return try parser.program()
    }

    private var tok: ShaderToken { tokens[p] }

    private func peek(_ offset: Int) -> ShaderToken { tokens[min(p + offset, tokens.count - 1)] }

    private func error(_ message: String, _ t: ShaderToken? = nil) -> ShaderLanguageError {
        let t = t ?? tok
        return ShaderLanguageError(message: message, line: t.line, column: t.column)
    }

    private func isSymbol(_ s: String, _ t: ShaderToken? = nil) -> Bool { (t ?? tok).kind == .symbol(s) }
    private func isIdent(_ s: String, _ t: ShaderToken? = nil) -> Bool { (t ?? tok).kind == .ident(s) }

    private func identName(_ t: ShaderToken? = nil) -> String? {
        if case let .ident(n) = (t ?? tok).kind { return n }
        return nil
    }

    private mutating func expect(_ s: String) throws {
        guard isSymbol(s) else { throw error("expected \(s)\(describe())") }
        p += 1
    }

    private func describe() -> String {
        switch tok.kind {
        case let .ident(n): " before \(n)"
        case let .symbol(s): " before \(s)"
        case .int, .float: " before a number"
        case .end: " at the end of the shader"
        }
    }

    private mutating func ident() throws -> String {
        guard let n = identName() else { throw error("expected a name\(describe())") }
        p += 1
        return n
    }

    private mutating func nest() throws {
        depth += 1
        guard depth <= Self.maxDepth else { throw error("shader code is nested too deeply") }
    }

    mutating func program() throws -> ShaderSyntax {
        var out = ShaderSyntax()
        while tok.kind != .end {
            if isSymbol(";") {
                p += 1
                continue
            }
            let start = tok
            if let n = identName(), n.hasPrefix("LOOM_"), isSymbol("(", peek(1)) {
                let macro = String(n.dropFirst(5))
                guard let kind = LoomShaderKind.allCases.first(where: { $0.macro == macro }) else { throw error("unknown entry \(n); use LOOM_FILL, LOOM_COLOR_EFFECT, LOOM_DISTORTION_EFFECT, LOOM_LAYER_EFFECT, LOOM_INSTANCE, LOOM_MATERIAL or LOOM_PLACE") }
                p += 2
                let name = try ident()
                try expect(")")
                out.items.append(.entry(.init(kind: kind, name: name, body: try block(), line: start.line, column: start.column)))
                continue
            }
            var constant = false
            while let n = identName(), Self.qualifiers.contains(n) {
                if n == "const" || n == "constexpr" || n == "constant" { constant = true }
                p += 1
            }
            guard identName() != nil else { throw error("expected a function, a constant or a LOOM_ entry\(describe())") }
            if constant {
                out.items.append(.constant(try declaration(constant: true)))
                try expect(";")
                continue
            }
            let type = try ident()
            let nameToken = tok
            let name = try ident()
            guard isSymbol("(") else { throw error("a global value must be declared constant", nameToken) }
            p += 1
            var parameters: [ShaderSyntax.Parameter] = []
            if isIdent("void"), isSymbol(")", peek(1)) { p += 1 }
            if !isSymbol(")") {
                repeat {
                    while let q = identName(), Self.qualifiers.contains(q) { p += 1 }
                    let typeToken = tok
                    let pt = try ident()
                    var reference = false
                    if isSymbol("&") {
                        reference = true
                        p += 1
                    }
                    if isSymbol("*") { throw error("pointers are not part of Loom shaders") }
                    let pn = try ident()
                    if isSymbol("[") { throw error("array parameters are not part of Loom shaders") }
                    parameters.append(.init(type: pt, reference: reference, name: pn, line: typeToken.line, column: typeToken.column))
                    guard parameters.count <= 16 else { throw error("a function takes at most 16 parameters") }
                    if isSymbol(",") { p += 1 } else { break }
                } while true
            }
            try expect(")")
            out.items.append(.function(.init(returns: type, name: name, parameters: parameters, body: try block(), line: start.line, column: start.column)))
        }
        return out
    }

    private mutating func block() throws -> [ShaderSyntax.Stmt] {
        try expect("{")
        try nest()
        defer { depth -= 1 }
        var out: [ShaderSyntax.Stmt] = []
        while !isSymbol("}") {
            guard tok.kind != .end else { throw error("expected } at the end of the shader") }
            out.append(try statement())
        }
        p += 1
        return out
    }

    private func isDeclarationStart() -> Bool {
        guard let n = identName() else { return false }
        if Self.qualifiers.contains(n) { return true }
        return identName(peek(1)) != nil
    }

    private mutating func declaration(constant: Bool) throws -> ShaderSyntax.Stmt {
        let start = tok
        var constant = constant
        while let n = identName(), Self.qualifiers.contains(n) {
            if n == "const" || n == "constexpr" || n == "constant" { constant = true }
            p += 1
        }
        let typeToken = tok
        let type = try ident()
        if ShaderTypes.named(type) == nil, !type.hasPrefix("Loom") { throw error("unknown type \(type)", typeToken) }
        var declarators: [ShaderSyntax.Declarator] = []
        repeat {
            let at = tok
            let name = try ident()
            var size: ShaderSyntax.Expr?
            if isSymbol("[") {
                p += 1
                size = try expression()
                try expect("]")
            }
            var value: ShaderSyntax.Expr?
            if isSymbol("=") {
                p += 1
                value = isSymbol("{") ? try initializerList() : try expression()
            } else if isSymbol("{") {
                value = try initializerList()
            }
            declarators.append(.init(name: name, size: size, value: value, line: at.line, column: at.column))
            if isSymbol(",") { p += 1 } else { break }
        } while true
        return .init(kind: .declare(type: type, constant: constant, declarators), line: start.line, column: start.column)
    }

    private mutating func initializerList() throws -> ShaderSyntax.Expr {
        let start = tok
        try expect("{")
        try nest()
        defer { depth -= 1 }
        var items: [ShaderSyntax.Expr] = []
        while !isSymbol("}") {
            items.append(isSymbol("{") ? try initializerList() : try expression())
            guard items.count <= LoomShaderLimits.arrayLength else { throw error("an initializer has at most \(LoomShaderLimits.arrayLength) values") }
            if isSymbol(",") { p += 1 } else { break }
        }
        try expect("}")
        return .init(kind: .list(items), line: start.line, column: start.column)
    }

    private mutating func statement() throws -> ShaderSyntax.Stmt {
        let start = tok
        func at(_ k: ShaderSyntax.Stmt.Kind) -> ShaderSyntax.Stmt { .init(kind: k, line: start.line, column: start.column) }
        if isSymbol("{") { return at(.block(try block())) }
        if isSymbol(";") {
            p += 1
            return at(.empty)
        }
        if let n = identName() {
            switch n {
            case "if":
                p += 1
                try expect("(")
                let c = try expression()
                try expect(")")
                try nest()
                defer { depth -= 1 }
                let yes = try statement()
                var no: ShaderSyntax.Stmt?
                if isIdent("else") {
                    p += 1
                    no = try statement()
                }
                return at(.branch(c, yes, no))
            case "for":
                p += 1
                try expect("(")
                guard isDeclarationStart() else { throw error("a for loop declares its counter: for (int i = 0; i < 8; i++)") }
                let initial = try declaration(constant: false)
                try expect(";")
                let c = try expression()
                try expect(";")
                let step = try simple()
                try expect(")")
                try nest()
                defer { depth -= 1 }
                return at(.loop(initial: initial, condition: c, step: step, body: try statement()))
            case "return":
                p += 1
                if isSymbol(";") {
                    p += 1
                    return at(.result(nil))
                }
                let e = try expression()
                try expect(";")
                return at(.result(e))
            case "break":
                p += 1
                try expect(";")
                return at(.exit)
            case "continue":
                p += 1
                try expect(";")
                return at(.skip)
            case "while", "do":
                throw error("\(n) loops are not part of Loom shaders; use a for loop with a constant bound and break")
            case "switch", "goto", "case", "default", "struct", "typedef", "using", "template", "discard_fragment", "asm":
                throw error("\(n) is not part of Loom shaders")
            default:
                break
            }
        }
        if isDeclarationStart() {
            let d = try declaration(constant: false)
            try expect(";")
            return d
        }
        let s = try simple()
        try expect(";")
        return s
    }

    private static let assignments: Set<String> = ["=", "+=", "-=", "*=", "/=", "%=", "&=", "|=", "^=", "<<=", ">>="]

    private mutating func simple() throws -> ShaderSyntax.Stmt {
        let start = tok
        if isSymbol("++") || isSymbol("--") {
            let delta = isSymbol("++") ? 1 : -1
            p += 1
            return .init(kind: .step(try postfix(), delta), line: start.line, column: start.column)
        }
        let target = try expression()
        if isSymbol("++") || isSymbol("--") {
            let delta = isSymbol("++") ? 1 : -1
            p += 1
            return .init(kind: .step(target, delta), line: start.line, column: start.column)
        }
        guard case let .symbol(op) = tok.kind, Self.assignments.contains(op) else { throw error("expected an assignment; a shader statement assigns, declares, branches, loops or returns") }
        p += 1
        return .init(kind: .assign(target, op, try expression()), line: start.line, column: start.column)
    }

    mutating func expression() throws -> ShaderSyntax.Expr {
        try nest()
        defer { depth -= 1 }
        let c = try binary(0)
        guard isSymbol("?") else { return c }
        p += 1
        let yes = try expression()
        try expect(":")
        let no = try expression()
        return .init(kind: .ternary(c, yes, no), line: c.line, column: c.column)
    }

    private static let precedence: [[String]] = [["||"], ["&&"], ["|"], ["^"], ["&"], ["==", "!="], ["<", "<=", ">", ">="], ["<<", ">>"], ["+", "-"], ["*", "/", "%"]]

    private mutating func binary(_ level: Int) throws -> ShaderSyntax.Expr {
        guard level < Self.precedence.count else { return try unary() }
        var left = try binary(level + 1)
        while case let .symbol(op) = tok.kind, Self.precedence[level].contains(op) {
            p += 1
            let right = try binary(level + 1)
            left = .init(kind: .binary(op, left, right), line: left.line, column: left.column)
        }
        return left
    }

    private mutating func unary() throws -> ShaderSyntax.Expr {
        let start = tok
        if case let .symbol(op) = tok.kind, op == "-" || op == "!" || op == "~" || op == "+" {
            p += 1
            try nest()
            defer { depth -= 1 }
            let operand = try unary()
            return op == "+" ? operand : .init(kind: .unary(op, operand), line: start.line, column: start.column)
        }
        if isSymbol("++") || isSymbol("--") { throw error("++ and -- are statements in Loom shaders") }
        if isSymbol("&") || isSymbol("*") { throw error("pointers are not part of Loom shaders") }
        return try postfix()
    }

    private mutating func arguments() throws -> [ShaderSyntax.Expr] {
        try expect("(")
        var args: [ShaderSyntax.Expr] = []
        if !isSymbol(")") {
            repeat {
                args.append(try expression())
                guard args.count <= 16 else { throw error("a call takes at most 16 arguments") }
                if isSymbol(",") { p += 1 } else { break }
            } while true
        }
        try expect(")")
        return args
    }

    private mutating func postfix() throws -> ShaderSyntax.Expr {
        var e = try primary()
        var steps = 0
        while true {
            if isSymbol(".") {
                p += 1
                let name = try ident()
                if isSymbol("(") {
                    e = .init(kind: .method(e, name, try arguments()), line: e.line, column: e.column)
                } else {
                    e = .init(kind: .member(e, name), line: e.line, column: e.column)
                }
            } else if isSymbol("[") {
                p += 1
                let i = try expression()
                try expect("]")
                e = .init(kind: .index(e, i), line: e.line, column: e.column)
            } else {
                return e
            }
            steps += 1
            guard steps <= 16 else { throw error("too many member accesses in one expression") }
        }
    }

    private mutating func primary() throws -> ShaderSyntax.Expr {
        let start = tok
        func at(_ k: ShaderSyntax.Expr.Kind) -> ShaderSyntax.Expr { .init(kind: k, line: start.line, column: start.column) }
        switch tok.kind {
        case let .int(v, unsigned):
            p += 1
            return at(.int(v, unsigned: unsigned))
        case let .float(v):
            p += 1
            return at(.float(v))
        case let .ident(n):
            p += 1
            if isSymbol("(") { return at(.call(n, try arguments())) }
            if n == "sizeof" || n == "as_type" || n == "reinterpret_cast" || n == "static_cast" { throw error("\(n) is not part of Loom shaders", start) }
            return at(.name(n))
        case .symbol("("):
            p += 1
            let e = try expression()
            try expect(")")
            return e
        default:
            throw error("expected a value\(describe())")
        }
    }
}
