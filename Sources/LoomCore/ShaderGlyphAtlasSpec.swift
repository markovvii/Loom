import Foundation
import LoomGeometry

public struct LoomGlyphAtlasSpec: Equatable {
    static let maxGlyphs = 256
    static let fields: Set<String> = ["glyphs", "size", "weight", "design", "features", "font", "digits", "outline", "wrap", "filter"]

    public let glyphs: [String]
    public let font: FontSpec
    public let outline: Bool

    public init?(_ fields: LoomRecord) {
        guard case let .string(text)? = fields["glyphs"], !text.isEmpty, text.utf8.count <= 4096 else { return nil }
        for key in fields.keys where !LoomGlyphAtlasSpec.fields.contains(key) { return nil }
        var seen = Set<String>()
        var list: [String] = []
        for character in text {
            let glyph = String(character)
            if seen.insert(glyph).inserted {
                guard list.count < Self.maxGlyphs else { return nil }
                list.append(glyph)
            }
        }
        glyphs = list
        var spec = FontSpec()
        if let size = fields["size"] {
            guard let d = size.asDouble, d.isFinite, d >= 1, d <= 200 else { return nil }
            spec.size = CGFloat(d)
        }
        if let weight = fields["weight"] {
            guard case let .string(w) = weight else { return nil }
            spec.weight = w
        }
        if let style = fields["font"] {
            guard case let .string(s) = style else { return nil }
            spec.style = s
        }
        if let design = fields["design"] { spec.design = FontSpec.designCode(design) }
        if let features = fields["features"] { spec.featureSet = LoomFontFeatures.set(of: features) }
        if let digits = fields["digits"] { spec.digits = digits.isTruthy }
        font = spec
        outline = fields["outline"]?.isTruthy ?? false
    }
}
