import Foundation

enum FixedText {
    static func string(_ value: Double, digits: Int) -> String {
        let shift = 1075 - Int(value.exponentBitPattern)
        guard (0 ... 3).contains(digits), shift > 0 else { return String(format: "%.\(digits)f", value) }
        var scale: UInt64 = 1
        for _ in 0 ..< digits { scale *= 10 }
        var rounded: UInt64 = 0
        if shift < 64 {
            let product = (value.significandBitPattern | 1 << 52) * scale
            let half: UInt64 = 1 << (shift - 1)
            let rest = product & (half << 1 - 1)
            rounded = product >> shift
            if rest > half || rest == half && rounded & 1 == 1 { rounded += 1 }
        }
        var text = value.sign == .minus ? "-" : ""
        text += String(rounded / scale)
        guard digits > 0 else { return text }
        text += "."
        let fraction = rounded % scale
        var unit = scale / 10
        while unit > max(fraction, 1) {
            text += "0"
            unit /= 10
        }
        text += String(fraction)
        return text
    }
}
