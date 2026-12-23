public struct ShaderLanguageError: Error, Equatable, CustomStringConvertible {
    public let message: String
    public let line: Int
    public let column: Int

    public var description: String { "\(line):\(column): \(message)" }
}

struct ShaderToken: Equatable {
    enum Kind: Equatable {
        case ident(String)
        case int(UInt64, unsigned: Bool)
        case float(Double)
        case symbol(String)
        case end
    }

    let kind: Kind
    let line: Int
    let column: Int
}

enum ShaderLexer {
    static let maxSourceBytes = 262_144
    static let maxTokens = 65_536

    private static let symbols: [[UInt8]] = [
        "<<=", ">>=", "&&", "||", "==", "!=", "<=", ">=", "+=", "-=", "*=", "/=", "%=", "&=", "|=", "^=", "++", "--", "<<", ">>",
        "(", ")", "{", "}", "[", "]", ";", ",", ".", "?", ":", "=", "<", ">", "+", "-", "*", "/", "%", "!", "~", "&", "|", "^",
    ].map { Array($0.utf8) }

    static func tokens(_ source: String) throws -> [ShaderToken] {
        let bytes = Array(source.utf8)
        var line = 1
        var lineStart = 0
        var i = 0
        func fail(_ message: String) -> ShaderLanguageError { ShaderLanguageError(message: message, line: line, column: i - lineStart + 1) }
        guard bytes.count <= maxSourceBytes else { throw fail("a shader is at most \(maxSourceBytes / 1024) KB of source") }
        var out: [ShaderToken] = []
        while i < bytes.count {
            let b = bytes[i]
            if b == 10 {
                i += 1
                line += 1
                lineStart = i
                continue
            }
            if b == 32 || b == 9 || b == 13 || b == 11 || b == 12 {
                i += 1
                continue
            }
            if b == 47, i + 1 < bytes.count, bytes[i + 1] == 47 {
                while i < bytes.count, bytes[i] != 10 { i += 1 }
                continue
            }
            if b == 47, i + 1 < bytes.count, bytes[i + 1] == 42 {
                i += 2
                var closed = false
                while i < bytes.count {
                    if bytes[i] == 42, i + 1 < bytes.count, bytes[i + 1] == 47 {
                        i += 2
                        closed = true
                        break
                    }
                    if bytes[i] == 10 {
                        line += 1
                        lineStart = i + 1
                    }
                    i += 1
                }
                guard closed else { throw fail("unterminated comment") }
                continue
            }
            if b == 35 { throw fail("preprocessor lines (#include, #define, …) are not part of Loom shaders") }
            let column = i - lineStart + 1
            if isIdentStart(b) {
                let start = i
                while i < bytes.count, isIdentContinue(bytes[i]) { i += 1 }
                guard i - start <= 64 else { throw fail("identifiers are at most 64 characters") }
                out.append(ShaderToken(kind: .ident(String(decoding: bytes[start ..< i], as: UTF8.self)), line: line, column: column))
            } else if isDigit(b) || (b == 46 && i + 1 < bytes.count && isDigit(bytes[i + 1])) {
                let numberLine = line
                let kind = try number(bytes, &i) { ShaderLanguageError(message: $0, line: numberLine, column: column) }
                out.append(ShaderToken(kind: kind, line: line, column: column))
            } else if let symbol = symbols.first(where: { matches($0, bytes, i) }) {
                i += symbol.count
                out.append(ShaderToken(kind: .symbol(String(decoding: symbol, as: UTF8.self)), line: line, column: column))
            } else {
                throw fail(b < 128 && b >= 32 ? "unexpected character \(Character(Unicode.Scalar(b)))" : "unexpected character")
            }
            guard out.count <= maxTokens else { throw fail("a shader has at most \(maxTokens) tokens") }
        }
        out.append(ShaderToken(kind: .end, line: line, column: i - lineStart + 1))
        return out
    }

    private static func matches(_ symbol: [UInt8], _ bytes: [UInt8], _ at: Int) -> Bool {
        guard at + symbol.count <= bytes.count else { return false }
        for (k, c) in symbol.enumerated() where bytes[at + k] != c { return false }
        return true
    }

    private static func number(_ bytes: [UInt8], _ i: inout Int, _ fail: (String) -> ShaderLanguageError) throws -> ShaderToken.Kind {
        let start = i
        if bytes[i] == 48, i + 1 < bytes.count, bytes[i + 1] == 120 || bytes[i + 1] == 88 {
            i += 2
            var value: UInt64 = 0
            var digits = 0
            while i < bytes.count, let d = hexDigit(bytes[i]) {
                guard value <= UInt64(UInt32.max) >> 4 else { throw fail("integer literal is out of range") }
                value = value << 4 | UInt64(d)
                digits += 1
                i += 1
            }
            guard digits > 0 else { throw fail("expected hexadecimal digits") }
            return .int(value, unsigned: try integerSuffix(bytes, &i, fail))
        }
        var isFloat = false
        while i < bytes.count, isDigit(bytes[i]) { i += 1 }
        if i < bytes.count, bytes[i] == 46 {
            isFloat = true
            i += 1
            while i < bytes.count, isDigit(bytes[i]) { i += 1 }
        }
        if i < bytes.count, bytes[i] == 101 || bytes[i] == 69 {
            isFloat = true
            i += 1
            if i < bytes.count, bytes[i] == 43 || bytes[i] == 45 { i += 1 }
            let expStart = i
            while i < bytes.count, isDigit(bytes[i]) { i += 1 }
            guard i > expStart else { throw fail("expected exponent digits") }
        }
        let text = String(decoding: bytes[start ..< i], as: UTF8.self)
        guard text.utf8.count <= 48 else { throw fail("number literal is too long") }
        if i < bytes.count, bytes[i] == 102 || bytes[i] == 70 || bytes[i] == 104 || bytes[i] == 72 {
            isFloat = true
            i += 1
        }
        if isFloat {
            guard let value = Double(text), value.isFinite, value <= Double(Float.greatestFiniteMagnitude) else { throw fail("float literal \(text) is out of range") }
            if i < bytes.count, isIdentContinue(bytes[i]) { throw fail("unexpected suffix on number \(text)") }
            return .float(value)
        }
        guard text.utf8.count <= 10, let value = UInt64(text), value <= UInt64(UInt32.max) else { throw fail("integer literal \(text) is out of range") }
        return .int(value, unsigned: try integerSuffix(bytes, &i, fail))
    }

    private static func integerSuffix(_ bytes: [UInt8], _ i: inout Int, _ fail: (String) -> ShaderLanguageError) throws -> Bool {
        var unsigned = false
        if i < bytes.count, bytes[i] == 117 || bytes[i] == 85 {
            unsigned = true
            i += 1
        }
        if i < bytes.count, isIdentContinue(bytes[i]) { throw fail("unexpected suffix on an integer literal") }
        return unsigned
    }

    private static func hexDigit(_ b: UInt8) -> UInt8? {
        if isDigit(b) { return b - 48 }
        if b >= 97 && b <= 102 { return b - 87 }
        if b >= 65 && b <= 70 { return b - 55 }
        return nil
    }

    static func isDigit(_ b: UInt8) -> Bool { b >= 48 && b <= 57 }
    static func isIdentStart(_ b: UInt8) -> Bool { (b >= 65 && b <= 90) || (b >= 97 && b <= 122) || b == 95 }
    static func isIdentContinue(_ b: UInt8) -> Bool { isIdentStart(b) || isDigit(b) }
}
