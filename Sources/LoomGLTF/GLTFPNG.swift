import LoomWireBytes

struct GLTFPNG {
    struct Image {
        var width: Int
        var height: Int
        var pixels: [UInt8]
    }

    private static let signature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
    private static let header: UInt32 = 0x4948_4452
    private static let palette: UInt32 = 0x504C_5445
    private static let transparency: UInt32 = 0x7452_4E53
    private static let data: UInt32 = 0x4944_4154
    private static let end: UInt32 = 0x4945_4E44
    private typealias Pass = (x: Int, y: Int, stepX: Int, stepY: Int)
    private static let wholeImage: [Pass] = [(x: 0, y: 0, stepX: 1, stepY: 1)]
    private static let interlacedPasses = [(x: 0, y: 0, stepX: 8, stepY: 8), (x: 4, y: 0, stepX: 8, stepY: 8), (x: 0, y: 4, stepX: 4, stepY: 8),
                                           (x: 2, y: 0, stepX: 4, stepY: 4), (x: 0, y: 2, stepX: 2, stepY: 4), (x: 1, y: 0, stepX: 2, stepY: 2),
                                           (x: 0, y: 1, stepX: 1, stepY: 2)]

    private let width: Int
    private let height: Int
    private let depth: Int
    private let kind: Int
    private let channels: Int
    private let isInterlaced: Bool
    private let keepsAlpha: Bool
    private var colors: [UInt8] = []
    private var clear: [UInt8] = []

    static func rgba(_ bytes: [UInt8], maxSourcePixels: Int, maxDimension: Int = .max, keepsAlpha: Bool = true) -> Image? {
        guard bytes.count > 33, bytes.starts(with: signature), number(bytes, 8) == 13, number(bytes, 12) == header,
              var png = GLTFPNG(header: bytes[16..<29], maxSourcePixels: maxSourcePixels, keepsAlpha: keepsAlpha) else { return nil }
        var compressed: [UInt8] = []
        var cursor = 8
        var isFinished = false
        while !isFinished {
            guard bytes.count - cursor >= 12 else { return nil }
            let count = Int(number(bytes, cursor))
            guard count <= bytes.count - cursor - 12 else { return nil }
            let type = number(bytes, cursor + 4)
            let body = cursor + 8
            let isIntact = LoomInflater.crc32(bytes[(cursor + 4)..<(body + count)]) == number(bytes, body + count)
            let isOptional = type & 0x2000_0000 != 0
            cursor = body + count + 4
            guard isIntact else {
                if isOptional { continue }
                return nil
            }
            switch type {
            case header:
                guard body == 16 else { return nil }
            case palette:
                guard count % 3 == 0, count > 0, count <= 768, png.colors.isEmpty else { return nil }
                png.colors = Array(bytes[body..<(body + count)])
            case transparency:
                png.clear = Array(bytes[body..<(body + count)])
            case data:
                compressed += bytes[body..<(body + count)]
            case end:
                isFinished = true
            default:
                guard isOptional else { return nil }
            }
        }
        return png.decode(compressed, maxDimension: maxDimension)
    }

    private init?(header: ArraySlice<UInt8>, maxSourcePixels: Int, keepsAlpha: Bool) {
        let bytes = Array(header)
        let width = Int(Self.number(bytes, 0))
        let height = Int(Self.number(bytes, 4))
        let depths = [0: [1, 2, 4, 8, 16], 2: [8, 16], 3: [1, 2, 4, 8], 4: [8, 16], 6: [8, 16]]
        guard width >= 1, height >= 1, width <= 16384, height <= 16384, width * height <= maxSourcePixels,
              depths[Int(bytes[9])]?.contains(Int(bytes[8])) == true, bytes[10] == 0, bytes[11] == 0, bytes[12] <= 1 else { return nil }
        self.width = width
        self.height = height
        depth = Int(bytes[8])
        kind = Int(bytes[9])
        channels = [1, 0, 3, 1, 2, 0, 4][Int(bytes[9])]
        isInterlaced = bytes[12] == 1
        self.keepsAlpha = keepsAlpha
    }

