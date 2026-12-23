struct GLTFJPEG {
    private struct Plane {
        let name: UInt8
        let horizontal: Int
        let vertical: Int
        let tableIndex: Int
        var width = 0
        var height = 0
        var columns = 0
        var rows = 0
        var table: [Int] = []
        var coefficients: [Int16] = []
        var samples: [UInt8] = []
        var precision = [Int](repeating: -1, count: 64)
        var prediction = 0
        var dcTable = 0
        var acTable = 0
    }

    private struct Scan {
        var planes: [Int] = []
        var first = 0
        var last = 63
        var high = 0
        var low = 0
    }

    private static let zigzag = [0, 1, 8, 16, 9, 2, 3, 10, 17, 24, 32, 25, 18, 11, 4, 5, 12, 19, 26, 33, 40, 48, 41, 34, 27, 20, 13, 6, 7, 14, 21, 28,
                                 35, 42, 49, 56, 57, 50, 43, 36, 29, 22, 15, 23, 30, 37, 44, 51, 58, 59, 52, 45, 38, 31, 39, 46, 53, 60, 61, 54, 47, 55, 62, 63]

    private let bytes: [UInt8]
    private let maxSourcePixels: Int
    private var cursor = 2
    private var width = 0
    private var height = 0
    private var isProgressive = false
    private var planes: [Plane] = []
    private var maxHorizontal = 1
    private var maxVertical = 1
    private var restartInterval = 0
    private var quantization = [[Int]](repeating: [], count: 4)
    private var dcTables = [GLTFJPEGCode?](repeating: nil, count: 4)
    private var acTables = [GLTFJPEGCode?](repeating: nil, count: 4)
    private var isJFIF = false
    private var adobeTransform: UInt8?

    static func rgba(_ bytes: [UInt8], maxSourcePixels: Int, maxDimension: Int = .max) -> GLTFPNG.Image? {
        guard bytes.count > 4, bytes[0] == 0xFF, bytes[1] == 0xD8 else { return nil }
        var jpeg = GLTFJPEG(bytes: bytes, maxSourcePixels: maxSourcePixels)
        guard jpeg.readSegments() else { return nil }
        return jpeg.image(maxDimension: maxDimension)
    }

    private init(bytes: [UInt8], maxSourcePixels: Int) {
        self.bytes = bytes
        self.maxSourcePixels = maxSourcePixels
    }

    private func number(_ index: Int) -> Int { Int(bytes[index]) << 8 | Int(bytes[index + 1]) }

    private mutating func nextMarker() -> UInt8? {
        while cursor + 1 < bytes.count {
            if bytes[cursor] == 0xFF, bytes[cursor + 1] != 0, bytes[cursor + 1] != 0xFF {
                cursor += 2
                return bytes[cursor - 1]
            }
            cursor += 1
        }
        return nil
    }

    private mutating func readSegments() -> Bool {
        while let marker = nextMarker() {
            if marker == 0xD9 { break }
            if marker == 0x01 || (0xD0...0xD7).contains(marker) { continue }
            guard cursor + 2 <= bytes.count, number(cursor) >= 2, cursor + number(cursor) <= bytes.count else { return false }
            let body = (cursor + 2)..<(cursor + number(cursor))
            cursor = body.upperBound
            let isRead: Bool
            switch marker {
            case 0xC0, 0xC1, 0xC2: isRead = readFrame(body, isProgressive: marker == 0xC2)
            case 0xC4: isRead = readCodes(body)
            case 0xDB: isRead = readQuantization(body)
            case 0xDA: isRead = readScan(body)
            case 0xDD:
                isRead = body.count == 2
                if isRead { restartInterval = number(body.lowerBound) }
            case 0xE0:
                if bytes[body].starts(with: [0x4A, 0x46, 0x49, 0x46, 0]) { isJFIF = true }
                isRead = true
            case 0xEE:
                if body.count >= 12, bytes[body].starts(with: [0x41, 0x64, 0x6F, 0x62, 0x65]) { adobeTransform = bytes[body.lowerBound + 11] }
                isRead = true
            case 0xE1...0xEF, 0xFE: isRead = true
            default: isRead = false
            }
            guard isRead else { return false }
        }
        return !planes.isEmpty && planes.allSatisfy { $0.precision[0] >= 0 }
    }

    private mutating func readFrame(_ body: Range<Int>, isProgressive: Bool) -> Bool {
        let start = body.lowerBound
        guard planes.isEmpty, body.count >= 6, bytes[start] == 8 else { return false }
        height = number(start + 1)
        width = number(start + 3)
        let count = Int(bytes[start + 5])
        guard width >= 1, height >= 1, width <= 16384, height <= 16384, width * height <= maxSourcePixels,
              count == 1 || count == 3, body.count == 6 + count * 3 else { return false }
        self.isProgressive = isProgressive
        var found = (0..<count).map { index -> Plane in
            let at = start + 6 + index * 3
            return Plane(name: bytes[at], horizontal: Int(bytes[at + 1] >> 4), vertical: Int(bytes[at + 1] & 15), tableIndex: Int(bytes[at + 2]))
        }
        guard Set(found.map(\.name)).count == count,
              found.allSatisfy({ (1...4).contains($0.horizontal) && (1...4).contains($0.vertical) && $0.tableIndex < 4 }) else { return false }
        maxHorizontal = found.map(\.horizontal).max() ?? 1
        maxVertical = found.map(\.vertical).max() ?? 1
        guard found.allSatisfy({ maxHorizontal % $0.horizontal == 0 && maxVertical % $0.vertical == 0 }) else { return false }
        for index in found.indices {
            let plane = found[index]
            found[index].width = Self.divide(width * plane.horizontal, maxHorizontal)
            found[index].height = Self.divide(height * plane.vertical, maxVertical)
            found[index].columns = Self.divide(width, maxHorizontal * 8) * plane.horizontal
            found[index].rows = Self.divide(height, maxVertical * 8) * plane.vertical
        }
        guard found.reduce(0, { $0 + Self.divide($1.width, 8) * Self.divide($1.height, 8) }) <= bytes.count * 8 else { return false }
        for index in found.indices {
            let count = found[index].columns * found[index].rows * 64
            if isProgressive {
                found[index].coefficients = [Int16](repeating: 0, count: count)
            } else {
                found[index].samples = [UInt8](repeating: 128, count: count)
            }
        }
        planes = found
        return true
    }

    private static func divide(_ value: Int, _ step: Int) -> Int { (value + step - 1) / step }

    private mutating func readQuantization(_ body: Range<Int>) -> Bool {
        var at = body.lowerBound
        while at < body.upperBound {
            let index = Int(bytes[at] & 15), size = Int(bytes[at] >> 4) + 1
            guard index < 4, size <= 2, at + 1 + 64 * size <= body.upperBound else { return false }
            var table = [Int](repeating: 0, count: 64)
            for place in 0..<64 { table[Self.zigzag[place]] = size == 1 ? Int(bytes[at + 1 + place]) : number(at + 1 + place * 2) }
            quantization[index] = table
            at += 1 + 64 * size
        }
        return true
    }

    private mutating func readCodes(_ body: Range<Int>) -> Bool {
        var at = body.lowerBound
        while at < body.upperBound {
            guard at + 17 <= body.upperBound else { return false }
            let index = Int(bytes[at] & 15), kind = bytes[at] >> 4
            let counts = bytes[(at + 1)..<(at + 17)].map { Int($0) }
            let symbols = counts.reduce(0, +)
            guard index < 4, kind <= 1, at + 17 + symbols <= body.upperBound,
                  let code = GLTFJPEGCode(counts: counts, symbols: Array(bytes[(at + 17)..<(at + 17 + symbols)])) else { return false }
            if kind == 0 { dcTables[index] = code } else { acTables[index] = code }
            at += 17 + symbols
        }
        return true
    }

    private mutating func readScan(_ body: Range<Int>) -> Bool {
        let start = body.lowerBound
        guard !planes.isEmpty, body.count >= 1 else { return false }
        let count = Int(bytes[start])
        guard count >= 1, count <= planes.count, body.count == 4 + count * 2 else { return false }
        var scan = Scan()
        for index in 0..<count {
            guard let plane = planes.firstIndex(where: { $0.name == bytes[start + 1 + index * 2] }), !scan.planes.contains(plane) else { return false }
            let tables = bytes[start + 2 + index * 2]
            planes[plane].dcTable = Int(tables >> 4)
            planes[plane].acTable = Int(tables & 15)
            guard planes[plane].dcTable < 4, planes[plane].acTable < 4 else { return false }
            if planes[plane].table.isEmpty { planes[plane].table = quantization[planes[plane].tableIndex] }
            guard !planes[plane].table.isEmpty else { return false }
            scan.planes.append(plane)
        }
        if isProgressive {
            let tail = body.upperBound - 3
            scan.first = Int(bytes[tail])
            scan.last = Int(bytes[tail + 1])
            scan.high = Int(bytes[tail + 2] >> 4)
            scan.low = Int(bytes[tail + 2] & 15)
            guard scan.first == 0 ? scan.last == 0 : (count == 1 && scan.last >= scan.first && scan.last <= 63),
                  scan.low <= 13, scan.high == 0 || scan.high == scan.low + 1 else { return false }
        }
        let known = scan.high == 0 ? -1 : scan.high
        for index in scan.planes {
            for place in scan.first...scan.last {
                guard planes[index].precision[place] == known else { return false }
                planes[index].precision[place] = scan.low
            }
        }
        let needsDC = scan.first == 0 && scan.high == 0, needsAC = scan.last > 0
        guard scan.planes.allSatisfy({ (!needsDC || dcTables[planes[$0].dcTable] != nil) && (!needsAC || acTables[planes[$0].acTable] != nil) }) else { return false }
        return decode(scan)
    }

    private mutating func decode(_ scan: Scan) -> Bool {
        let isInterleaved = scan.planes.count > 1
        let only = scan.planes[0]
        let across = isInterleaved ? Self.divide(width, maxHorizontal * 8) : Self.divide(planes[only].width, 8)
        let down = isInterleaved ? Self.divide(height, maxVertical * 8) : Self.divide(planes[only].height, 8)
        let codes = planes.map { (dcTables[$0.dcTable] ?? .empty, acTables[$0.acTable] ?? .empty) }
        var reader = GLTFJPEGReader(bytes: bytes, cursor: cursor)
        var work = GLTFJPEGBlock()
        var endOfBand = 0
        var restarts: UInt8 = 0
        for index in scan.planes { planes[index].prediction = 0 }
        for unit in 0..<(across * down) {
            if restartInterval > 0, unit > 0, unit % restartInterval == 0 {
                cursor = reader.cursor
                guard nextMarker() == 0xD0 + restarts else { return false }
                restarts = (restarts + 1) % 8
                reader = GLTFJPEGReader(bytes: bytes, cursor: cursor)
                endOfBand = 0
                for index in scan.planes { planes[index].prediction = 0 }
            }
            let column = unit % across, row = unit / across
            for index in scan.planes {
                let horizontal = isInterleaved ? planes[index].horizontal : 1, vertical = isInterleaved ? planes[index].vertical : 1
                for y in 0..<vertical {
                    for x in 0..<horizontal {
                        let line = row * vertical + y, place = column * horizontal + x, block = (line * planes[index].columns + place) * 64
                        let isRead: Bool
                        if !isProgressive {
                            isRead = Self.readBlock(&reader, codes[index], &planes[index], &work, line: line, column: place)
                        } else if scan.first == 0 {
                            isRead = Self.readDC(&reader, codes[index].0, scan, &planes[index], block)
                        } else if scan.high == 0 {
                            isRead = Self.readAC(&reader, codes[index].1, scan, &endOfBand, &planes[index].coefficients, block)
                        } else {
                            isRead = Self.refineAC(&reader, codes[index].1, scan, &endOfBand, &planes[index].coefficients, block)
                        }
                        guard isRead, !reader.isOverrun else { return false }
                    }
                }
            }
        }
        cursor = reader.cursor
        return true
    }

    private static func readBlock(_ reader: inout GLTFJPEGReader, _ codes: (GLTFJPEGCode, GLTFJPEGCode), _ plane: inout Plane, _ work: inout GLTFJPEGBlock, line: Int, column: Int) -> Bool {
        guard let size = reader.symbol(codes.0), size <= 15 else { return false }
        plane.prediction += reader.signed(size)
        work.put(Int(Int16(truncatingIfNeeded: plane.prediction)) * plane.table[0], at: 0)
        var place = 1
        while place < 64 {
            guard let symbol = reader.symbol(codes.1) else { return false }
            let run = symbol >> 4, size = symbol & 15
            if size == 0 {
                if run < 15 { break }
                place += 16
                continue
            }
            place += run
            guard place < 64 else { return false }
            let index = zigzag[place]
            work.put(Int(Int16(truncatingIfNeeded: reader.signed(size))) * plane.table[index], at: index)
            place += 1
        }
        let stride = plane.columns * 8
        work.draw(to: &plane.samples, at: line * 8 * stride + column * 8, stride: stride)
        return true
    }

    private static func readDC(_ reader: inout GLTFJPEGReader, _ code: GLTFJPEGCode, _ scan: Scan, _ plane: inout Plane, _ block: Int) -> Bool {
        if scan.high > 0 {
            if reader.bits(1) == 1 { plane.coefficients[block] |= 1 << Int16(scan.low) }
            return true
        }
        guard let size = reader.symbol(code), size <= 15 else { return false }
        plane.prediction += reader.signed(size)
        plane.coefficients[block] = Int16(truncatingIfNeeded: plane.prediction << scan.low)
        return true
    }

    private static func readAC(_ reader: inout GLTFJPEGReader, _ code: GLTFJPEGCode, _ scan: Scan, _ endOfBand: inout Int,
                               _ coefficients: inout [Int16], _ block: Int) -> Bool {
        if endOfBand > 0 {
            endOfBand -= 1
            return true
        }
        var place = scan.first
        while place <= scan.last {
            guard let symbol = reader.symbol(code) else { return false }
            let run = symbol >> 4, size = symbol & 15
            if size == 0 {
                if run < 15 {
                    endOfBand = (1 << run) + reader.bits(run) - 1
                    break
                }
                place += 16
                continue
            }
            place += run
            guard place <= scan.last else { return false }
            coefficients[block + zigzag[place]] = Int16(truncatingIfNeeded: reader.signed(size) << scan.low)
            place += 1
        }
        return true
    }

    private static func refineAC(_ reader: inout GLTFJPEGReader, _ code: GLTFJPEGCode, _ scan: Scan, _ endOfBand: inout Int,
                                 _ coefficients: inout [Int16], _ block: Int) -> Bool {
        let step = Int16(1) << Int16(scan.low)
        func refine(_ index: Int) {
            guard reader.bits(1) == 1, coefficients[index] & step == 0 else { return }
            coefficients[index] = coefficients[index] >= 0 ? coefficients[index] &+ step : coefficients[index] &- step
        }
        var place = scan.first
        if endOfBand == 0 {
            while place <= scan.last {
                guard let symbol = reader.symbol(code) else { return false }
                var run = symbol >> 4
                let size = symbol & 15
                var value: Int16 = 0
                if size == 1 {
                    value = reader.bits(1) == 1 ? step : -step
                } else if size > 1 {
                    return false
                } else if run < 15 {
                    endOfBand = (1 << run) + reader.bits(run)
                    break
                }
                while place <= scan.last {
                    let index = block + zigzag[place]
                    if coefficients[index] != 0 {
                        refine(index)
                    } else if run == 0 {
                        if value != 0 { coefficients[index] = value }
                        place += 1
                        break
                    } else {
                        run -= 1
                    }
                    place += 1
                }
            }
        }
        if endOfBand > 0 {
            while place <= scan.last {
                let index = block + zigzag[place]
                if coefficients[index] != 0 { refine(index) }
                place += 1
            }
            endOfBand -= 1
        }
        return true
    }

    private var isRGB: Bool {
        guard planes.count == 3, !isJFIF else { return false }
        if let adobeTransform { return adobeTransform == 0 }
        return planes.map(\.name) == [82, 71, 66]
    }

    private mutating func image(maxDimension: Int) -> GLTFPNG.Image {
        for index in planes.indices where isProgressive {
            planes[index].samples = GLTFJPEGTransform.samples(planes[index].coefficients, planes[index].table, columns: planes[index].columns, rows: planes[index].rows)
            planes[index].coefficients = []
        }
        var lines = planes.map { _ in [UInt8](repeating: 0, count: width + 8) }
        let isRGB = isRGB
        return GLTFPNG.Image.render(width: width, height: height, maxDimension: maxDimension) { y, pixels, start in
            for index in planes.indices { expand(planes[index], row: y, to: &lines[index]) }
            Self.write(lines, isRGB: isRGB, width: width, to: &pixels, at: start)
        }
    }

    private static func write(_ lines: [[UInt8]], isRGB: Bool, width: Int, to pixels: inout [UInt8], at start: Int) {
        let first = lines[0], second = lines.count > 1 ? lines[1] : first, third = lines.count > 1 ? lines[2] : first
        var target = start
        for x in 0..<width {
            if lines.count == 1 || isRGB {
                pixels[target] = first[x]
                pixels[target + 1] = second[x]
                pixels[target + 2] = third[x]
            } else {
                let level = Int(first[x]), blue = Int(second[x]) - 128, red = Int(third[x]) - 128
                pixels[target] = GLTFJPEGTransform.byte(level + (91881 * red + 32768) >> 16)
                pixels[target + 1] = GLTFJPEGTransform.byte(level + (32768 - 22554 * blue - 46802 * red) >> 16)
                pixels[target + 2] = GLTFJPEGTransform.byte(level + (116130 * blue + 32768) >> 16)
            }
            pixels[target + 3] = 255
            target += 4
        }
    }

    private func expand(_ plane: Plane, row: Int, to line: inout [UInt8]) {
        let across = maxHorizontal / plane.horizontal, down = maxVertical / plane.vertical
        let stride = plane.columns * 8
        let near = row / down * stride, samples = plane.samples
        let isSmoothAcross = across == 2 && down <= 2 && plane.width > 2
        if isSmoothAcross || (across == 1 && down == 2) {
            let isUpper = row % 2 == 0
            let other = down == 1 ? near : min(plane.height - 1, max(0, row / 2 + (isUpper ? -1 : 1))) * stride
            if across == 1 {
                for x in 0..<width { line[x] = UInt8((Int(samples[near + x]) * 3 + Int(samples[other + x]) + (isUpper ? 1 : 2)) >> 2) }
                return
            }
            func value(_ x: Int) -> Int { down == 1 ? Int(samples[near + x]) : Int(samples[near + x]) * 3 + Int(samples[other + x]) }
            let shift = down == 1 ? 2 : 4, left = down == 1 ? 1 : 8, right = down == 1 ? 2 : 7
            var before = value(0), middle = before
            for x in 0..<plane.width {
                let after = x == plane.width - 1 ? middle : value(x + 1)
                line[x * 2] = UInt8(truncatingIfNeeded: (middle * 3 + before + left) >> shift)
                line[x * 2 + 1] = UInt8(truncatingIfNeeded: (middle * 3 + after + right) >> shift)
                (before, middle) = (middle, after)
            }
            return
        }
        for x in 0..<width { line[x] = samples[near + x / across] }
    }
}

