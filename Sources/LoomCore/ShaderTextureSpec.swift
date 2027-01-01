import Foundation

public struct LoomShaderTextureSpec: Equatable {
    public enum Source: Hashable {
        case asset(String)
        case noise(UInt32, Int, Int)
        case element(String)
        case glyphs(LoomGlyphAtlasSpec)
        case values([Float], Int, Int)
    }

    public enum Wrap: String, CaseIterable {
        case clamp, `repeat`, mirror, zero
    }

    public enum Filter: String {
        case linear, nearest, trilinear
    }

    public let source: Source
    public let wrap: Wrap
    public let filter: Filter
    public var mipmapped: Bool { filter == .trilinear }

    public init?(_ value: Value) {
        guard case let .record(fields) = value else { return nil }
        if let grid = fields["grid"] {
            guard let list = grid.asList, list.count == 2,
                  let c = list[0].asDouble.flatMap(Int.init(exactly:)), let r = list[1].asDouble.flatMap(Int.init(exactly:)),
                  (1...256).contains(c), (1...256).contains(r) else { return nil }
        }
        guard let wrap = Wrap(rawValue: fields["wrap"]?.asString ?? "clamp"),
              let filter = Filter(rawValue: fields["filter"]?.asString ?? "linear") else { return nil }
        self.wrap = wrap
        self.filter = fields["values"] == nil ? filter : .nearest
        if fields["glyphs"] != nil {
            guard filter != .trilinear, fields["asset"] == nil, fields["noise"] == nil, fields["element"] == nil, fields["grid"] == nil, let glyphs = LoomGlyphAtlasSpec(fields) else { return nil }
            source = .glyphs(glyphs)
            return
        }
        if let values = fields["values"] {
            guard filter != .trilinear, fields["asset"] == nil, fields["noise"] == nil, fields["element"] == nil, fields["grid"] == nil,
                  let list = values.asList, let width = fields["width"]?.asDouble.flatMap(Int.init(exactly:)),
                  let height = fields["height"]?.asDouble.flatMap(Int.init(exactly:)),
                  Self.valid(width, height), width * height <= 65_536, list.count == width * height else { return nil }
            var numbers: [Float] = []
            numbers.reserveCapacity(list.count)
            for item in list {
                guard let number = item.asFiniteFloat else { return nil }
                numbers.append(number)
            }
            source = .values(numbers, width, height)
            return
        }
        switch (fields["asset"], fields["noise"], fields["element"]) {
        case let (.string(name)?, nil, nil) where !name.isEmpty && name.utf8.count <= 200:
            source = .asset(name)
        case let (nil, nil, .string(id)?) where !id.isEmpty && id.utf8.count <= 200:
            source = .element(id)
        case let (nil, seed?, nil):
            guard filter != .trilinear, let seed = seed.asDouble.flatMap(UInt32.init(exactly:)),
                  let width = fields["width"]?.asDouble.flatMap(Int.init(exactly:)),
                  let height = fields["height"]?.asDouble.flatMap(Int.init(exactly:)),
                  Self.valid(width, height) else { return nil }
            source = .noise(seed, width, height)
        default: return nil
        }
    }

    public static func valid(_ width: Int, _ height: Int) -> Bool {
        LoomTexturePixels.validShaderSize(width, height)
    }

    public static func noise(seed: UInt32, count: Int) -> [UInt8] {
        var rng = seed
        return (0..<count).map { _ in
            rng = rng &* 1664525 &+ 1013904223
            return UInt8(rng >> 24)
        }
    }

    public static func list(_ value: Value) -> [Self]? {
        guard case let .list(list) = value, list.count <= 2 else { return nil }
        let specs = list.compactMap(Self.init)
        return specs.count == list.count ? specs : nil
    }
}