    private static func number(_ bytes: [UInt8], _ index: Int) -> UInt32 {
        bytes[index..<(index + 4)].reduce(0) { $0 << 8 | UInt32($1) }
    }

    private func decode(_ compressed: [UInt8], maxDimension: Int) -> Image? {
        guard kind != 3 || !colors.isEmpty else { return nil }
        let bits = channels * depth
        var size = 0
        let passes = (isInterlaced ? Self.interlacedPasses : Self.wholeImage).compactMap { pass -> (pass: Pass, columns: Int, rows: Int, stride: Int, start: Int)? in
            let columns = (width - pass.x + pass.stepX - 1) / pass.stepX
            let rows = (height - pass.y + pass.stepY - 1) / pass.stepY
            guard columns > 0, rows > 0 else { return nil }
            let stride = (columns * bits + 7) / 8 + 1
            let start = size
            size += rows * stride
            return (pass, columns, rows, stride, start)
        }
        guard var raw = LoomInflater.zlib(compressed, expected: size) else { return nil }
        for (_, _, rows, stride, start) in passes {
            for row in 0..<rows {
                guard Self.unfilter(&raw, at: start + row * stride, count: stride - 1, distance: max(1, bits / 8), hasRowAbove: row > 0) else { return nil }
            }
        }
        return Image.render(width: width, height: height, maxDimension: maxDimension) { [raw] y, pixels, offset in
            for (pass, columns, _, stride, start) in passes where y >= pass.y && (y - pass.y) % pass.stepY == 0 {
                let row = start + (y - pass.y) / pass.stepY * stride + 1
                if depth == 8 && pass.stepX == 1 && (kind == 6 || (kind == 2 && clear.isEmpty)) {
                    for column in 0..<columns {
                        let source = row + column * channels
                        let alpha = kind == 6 ? Int(raw[source + 3]) : 255
                        store(Int(raw[source]), Int(raw[source + 1]), Int(raw[source + 2]), alpha, &pixels, offset + column * 4)
                    }
                    continue
                }
                for column in 0..<columns {
                    write(raw, row: row, column: column, to: &pixels, at: offset + (pass.x + column * pass.stepX) * 4)
                }
            }
        }
    }

    private static func unfilter(_ raw: inout [UInt8], at start: Int, count: Int, distance: Int, hasRowAbove: Bool) -> Bool {
        let filter = raw[start]
        guard filter <= 4 else { return false }
        if filter == 0 { return true }
        let row = start + 1
        for index in 0..<count {
            let left = index >= distance ? Int(raw[row + index - distance]) : 0
            let above = hasRowAbove ? Int(raw[row + index - count - 1]) : 0
            let guess: Int
            switch filter {
            case 1: guess = left
            case 2: guess = above
            case 3: guess = (left + above) / 2
            default:
                let corner = hasRowAbove && index >= distance ? Int(raw[row + index - count - 1 - distance]) : 0
                let toLeft = abs(above - corner), toAbove = abs(left - corner), toCorner = abs(left + above - 2 * corner)
                guess = toLeft <= toAbove && toLeft <= toCorner ? left : (toAbove <= toCorner ? above : corner)
            }
            raw[row + index] = raw[row + index] &+ UInt8(guess)
        }
        return true
    }

    private func sample(_ raw: [UInt8], _ row: Int, _ index: Int) -> Int {
        switch depth {
        case 8: return Int(raw[row + index])
        case 16: return Int(raw[row + index * 2]) << 8 | Int(raw[row + index * 2 + 1])
        default:
            let bit = index * depth
            return Int(raw[row + bit / 8]) >> (8 - depth - bit % 8) & ((1 << depth) - 1)
        }
    }

    private func isClear(_ values: Int...) -> Bool {
        clear.count == values.count * 2 && values.indices.allSatisfy { Int(clear[$0 * 2]) << 8 | Int(clear[$0 * 2 + 1]) == values[$0] }
    }

