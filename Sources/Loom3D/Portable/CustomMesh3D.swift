import LoomCore
import LoomSIMD

enum CustomMesh3D {
    static let maxVertices = 65_536
    static let maxIndices = 196_608
    static let maxCoordinate: Float = 1e6

    static func data(_ value: Value) -> MeshData? {
        guard case let .record(r) = value, let positions = floats(r["positions"], limit: maxVertices * 3), !positions.isEmpty, positions.count % 3 == 0 else { return nil }
        let count = positions.count / 3
        var indices: [UInt32] = []
        if let list = r["indices"]?.asList {
            guard list.count <= maxIndices, list.count % 3 == 0 else { return nil }
            indices.reserveCapacity(list.count)
            for item in list {
                guard let i = item.asInt, i >= 0, i < count else { return nil }
                indices.append(UInt32(i))
            }
        } else {
            guard count % 3 == 0 else { return nil }
            indices = (0 ..< UInt32(count)).map { $0 }
        }
        guard !indices.isEmpty else { return nil }
        let normals = floats(r["normals"], limit: count * 3)
        guard normals == nil || normals?.count == count * 3 else { return nil }
        let colors = floats(r["colors"], limit: count * 4)
        guard colors == nil || colors?.count == count * 4 else { return nil }
        func point(_ i: Int) -> F3 { F3(positions[i * 3], positions[i * 3 + 1], positions[i * 3 + 2]) }
        var smooth = [F3](repeating: F3(0, 0, 0), count: normals == nil ? count : 0)
        if normals == nil {
            for t in stride(from: 0, to: indices.count, by: 3) {
                let a = Int(indices[t]), b = Int(indices[t + 1]), c = Int(indices[t + 2])
                let n = simd_cross(point(b) - point(a), point(c) - point(a))
                smooth[a] += n
                smooth[b] += n
                smooth[c] += n
            }
        }
        func channel(_ v: Float) -> UInt32 { UInt32((min(max(v, 0), 1) * 255).rounded()) }
        var m = MeshData()
        m.vertices.reserveCapacity(count)
        for i in 0 ..< count {
            let n = normals.map { F3($0[i * 3], $0[i * 3 + 1], $0[i * 3 + 2]) } ?? smooth[i]
            let length = (n * n).sum().squareRoot()
            let color = colors.map { channel($0[i * 4]) | channel($0[i * 4 + 1]) << 8 | channel($0[i * 4 + 2]) << 16 | channel($0[i * 4 + 3]) << 24 } ?? Primitives.white
            m.vertices.append(Vertex3D(point(i), length > 0 ? n / length : F3(0, 1, 0), color))
        }
        m.indices = indices
        m.computeBounds()
        return m.isValidForUpload ? m : nil
    }

    private static func floats(_ value: Value?, limit: Int) -> [Float]? {
        guard let list = value?.asList, list.count <= limit else { return nil }
        var out: [Float] = []
        out.reserveCapacity(list.count)
        for item in list {
            guard let d = item.asDouble, d.isFinite, abs(d) <= Double(maxCoordinate) else { return nil }
            out.append(Float(d))
        }
        return out
    }
}