struct GLTFJPEGCode {
    static let empty = GLTFJPEGCode()

    fileprivate var short = [UInt16](repeating: 0, count: 512)
    fileprivate var limits = [Int](repeating: 0, count: 17)
    fileprivate var offsets = [Int](repeating: 0, count: 17)
    fileprivate var symbols: [UInt8] = []

    private init() {}

    init?(counts: [Int], symbols: [UInt8]) {
        guard symbols.count <= 256 else { return nil }
        self.symbols = symbols
        var code = 0, index = 0
        for length in 1...16 {
            let count = counts[length - 1]
            guard code + count <= 1 << length else { return nil }
            offsets[length] = index - code
            if length <= 9 {
                for place in 0..<count {
                    let start = (code + place) << (9 - length)
                    for entry in start..<(start + 1 << (9 - length)) { short[entry] = UInt16(length) << 8 | UInt16(symbols[index + place]) }
                }
            }
            code += count
            index += count
            limits[length] = code << (16 - length)
            code <<= 1
        }
    }
}

struct GLTFJPEGReader {
    private let bytes: [UInt8]
    private(set) var cursor: Int
    private var buffer: UInt64 = 0
    private var available = 0
    private var padding = 0

    init(bytes: [UInt8], cursor: Int) {
        self.bytes = bytes
        self.cursor = cursor
    }

