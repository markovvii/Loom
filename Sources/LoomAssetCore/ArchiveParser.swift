import Foundation
import LoomAssetWire
import LoomWireBytes
#if canImport(zlib)
import zlib
#elseif canImport(LoomZlib)
import LoomZlib
#endif

public enum LoomAssetArchiveParser {
    private struct Entry {
        let name: String
        let offset: Int
        let payload: Range<Int>
        let method: Int
        let crc: Int
        let size: Int
        let hasDescriptor: Bool

        func validate(in data: Data, endingAt end: Int) throws {
            let failure = LoomAssetArchivePayload.Failure.malformed
            let start = payload.upperBound
            if !hasDescriptor {
                guard start == end, data.word(offset + 14) == crc,
                      data.word(offset + 18) == payload.count, data.word(offset + 22) == size else { throw failure }
                return
            }
            guard data.word(offset + 14) == 0, data.word(offset + 18) == 0, data.word(offset + 22) == 0 else { throw failure }
            let fields: Int
            switch end - start {
            case 12:
                fields = start
            case 16:
                guard data.word(start) == 0x08074b50 else { throw failure }
                fields = start + 4
            default:
                throw failure
            }
            guard data.word(fields) == crc, data.word(fields + 4) == payload.count,
                  data.word(fields + 8) == size else { throw failure }
        }

        func decode(_ data: Data) throws -> Data {
            let bytes = data[payload]
            let value: Data
            if method == 0 {
                value = Data(bytes)
            } else {
                guard let inflated = ArchiveCompression.inflateRaw(bytes, length: size) else {
                    throw LoomAssetArchivePayload.Failure.malformed
                }
                value = inflated
            }
            guard ArchiveCompression.checksum(value) == crc else { throw LoomAssetArchivePayload.Failure.malformed }
            return value
        }
    }

    public static func files(_ input: Data) throws -> [String: Data] {
        let failure = LoomAssetArchivePayload.Failure.malformed
        guard (22...LoomAssetArchivePayload.maximumInputBytes).contains(input.count) else { throw failure }
        let data = input.startIndex == 0 ? input : Data(input)
        let end = data.count - 22
        guard data.word(end) == 0x06054b50,
              data.short(end + 4) == 0, data.short(end + 6) == 0, data.short(end + 20) == 0 else { throw failure }
        let count = data.short(end + 10)
        let start = data.word(end + 16)
        guard (1...LoomAssetArchivePayload.maximumFiles).contains(count), data.short(end + 8) == count,
              start <= end, start + data.word(end + 12) == end else { throw failure }
        var cursor = start
        var entries: [Entry] = []
        entries.reserveCapacity(count)
        var names = Set<String>()
        var remaining = LoomAssetArchivePayload.maximumInputBytes
        for _ in 0..<count {
            guard cursor + 46 <= end, data.word(cursor) == 0x02014b50 else { throw failure }
            let flags = data.short(cursor + 8)
            let method = data.short(cursor + 10)
            let crc = data.word(cursor + 16)
            let packed = data.word(cursor + 20)
            let size = data.word(cursor + 24)
            let nameLength = data.short(cursor + 28)
            let extraLength = data.short(cursor + 30)
            let commentLength = data.short(cursor + 32)
            let attributes = data.word(cursor + 38) >> 16
            let offset = data.word(cursor + 42)
            let nameStart = cursor + 46
            let next = nameStart + nameLength + extraLength + commentLength
            guard flags & ~0x080e == 0, [0, 8].contains(method), size <= remaining,
                  method != 0 || packed == size,
                  (1...LoomAssetArchivePayload.maximumNameBytes).contains(nameLength), next <= end,
                  data.short(cursor + 34) == 0, [0, 0x8000].contains(attributes & 0xf000),
                  offset + 30 <= start, data.word(offset) == 0x04034b50,
                  data.short(offset + 6) == flags, data.short(offset + 8) == method,
                  data.short(offset + 26) == nameLength else { throw failure }
            let body = offset + 30 + nameLength + data.short(offset + 28)
            guard body <= start, packed <= start - body else { throw failure }
            let nameBytes = data[nameStart..<(nameStart + nameLength)]
            guard nameBytes.elementsEqual(data[(offset + 30)..<(offset + 30 + nameLength)]),
                  let name = LoomWireBytes.text(nameBytes),
                  LoomAssetArchivePayload.validPath(name), names.insert(name.lowercased()).inserted,
                  size <= LoomAssetArchivePayload.byteLimit(for: name) else { throw failure }
            entries.append(Entry(name: name, offset: offset, payload: body..<(body + packed), method: method,
                                 crc: crc, size: size, hasDescriptor: flags & 0x0008 != 0))
            remaining -= size
            cursor = next
        }
        guard cursor == end else { throw failure }
        entries.sort { $0.offset < $1.offset }
        guard entries.first?.offset == 0 else { throw failure }
        var boundary = start
        for entry in entries.reversed() {
            try entry.validate(in: data, endingAt: boundary)
            boundary = entry.offset
        }
        var files: [String: Data] = [:]
        for entry in entries { files[entry.name] = try entry.decode(data) }
        return files
    }

    public static func installedFiles(_ data: Data) throws -> [String: Data] {
        guard data.count <= LoomAssetServiceInterface.Operation.installedPackage.maxInputBytes,
              let package = try PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
              let files = package["files"] as? [String: Data] else {
            throw LoomAssetArchivePayload.Failure.malformed
        }
        return files
    }
}

private enum ArchiveCompression {
    static func checksum(_ data: Data) -> Int {
        #if canImport(zlib) || canImport(LoomZlib)
        return Int(crc32(0, Array(data), UInt32(data.count)))
        #else
        return Int(LoomInflater.crc32(Array(data)[...]))
        #endif
    }

    static func inflateRaw(_ input: Data, length: Int) -> Data? {
        guard !input.isEmpty, input.count <= LoomAssetArchivePayload.maximumInputBytes,
              (0...LoomAssetArchivePayload.maximumInputBytes).contains(length) else { return nil }
        #if canImport(zlib) || canImport(LoomZlib)
        var output = [UInt8](repeating: 0, count: length + 1)
        var wrapped: [UInt8] = [0x78, 0x01]
        wrapped.reserveCapacity(input.count + 6)
        wrapped.append(contentsOf: input)
        var unverifiedCount = uLong(wrapped.count)
        var decoded = uLongf(output.count)
        _ = uncompress2(&output, &decoded, wrapped, &unverifiedCount)
        guard decoded == length else { return nil }

        let sum = adler32(1, output, UInt32(length))
        for shift in [24, 16, 8, 0] { wrapped.append(UInt8(truncatingIfNeeded: sum >> shift)) }
        var consumed = uLong(wrapped.count)
        var written = uLongf(output.count)
        let result = uncompress2(&output, &written, wrapped, &consumed)
        guard result == Z_OK, consumed == wrapped.count, written == length else { return nil }
        return Data(output.prefix(length))
        #else
        return LoomInflater.raw(Array(input)[...], expected: length).map { Data($0) }
        #endif
    }
}

private extension Data {
    func short(_ offset: Int) -> Int {
        Int(LoomWireBytes.word(self, at: offset, as: UInt16.self))
    }

    func word(_ offset: Int) -> Int {
        Int(LoomWireBytes.word(self, at: offset, as: UInt32.self))
    }
}
