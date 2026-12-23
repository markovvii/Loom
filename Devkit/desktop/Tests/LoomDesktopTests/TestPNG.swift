import Foundation

enum TestPNG {
    struct Picture {
        let width: Int
        let height: Int
        let rgba: [UInt8]

        func rgb(_ x: Int, _ y: Int) -> (r: Int, g: Int, b: Int) {
            let i = (y * width + x) * 4
            return (Int(rgba[i]), Int(rgba[i + 1]), Int(rgba[i + 2]))
        }
    }

    static func decode(_ data: Data) -> Picture? {
        let bytes = [UInt8](data)
        guard bytes.count >= 33, Array(bytes[0..<8]) == [137, 80, 78, 71, 13, 10, 26, 10] else { return nil }
        func u32(_ i: Int) -> Int {
            (Int(bytes[i]) << 24) | (Int(bytes[i + 1]) << 16) | (Int(bytes[i + 2]) << 8) | Int(bytes[i + 3])
        }
        var width = 0, height = 0, colorType = 0
        var idat: [UInt8] = []
        var offset = 8
        while offset + 12 <= bytes.count {
            let length = u32(offset)
            let end = offset + 8 + length
            guard length >= 0, end + 4 <= bytes.count else { return nil }
            let tag = String(decoding: bytes[offset + 4..<offset + 8], as: UTF8.self)
            if tag == "IHDR", length >= 13 {
                width = u32(offset + 8)
                height = u32(offset + 12)
                colorType = Int(bytes[offset + 17])
            } else if tag == "IDAT" {
                idat.append(contentsOf: bytes[offset + 8..<end])
            } else if tag == "IEND" {
                break
            }
            offset = end + 4
        }
        guard width > 0, height > 0, colorType == 2 || colorType == 6, idat.count > 6 else { return nil }
        let bpp = colorType == 6 ? 4 : 3
        let stride = width * bpp
        guard let raw = inflate(Array(idat[2..<idat.count - 4]), expected: height * (stride + 1)) else { return nil }
        var previous = [UInt8](repeating: 0, count: stride)
        var rgba = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            let rowStart = y * (stride + 1)
            let filter = raw[rowStart]
            var row = Array(raw[rowStart + 1..<rowStart + 1 + stride])
            switch filter {
            case 0: break
            case 1:
                for i in bpp..<stride { row[i] = row[i] &+ row[i - bpp] }
            case 2:
                for i in 0..<stride { row[i] = row[i] &+ previous[i] }
            case 3:
                for i in 0..<stride {
                    let left = i >= bpp ? Int(row[i - bpp]) : 0
                    row[i] = row[i] &+ UInt8((left + Int(previous[i])) >> 1)
                }
            case 4:
                for i in 0..<stride {
                    let a = i >= bpp ? Int(row[i - bpp]) : 0
                    let b = Int(previous[i])
                    let c = i >= bpp ? Int(previous[i - bpp]) : 0
                    let p = a + b - c
                    let pa = abs(p - a), pb = abs(p - b), pc = abs(p - c)
                    let predictor = pa <= pb && pa <= pc ? a : (pb <= pc ? b : c)
                    row[i] = row[i] &+ UInt8(predictor)
                }
            default:
                return nil
            }
            previous = row
            for x in 0..<width {
                let s = x * bpp, d = (y * width + x) * 4
                rgba[d] = row[s]
                rgba[d + 1] = row[s + 1]
                rgba[d + 2] = row[s + 2]
                rgba[d + 3] = bpp == 4 ? row[s + 3] : 255
            }
        }
        return Picture(width: width, height: height, rgba: rgba)
    }

    private struct Bits {
        let data: [UInt8]
        var byte = 0
        var bit = 0

        mutating func read(_ count: Int) -> Int? {
            var value = 0
            for i in 0..<count {
                guard byte < data.count else { return nil }
                value |= ((Int(data[byte]) >> bit) & 1) << i
                bit += 1
                if bit == 8 { bit = 0; byte += 1 }
            }
            return value
        }

        mutating func align() {
            if bit != 0 { bit = 0; byte += 1 }
        }
    }

    private struct Tree {
        let counts: [Int]
        let symbols: [Int]

        init?(_ lengths: [Int]) {
            var counts = [Int](repeating: 0, count: 16)
            for l in lengths where l > 0 && l < 16 { counts[l] += 1 }
            var offsets = [Int](repeating: 0, count: 16)
            var total = 0
            for i in 1..<16 { offsets[i] = total; total += counts[i] }
            var symbols = [Int](repeating: 0, count: total)
            for (symbol, length) in lengths.enumerated() where length > 0 && length < 16 {
                symbols[offsets[length]] = symbol
                offsets[length] += 1
            }
            self.counts = counts
            self.symbols = symbols
        }

        func decode(_ bits: inout Bits) -> Int? {
            var code = 0, first = 0, index = 0
            for length in 1..<16 {
                guard let bit = bits.read(1) else { return nil }
                code |= bit
                let count = counts[length]
                if code - count < first { return symbols[index + code - first] }
                index += count
                first = (first + count) << 1
                code <<= 1
            }
            return nil
        }
    }

    private static func inflate(_ input: [UInt8], expected: Int) -> [UInt8]? {
        let lengthBase = [3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258]
        let lengthExtra = [0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0]
        let distanceBase = [1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577]
        let distanceExtra = [0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13]
        let codeOrder = [16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15]
        var bits = Bits(data: input)
        var out: [UInt8] = []
        out.reserveCapacity(expected)
        while true {
            guard let finalBlock = bits.read(1), let kind = bits.read(2) else { return nil }
            if kind == 0 {
                bits.align()
                guard bits.byte + 4 <= bits.data.count else { return nil }
                let len = Int(bits.data[bits.byte]) | (Int(bits.data[bits.byte + 1]) << 8)
                bits.byte += 4
                guard bits.byte + len <= bits.data.count else { return nil }
                out.append(contentsOf: bits.data[bits.byte..<bits.byte + len])
                bits.byte += len
            } else if kind == 1 || kind == 2 {
                let literalTree: Tree
                let distanceTree: Tree
                if kind == 1 {
                    let literals = (0..<288).map { $0 < 144 ? 8 : ($0 < 256 ? 9 : ($0 < 280 ? 7 : 8)) }
                    guard let lt = Tree(literals), let dt = Tree([Int](repeating: 5, count: 32)) else { return nil }
                    (literalTree, distanceTree) = (lt, dt)
                } else {
                    guard let hlit = bits.read(5), let hdist = bits.read(5), let hclen = bits.read(4) else { return nil }
                    var codeLengths = [Int](repeating: 0, count: 19)
                    for i in 0..<(hclen + 4) {
                        guard let v = bits.read(3) else { return nil }
                        codeLengths[codeOrder[i]] = v
                    }
                    guard let codeTree = Tree(codeLengths) else { return nil }
                    let total = hlit + 257 + hdist + 1
                    var lengths: [Int] = []
                    while lengths.count < total {
                        guard let sym = codeTree.decode(&bits) else { return nil }
                        if sym < 16 {
                            lengths.append(sym)
                        } else if sym == 16 {
                            guard let rep = bits.read(2), let last = lengths.last else { return nil }
                            lengths.append(contentsOf: repeatElement(last, count: rep + 3))
                        } else if sym == 17 {
                            guard let rep = bits.read(3) else { return nil }
                            lengths.append(contentsOf: repeatElement(0, count: rep + 3))
                        } else if sym == 18 {
                            guard let rep = bits.read(7) else { return nil }
                            lengths.append(contentsOf: repeatElement(0, count: rep + 11))
                        } else {
                            return nil
                        }
                    }
                    guard let lt = Tree(Array(lengths[0..<hlit + 257])),
                          let dt = Tree(Array(lengths[hlit + 257..<total])) else { return nil }
                    (literalTree, distanceTree) = (lt, dt)
                }
                while true {
                    guard let sym = literalTree.decode(&bits) else { return nil }
                    if sym < 256 {
                        out.append(UInt8(sym))
                    } else if sym == 256 {
                        break
                    } else {
                        let li = sym - 257
                        guard li < lengthBase.count, let le = bits.read(lengthExtra[li]),
                              let di = distanceTree.decode(&bits), di < distanceBase.count,
                              let de = bits.read(distanceExtra[di]) else { return nil }
                        let length = lengthBase[li] + le, distance = distanceBase[di] + de
                        guard distance > 0, distance <= out.count else { return nil }
                        for _ in 0..<length { out.append(out[out.count - distance]) }
                    }
                }
            } else {
                return nil
            }
            if finalBlock == 1 { break }
        }
        return out.count == expected ? out : nil
    }
}