    var isOverrun: Bool { available < padding }

    private mutating func fill() {
        while available <= 48 {
            var byte: UInt8 = 0
            if cursor < bytes.count, bytes[cursor] != 0xFF {
                byte = bytes[cursor]
                cursor += 1
            } else if cursor + 1 < bytes.count, bytes[cursor + 1] == 0 {
                byte = 0xFF
                cursor += 2
            } else {
                padding += 8
            }
            buffer = buffer << 8 | UInt64(byte)
            available += 8
        }
    }

    mutating func bits(_ count: Int) -> Int {
        guard count > 0 else { return 0 }
        if available < count { fill() }
        available -= count
        return Int(truncatingIfNeeded: buffer >> UInt64(available)) & ((1 << count) - 1)
    }

    mutating func signed(_ size: Int) -> Int {
        guard size > 0 else { return 0 }
        let value = bits(size)
        return value < 1 << (size - 1) ? value - (1 << size) + 1 : value
    }

    mutating func symbol(_ code: GLTFJPEGCode) -> Int? {
        if available < 16 { fill() }
        let next = Int(truncatingIfNeeded: buffer >> UInt64(available - 16)) & 0xFFFF
        let entry = code.short[next >> 7]
        if entry != 0 {
            available -= Int(entry >> 8)
            return Int(entry & 0xFF)
        }
        for length in 1...16 where next < code.limits[length] {
            available -= length
            return Int(code.symbols[code.offsets[length] + next >> (16 - length)])
        }
        return nil
    }
}

