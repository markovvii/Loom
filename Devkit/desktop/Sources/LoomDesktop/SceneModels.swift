#if os(Linux) || os(Windows)
import Foundation
import Loom3D
import protocol LoomUI.LoomModelAssetSource

final class SceneModels: LoomModelAssetSource {
    let modelAssetScope = UUID().uuidString
    private var payloads: [String: Data] = [:]

    init(_ manifest: URL) throws {
        let data = try Self.read(manifest, limit: 1 << 20)
        let paths = try JSONDecoder().decode([String: String].self, from: data)
        guard paths.count <= 64 else { throw Failure("--models accepts at most 64 models") }
        var remaining = ModelLibrary.limits(for: .app).maxPayloadBytes
        for (name, path) in paths {
            guard (1...200).contains(name.utf8.count) else { throw Failure("--models requires names of 1 to 200 bytes") }
            let file = URL(fileURLWithPath: path, relativeTo: manifest.deletingLastPathComponent())
            let payload = try Self.read(file, limit: remaining)
            guard ModelLibrary.asset(named: name, sourceScope: modelAssetScope, data: payload, trust: .app) != nil else {
                throw Failure("--models expected a LoomModelPayload for \(name)")
            }
            payloads[name] = payload
            remaining -= payload.count
        }
    }

    private static func read(_ file: URL, limit: Int) throws -> Data {
        let info = try file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard info.isRegularFile == true, let size = info.fileSize, size > 0, size <= limit else {
            throw Failure("--models expected a nonempty file of at most \(limit) bytes at \(file.path)")
        }
        let input = try FileHandle(forReadingFrom: file)
        defer { try? input.close() }
        guard let data = try input.read(upToCount: size + 1), data.count == size else {
            throw Failure("--models could not read \(file.path)")
        }
        return data
    }

    func modelPayloadData(named name: String) -> Data? { payloads[name] }
}
#endif
