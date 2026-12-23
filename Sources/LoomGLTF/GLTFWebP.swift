struct GLTFWebP {
    private static let riff: UInt32 = 0x5249_4646
    private static let webp: UInt32 = 0x5745_4250
    private static let extended: UInt32 = 0x5650_3858
    private static let alpha: UInt32 = 0x414C_5048
    private static let lossy: UInt32 = 0x5650_3820
    private static let lossless: UInt32 = 0x5650_384C

    static func rgba(_ bytes: [UInt8], maxSourcePixels: Int, maxDimension: Int = .max, keepsAlpha: Bool = true) -> GLTFPNG.Image? {
        guard bytes.count >= 20, tag(bytes, 0) == riff, tag(bytes, 8) == webp else { return nil }
        let end = number(bytes, 4, 4) + 8
        guard end <= bytes.count else { return nil }
        var cursor = 12
        var canvas: (width: Int, height: Int)?
        var alphaBody: Range<Int>?
        while end - cursor >= 8 {
            let body = cursor + 8
            let count = number(bytes, cursor + 4, 4)
            guard count <= end - body else { return nil }
            let chunk = body..<(body + count)
            switch tag(bytes, cursor) {
            case extended:
                guard canvas == nil, cursor == 12, count >= 10, bytes[body] & 2 == 0 else { return nil }
                canvas = (number(bytes, body + 4, 3) + 1, number(bytes, body + 7, 3) + 1)
            case alpha:
                guard canvas != nil else { return nil }
                alphaBody = alphaBody ?? chunk
            case lossy:
                guard var frame = GLTFWebPLossy(bytes, chunk, maxSourcePixels: maxSourcePixels),
                      canvas.map({ $0 == (frame.width, frame.height) }) ?? true else { return nil }
                var opacity: [UInt8] = []
                if let alphaBody {
                    guard let plane = opacityPlane(bytes, alphaBody, width: frame.width, height: frame.height) else { return nil }
                    opacity = plane
                }
                guard frame.decode() else { return nil }
                return frame.image(opacity: keepsAlpha ? opacity : [], maxDimension: maxDimension)
            case lossless:
                return losslessImage(bytes, chunk, canvas, maxSourcePixels: maxSourcePixels, maxDimension: maxDimension, keepsAlpha: keepsAlpha)
            default:
                guard canvas != nil else { return nil }
            }
            cursor = body + count + count % 2
        }
        return nil
    }

    static func number(_ bytes: [UInt8], _ index: Int, _ count: Int) -> Int {
        (0..<count).reduce(0) { $0 | Int(bytes[index + $1]) << ($1 * 8) }
    }

    private static func tag(_ bytes: [UInt8], _ index: Int) -> UInt32 {
        bytes[index..<(index + 4)].reduce(0) { $0 << 8 | UInt32($1) }
    }

    private static func losslessImage(_ bytes: [UInt8], _ chunk: Range<Int>, _ canvas: (width: Int, height: Int)?, maxSourcePixels: Int, maxDimension: Int, keepsAlpha: Bool) -> GLTFPNG.Image? {
        var reader = GLTFWebPBits(bytes, chunk)
        guard reader.bits(8) == 0x2F else { return nil }
        let width = reader.bits(14) + 1
        let height = reader.bits(14) + 1
        guard reader.bits(4) & 14 == 0, !reader.isOverrun, width * height <= maxSourcePixels, canvas.map({ $0 == (width, height) }) ?? true,
              let colors = GLTFWebPLossless.pixels(&reader, width: width, height: height) else { return nil }
        return GLTFPNG.Image.render(width: width, height: height, maxDimension: maxDimension) { row, pixels, start in
            let source = row * width
            for column in 0..<width {
                let color = colors[source + column]
                store(color >> 16 & 255, color >> 8 & 255, color & 255, keepsAlpha ? color >> 24 : 255, &pixels, start + column * 4)
            }
        }
    }

    @inline(__always)
    static func store(_ red: UInt32, _ green: UInt32, _ blue: UInt32, _ alpha: UInt32, _ pixels: inout [UInt8], _ target: Int) {
        pixels[target] = UInt8(truncatingIfNeeded: (red &* alpha &+ 127) / 255)
        pixels[target + 1] = UInt8(truncatingIfNeeded: (green &* alpha &+ 127) / 255)
        pixels[target + 2] = UInt8(truncatingIfNeeded: (blue &* alpha &+ 127) / 255)
        pixels[target + 3] = UInt8(truncatingIfNeeded: alpha)
    }

    private static func opacityPlane(_ bytes: [UInt8], _ chunk: Range<Int>, width: Int, height: Int) -> [UInt8]? {
        guard chunk.count > 1 else { return nil }
        let header = bytes[chunk.lowerBound]
        guard header >> 4 & 3 <= 1 else { return nil }
        let body = (chunk.lowerBound + 1)..<chunk.upperBound
        var plane: [UInt8]
        switch header & 3 {
        case 0:
            guard body.count >= width * height else { return nil }
            plane = Array(bytes[body.prefix(width * height)])
        case 1:
            var reader = GLTFWebPBits(bytes, body)
            guard let colors = GLTFWebPLossless.pixels(&reader, width: width, height: height) else { return nil }
            plane = colors.map { UInt8(truncatingIfNeeded: $0 >> 8) }
        default: return nil
        }
        let filter = header >> 2 & 3
        guard filter > 0 else { return plane }
        for index in 1..<width { plane[index] = plane[index] &+ plane[index - 1] }
        for row in 1..<height {
            let start = row * width
            plane[start] = plane[start] &+ plane[start - width]
            for index in (start + 1)..<(start + width) {
                let guess: UInt8
                switch filter {
                case 1: guess = plane[index - 1]
                case 2: guess = plane[index - width]
                default: guess = UInt8(clamping: Int(plane[index - 1]) + Int(plane[index - width]) - Int(plane[index - width - 1]))
                }
                plane[index] = plane[index] &+ guess
            }
        }
        return plane
    }
}