enum GLTFJPEGTransform {
    static func byte(_ value: Int) -> UInt8 { UInt8(min(255, max(0, value))) }

    static func samples(_ coefficients: [Int16], _ table: [Int], columns: Int, rows: Int) -> [UInt8] {
        let stride = columns * 8
        var result = [UInt8](repeating: 0, count: stride * rows * 8)
        var work = GLTFJPEGBlock()
        for row in 0..<rows {
            for column in 0..<columns {
                let block = (row * columns + column) * 64
                for index in 0..<64 where coefficients[block + index] != 0 { work.put(Int(coefficients[block + index]) * table[index], at: index) }
                work.draw(to: &result, at: row * 8 * stride + column * 8, stride: stride)
            }
        }
        return result
    }
}

struct GLTFJPEGBlock {
    private typealias Lines<Scalar: SIMDScalar> = (SIMD8<Scalar>, SIMD8<Scalar>, SIMD8<Scalar>, SIMD8<Scalar>, SIMD8<Scalar>, SIMD8<Scalar>, SIMD8<Scalar>, SIMD8<Scalar>)

    private static let mostForShortNumbers = 1 << 15

    private var lines = [SIMD8<Int32>](repeating: .zero, count: 8)
    private var reach = 0
    private var isFlat = true

    mutating func put(_ value: Int, at index: Int) {
        lines[index >> 3][index & 7] = Int32(truncatingIfNeeded: value)
        reach += abs(value)
        if index > 0 { isFlat = false }
    }

