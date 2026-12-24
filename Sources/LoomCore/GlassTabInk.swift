import Foundation

public enum GlassTabInk {
    public static let highlightBlur = 2.0

    public static func highlight(dark: Bool) -> [Double] {
        dark ? [1.1298, -0.2361, -0.0237, 0, -0.07, -0.0701, 0.964, -0.0238, 0, -0.07, -0.0702, -0.236, 1.1762, 0, -0.07, 0, 0, 0, 1, 0]
            : [1.1851, -0.0502, -0.005, 0, -0.2, -0.0149, 1.1499, -0.0051, 0, -0.2, -0.0149, -0.05, 1.1949, 0, -0.2, 0, 0, 0, 1, 0]
    }

    public static func neutral(dark: Bool) -> [Double] {
        matrix((0..<3).map { row in (0..<3).map { $0 == row ? 0.3125 : 0 } + [dark ? 0.9375 : -0.25] })
    }

    public static func selected(_ color: [Double], dark: Bool) -> [Double] {
        guard color.count >= 3, let high = color.prefix(3).max(), let low = color.prefix(3).min(), high - low > 0.05 * high else { return neutral(dark: dark) }
        let saturation = 1 - low / high
        let weights = color.prefix(3).map { dark ? $0 : 1 - $0 }
        let length = weights.reduce(0) { $0 + $1 * $1 }
        return matrix((0..<3).map { row in
            let gain = (dark ? 0.5 : 0.15 * (1 + color[row])) * saturation / length
            let slope = (0..<3).map { weights[$0] * gain + ($0 == row ? 0.5 * (1 - saturation) : 0) }
            return slope + [color[row] - (dark ? 0 : slope.reduce(0, +))]
        })
    }

    public static func blend(_ matrix: [Double], from color: [Double], by amount: Double) -> [Double] {
        guard color.count >= 3, matrix.count == 20 else { return matrix }
        return matrix.indices.map { index in
            guard index < 15 else { return matrix[index] }
            return matrix[index] * amount + (index % 5 == 4 ? color[index / 5] * (1 - amount) : 0)
        }
    }

    private static func matrix(_ rows: [[Double]]) -> [Double] {
        rows.flatMap { [$0[0], $0[1], $0[2], 0, $0[3]] } + [0, 0, 0, 1, 0]
    }
}