    private func write(_ raw: [UInt8], row: Int, column: Int, to pixels: inout [UInt8], at target: Int) {
        let first = sample(raw, row, column * channels)
        if kind == 3 {
            guard first * 3 + 2 < colors.count else {
                store(0, 0, 0, 255, &pixels, target)
                return
            }
            store(Int(colors[first * 3]), Int(colors[first * 3 + 1]), Int(colors[first * 3 + 2]), first < clear.count ? Int(clear[first]) : 255, &pixels, target)
            return
        }
        let top = (1 << depth) - 1
        func byte(_ value: Int) -> Int { depth == 8 ? value : (value * 255 + top / 2) / top }
        switch kind {
        case 0:
            let gray = byte(first)
            store(gray, gray, gray, !clear.isEmpty && isClear(first) ? 0 : 255, &pixels, target)
        case 4:
            let gray = byte(first)
            store(gray, gray, gray, byte(sample(raw, row, column * 2 + 1)), &pixels, target)
        default:
            let green = sample(raw, row, column * channels + 1)
            let blue = sample(raw, row, column * channels + 2)
            let alpha = kind == 6 ? byte(sample(raw, row, column * 4 + 3)) : (!clear.isEmpty && isClear(first, green, blue) ? 0 : 255)
            store(byte(first), byte(green), byte(blue), alpha, &pixels, target)
        }
    }

    private func store(_ red: Int, _ green: Int, _ blue: Int, _ alpha: Int, _ pixels: inout [UInt8], _ target: Int) {
        let alpha = keepsAlpha ? alpha : 255
        pixels[target] = UInt8((red * alpha + 127) / 255)
        pixels[target + 1] = UInt8((green * alpha + 127) / 255)
        pixels[target + 2] = UInt8((blue * alpha + 127) / 255)
        pixels[target + 3] = UInt8(alpha)
    }
}

extension GLTFPNG.Image {
    static func render(width: Int, height: Int, maxDimension: Int, row draw: (Int, inout [UInt8], Int) -> Void) -> Self {
        guard maxDimension >= 1, max(width, height) > maxDimension else {
            var pixels = [UInt8](repeating: 0, count: width * height * 4)
            for y in 0..<height { draw(y, &pixels, y * width * 4) }
            return Self(width: width, height: height, pixels: pixels)
        }
        var pixels = [UInt8](repeating: 0, count: width * 4)
        var current = -1
        let scale = Double(maxDimension) / Double(max(width, height))
        let columns = Self.shares(width, max(1, Int((Double(width) * scale).rounded())))
        let rows = Self.shares(height, max(1, Int((Double(height) * scale).rounded())))
        var result = Self(width: columns.count, height: rows.count, pixels: [])
        result.pixels.reserveCapacity(columns.count * rows.count * 4)
        var line = [SIMD4<Float>](repeating: .zero, count: columns.count)
        for row in rows {
            for index in line.indices { line[index] = .zero }
            for (y, height) in row {
                if current != y {
                    draw(y, &pixels, 0)
                    current = y
                }
                for (x, column) in columns.enumerated() {
                    var sum = line[x]
                    for (source, width) in column {
                        let pixel = SIMD4(pixels[source * 4], pixels[source * 4 + 1], pixels[source * 4 + 2], pixels[source * 4 + 3])
                        sum += SIMD4<Float>(pixel) * width * height
                    }
                    line[x] = sum
                }
            }
            for sum in line {
                for channel in 0..<4 {
                    let whole = Int(sum[channel]), level = sum[channel] - Float(whole) >= 0.5 ? whole + 1 : whole
                    result.pixels.append(UInt8(min(255, max(0, level))))
                }
            }
        }
        return result
    }

    private static func shares(_ source: Int, _ target: Int) -> [[(Int, Float)]] {
        let step = Double(source) / Double(target)
        return (0..<target).map { index in
            let from = Double(index) * step
            let to = min(Double(source), Double(index + 1) * step)
            return (Int(from)..<max(Int(from) + 1, min(source, Int(to.rounded(.up))))).map { place in
                (place, Float((min(to, Double(place + 1)) - max(from, Double(place))) / step))
            }
        }
    }
}
