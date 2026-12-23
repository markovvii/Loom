import Foundation

public struct LoomShaderInstanceSpec: Equatable, Sendable {
    public static let numericFields = ["x", "y", "width", "height", "scale", "rotation", "opacity"]
    public static let fieldCount = 11
    public static let floatsPerInstance = 20
    public static let defaults: [Float] = [0, 0, 0, 0, 1, 0, 1, 0, 0, 0, 0]
    public static let limit: Float = 1_000_000
    public static let argumentLimit: Float = 16_777_216

    public var key: String?
    public var values: [Float]
    public var cell: Int
    public var glyph: String?

    public init(values: [Float], cell: Int = 0, glyph: String? = nil, key: String? = nil) {
        self.values = values
        self.cell = cell
        self.glyph = glyph
        self.key = key
    }

    public init?(_ value: Value) {
        guard case let .record(r) = value else { return nil }
        var v = LoomShaderInstanceSpec.defaults
        for (i, name) in LoomShaderInstanceSpec.numericFields.enumerated() {
            guard let field = r[name] else { continue }
            guard let d = field.asDouble, d.isFinite else { return nil }
            v[i] = Float(max(-Double(LoomShaderInstanceSpec.limit), min(Double(LoomShaderInstanceSpec.limit), d)))
        }
        v[6] = max(0, min(1, v[6]))
        if let args = r["args"] {
            guard let list = args.asList, list.count <= 4 else { return nil }
            for (j, a) in list.enumerated() {
                guard let d = a.asDouble, d.isFinite else { return nil }
                v[7 + j] = Float(max(-Double(LoomShaderInstanceSpec.argumentLimit), min(Double(LoomShaderInstanceSpec.argumentLimit), d)))
            }
        }
        values = v
        if let c = r["cell"] {
            guard let d = c.asDouble, d.isFinite else { return nil }
            cell = Int(max(0, min(65535, d)))
        } else {
            cell = 0
        }
        if let g = r["glyph"] {
            guard case let .string(text) = g, text.utf8.count <= 32 else { return nil }
            glyph = text
        } else {
            glyph = nil
        }
        switch r["key"] {
        case nil, .null?: key = nil
        case let k?: key = k.text
        }
    }

    public static func list(_ value: Value, limit: Int) -> [Self]? {
        guard case let .list(items) = value, items.count <= limit else { return nil }
        var out: [Self] = []
        out.reserveCapacity(items.count)
        for item in items {
            if case let .record(r) = item, let trail = r["trail"], trail != .null {
                guard LoomShaderTrail.append(r, trail: trail, to: &out) else { return nil }
            } else {
                guard let instance = Self(item) else { return nil }
                out.append(instance)
            }
            guard out.count <= limit else { return nil }
        }
        return out
    }
}