    mutating func draw(to samples: inout [UInt8], at corner: Int, stride: Int) {
        if isFlat {
            let value = GLTFJPEGTransform.byte((Int(lines[0][0]) << 2 + 16) >> 5 + 128)
            for y in 0..<8 {
                let start = corner + y * stride
                for x in start..<start + 8 { samples[x] = value }
            }
            lines[0] = .zero
        } else {
            if reach <= Self.mostForShortNumbers {
                Self.write(Self.transformed(lines, Int32.self), &samples, corner, stride)
            } else {
                Self.write(Self.transformed(lines, Int64.self), &samples, corner, stride)
            }
            for index in 0..<8 { lines[index] = .zero }
        }
        (reach, isFlat) = (0, true)
    }

    @inline(__always)
    private static func write<Scalar: FixedWidthInteger & SIMDScalar>(_ v: Lines<Scalar>, _ samples: inout [UInt8], _ corner: Int, _ stride: Int) {
        for y in 0..<8 {
            let start = corner + y * stride
            let row = SIMD8(v.0[y], v.1[y], v.2[y], v.3[y], v.4[y], v.5[y], v.6[y], v.7[y]) &+ 128
            let bytes = SIMD8<UInt8>(truncatingIfNeeded: pointwiseMin(pointwiseMax(row, .zero), SIMD8(repeating: 255)))
            for x in 0..<8 { samples[start + x] = bytes[x] }
        }
    }

    @inline(__always)
    private static func transformed<Scalar: FixedWidthInteger & SIMDScalar>(_ lines: [SIMD8<Int32>], _: Scalar.Type) -> Lines<Scalar> {
        func line(_ index: Int) -> SIMD8<Scalar> { SIMD8(truncatingIfNeeded: lines[index]) }
        let v = turn((line(0), line(1), line(2), line(3), line(4), line(5), line(6), line(7)), scale: 11)
        func column(_ x: Int) -> SIMD8<Scalar> { SIMD8(v.0[x], v.1[x], v.2[x], v.3[x], v.4[x], v.5[x], v.6[x], v.7[x]) }
        return turn((column(0), column(1), column(2), column(3), column(4), column(5), column(6), column(7)), scale: 18)
    }

    @inline(__always)
    private static func turn<Scalar: FixedWidthInteger & SIMDScalar>(_ v: Lines<Scalar>, scale: Scalar) -> Lines<Scalar> {
        let shared = (v.2 &+ v.6) &* 4433
        let even2 = shared &- v.6 &* 15137, even3 = shared &+ v.2 &* 6270
        let even0 = (v.0 &+ v.4) &<< 13, even1 = (v.0 &- v.4) &<< 13
        let a0 = even0 &+ even3, a3 = even0 &- even3, a1 = even1 &+ even2, a2 = even1 &- even2
        let mix = (v.7 &+ v.3 &+ v.5 &+ v.1) &* 9633
        let z1 = (v.7 &+ v.1) &* -7373, z2 = (v.5 &+ v.3) &* -20995
        let z3 = (v.7 &+ v.3) &* -16069 &+ mix, z4 = (v.5 &+ v.1) &* -3196 &+ mix
        let b0 = v.7 &* 2446 &+ z1 &+ z3, b1 = v.5 &* 16819 &+ z2 &+ z4
        let b2 = v.3 &* 25172 &+ z2 &+ z3, b3 = v.1 &* 12299 &+ z1 &+ z4
        let half: Scalar = 1 << (scale - 1)
        return ((a0 &+ b3 &+ half) &>> scale, (a1 &+ b2 &+ half) &>> scale, (a2 &+ b1 &+ half) &>> scale, (a3 &+ b0 &+ half) &>> scale,
                (a3 &- b0 &+ half) &>> scale, (a2 &- b1 &+ half) &>> scale, (a1 &- b2 &+ half) &>> scale, (a0 &- b3 &+ half) &>> scale)
    }
}
