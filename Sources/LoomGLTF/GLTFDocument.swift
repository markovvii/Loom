import Foundation
import LoomSIMD
import LoomModelPayload

typealias GF3 = SIMD3<Float>
typealias GF4 = SIMD4<Float>
typealias GM4 = simd_float4x4

struct GLTFNode {
    var name: String
    var children: [Int]
    var mesh: Int?
    var skin: Int?
    var t: GF3
    var r: GF4
    var s: GF3
    var weights: [Float]?
    var instances: GLTFInstances?
}

struct GLTFSkin {
    var joints: [Int]
    var inverseBind: [GM4]
}

struct GLTFJointEntry {
    let node: Int
    var inverseBind: GM4
    let name: String
    let parent: Int32
}

struct GLTFDocument {
    struct TextureKey: Hashable {
        let image: Int
        let keepsAlpha: Bool
    }

    let json: JObject
    let options: GLTFImportOptions
    let limits: ModelPreviewLimits
    let store: GLTFStore
    var nodes: [GLTFNode] = []
    var parent: [Int] = []
    var order: [Int] = []
    var global: [GM4] = []
    var inScene: [Bool] = []
    var skins: [GLTFSkin] = []
    var meshesJSON: [JObject] = []
    var materialsJSON: [JObject] = []
    var texturesJSON: [JObject] = []
    var imagesJSON: [JObject] = []
    var joints: [GLTFJointEntry] = []
    var canonical: [Int] = []
    var nodeJoints: [[Int]] = []
    var skinJointMap: [[UInt16]] = []
    var textures: [ModelPreviewPayload.Texture] = []
    var textureForImage: [TextureKey: Int32] = [:]
    private var baseColorUV: [Int: GLTFTextureCoordinates] = [:]
    private var metalRoughAverages: [Int: (Float, Float)] = [:]
    var textureBytes = 0
    var vertexTotal = 0
    var triangleTotal = 0

    init(_ container: GLTFContainer, options: GLTFImportOptions) throws {
        json = container.json
        self.options = options
        limits = options.limits
        store = try GLTFStore(json: container.json, bin: container.bin, options: options)
    }

    mutating func build() throws -> ModelPreviewPayload {
        try parseNodes()
        try parseScene()
        meshesJSON = try J.list(json, "meshes", max: max(1, limits.maxMeshes * 4), what: "meshes")
        materialsJSON = try J.list(json, "materials", max: limits.maxMaterials, what: "materials")
        texturesJSON = try J.list(json, "textures", max: options.maxImages, what: "textures")
        imagesJSON = try J.list(json, "images", max: options.maxImages, what: "images")
        try parseSkins()
        let animation = try GLTFAnimationSet(json: json, nodeCount: nodes.count, store: store, options: options)
        try buildSkeleton(animated: animation.animatedNodes)
        var materials: [ModelPreviewPayload.Material] = []
        materials.reserveCapacity(materialsJSON.count + 1)
        for (i, m) in materialsJSON.enumerated() {
            materials.append(try material(m, index: i))
        }
        var defaultMaterial: Int32 = -1
        var meshes: [ModelPreviewPayload.Mesh] = []
        for n in order where inScene[n] {
            guard let meshIndex = nodes[n].mesh else { continue }
            let primitives = try J.list(meshesJSON[meshIndex], "primitives", max: limits.maxMeshes, what: "primitives")
            let instances = nodes[n].instances
            let copies = instances?.count ?? 1
            var transforms: [GM4] = []
            for (pi, p) in primitives.enumerated() {
                let what = "mesh \(meshIndex) primitive \(pi)"
                guard var mesh = try primitive(p, node: n, meshIndex: meshIndex, what: what, copies: copies) else { continue }
                guard copies <= limits.maxMeshes - meshes.count else { throw GLTFError.limitExceeded("more than \(limits.maxMeshes) primitives") }
                if mesh.material < 0 {
                    if defaultMaterial < 0 {
                        defaultMaterial = Int32(materials.count)
                        materials.append(ModelPreviewPayload.Material(color: GF4(1, 1, 1, 1), metalness: 1, roughness: 1, texture: -1, lighting: .physicallyBased, isDoubleSided: false))
                    }
                    mesh.material = defaultMaterial
                }
                if let instances {
                    if transforms.isEmpty { transforms = try instances.transforms(store: store, world: bindTransform(for: n)) }
                    for transform in transforms {
                        var copy = mesh
                        try bake(&copy, transform: transform, what: what)
                        meshes.append(copy)
                    }
                } else {
                    meshes.append(mesh)
                }
            }
        }
        guard !meshes.isEmpty else { throw GLTFError.malformed("model has no triangle meshes") }
        var skeleton: ModelPreviewPayload.Skeleton?
        var clips: [ModelPreviewPayload.AnimationClip] = []
        if !joints.isEmpty {
            skeleton = ModelPreviewPayload.Skeleton(joints: joints.map { j in
                let node = nodes[j.node]
                return ModelPreviewPayload.Joint(name: j.name, parentIndex: j.parent, bindTranslation: node.t, bindRotation: node.r, bindScale: node.s, inverseBindMatrix: j.inverseBind)
            })
            clips = try animation.clips(nodeJoints: nodeJoints)
        }
        return ModelPreviewPayload(meshes: meshes, materials: materials, textures: textures, skeleton: skeleton, animations: clips)
    }

    private mutating func parseNodes() throws {
        let list = try J.list(json, "nodes", max: options.maxNodes, what: "nodes")
        let count = list.count
        nodes.reserveCapacity(count)
        parent = [Int](repeating: -1, count: count)
        for (i, o) in list.enumerated() {
            var children: [Int] = []
            if let raw = o["children"] {
                guard let arr = J.array(raw), arr.count <= count else { throw GLTFError.malformed("node \(i) children are invalid") }
                children.reserveCapacity(arr.count)
                for c in arr {
                    guard let ci = J.index(c), ci < count, ci != i else { throw GLTFError.malformed("node \(i) child is out of range") }
                    guard parent[ci] < 0 else { throw GLTFError.malformed("node \(ci) has more than one parent") }
                    parent[ci] = i
                    children.append(ci)
                }
            }
            var t = GF3(0, 0, 0), r = GF4(0, 0, 0, 1), s = GF3(1, 1, 1)
            if let m = o["matrix"] {
                guard let v = J.floats(m, count: 16) else { throw GLTFError.malformed("node \(i) matrix is invalid") }
                let mat = GM4(columns: (GF4(v[0], v[1], v[2], v[3]), GF4(v[4], v[5], v[6], v[7]), GF4(v[8], v[9], v[10], v[11]), GF4(v[12], v[13], v[14], v[15])))
                (t, r, s) = GLTFMath.decompose(mat)
            } else {
                if let raw = o["translation"] {
                    guard let v = J.floats(raw, count: 3) else { throw GLTFError.malformed("node \(i) translation is invalid") }
                    t = GF3(v[0], v[1], v[2])
                }
                if let raw = o["rotation"] {
                    guard let v = J.floats(raw, count: 4) else { throw GLTFError.malformed("node \(i) rotation is invalid") }
                    r = GLTFMath.normalized(GF4(v[0], v[1], v[2], v[3]))
                }
                if let raw = o["scale"] {
                    guard let v = J.floats(raw, count: 3) else { throw GLTFError.malformed("node \(i) scale is invalid") }
                    s = GF3(v[0], v[1], v[2])
                }
            }
            var weights: [Float]?
            if let raw = o["weights"] {
                guard let arr = J.array(raw), arr.count <= options.maxMorphTargets, let w = J.floats(raw, count: arr.count) else {
                    throw GLTFError.malformed("node \(i) weights are invalid")
                }
                weights = w
            }
            let mesh = try J.optionalIndex(o, "mesh", below: Int.max, what: "node \(i)")
            let skin = try J.optionalIndex(o, "skin", below: Int.max, what: "node \(i)")
            let instances = try GLTFInstances(node: o, index: i, store: store)
            nodes.append(GLTFNode(name: GLTFNames.sanitize(J.string(o["name"]), fallback: "node\(i)", maxBytes: limits.maxNameBytes), children: children, mesh: mesh, skin: skin, t: t, r: r, s: s, weights: weights, instances: instances))
        }
        let meshCount = (J.array(json["meshes"]))?.count ?? 0
        let skinCount = (J.array(json["skins"]))?.count ?? 0
        for (i, n) in nodes.enumerated() {
            if let m = n.mesh, m >= meshCount { throw GLTFError.malformed("node \(i) mesh is out of range") }
            if let s = n.skin, s >= skinCount { throw GLTFError.malformed("node \(i) skin is out of range") }
        }
        order.reserveCapacity(count)
        global = [GM4](repeating: matrix_identity_float4x4, count: count)
        var depth = [Int](repeating: 0, count: count)
        var stack: [Int] = []
        for root in (0 ..< count).reversed() where parent[root] < 0 { stack.append(root) }
        while let n = stack.popLast() {
            order.append(n)
            let local = GLTFMath.tqs(nodes[n].t, nodes[n].r, nodes[n].s)
            let p = parent[n]
            global[n] = p >= 0 ? global[p] * local : local
            if p >= 0 {
                depth[n] = depth[p] + 1
                guard depth[n] <= options.maxNodeDepth else { throw GLTFError.limitExceeded("node hierarchy is deeper than \(options.maxNodeDepth)") }
            }
            for c in nodes[n].children.reversed() { stack.append(c) }
        }
        guard order.count == count else { throw GLTFError.malformed("node hierarchy has a cycle") }
        for g in global {
            guard GLTFMath.isFinite(g) else { throw GLTFError.malformed("node transforms are not finite") }
        }
    }

    private mutating func parseScene() throws {
        let count = nodes.count
        inScene = [Bool](repeating: false, count: count)
        let scenes = try J.list(json, "scenes", max: 1024, what: "scenes")
        var roots: [Int] = []
        if scenes.isEmpty {
            roots = (0 ..< count).filter { parent[$0] < 0 }
        } else {
            let pick = try J.optionalIndex(json, "scene", below: scenes.count, what: "document") ?? 0
            if let raw = scenes[pick]["nodes"] {
                guard let arr = J.array(raw), arr.count <= count else { throw GLTFError.malformed("scene nodes are invalid") }
                for v in arr {
                    guard let i = J.index(v), i < count else { throw GLTFError.malformed("scene node is out of range") }
                    guard parent[i] < 0 else { throw GLTFError.malformed("scene node \(i) is not a root") }
                    roots.append(i)
                }
            }
        }
        for r in roots { inScene[r] = true }
        for n in order where parent[n] >= 0 && inScene[parent[n]] { inScene[n] = true }
    }

    private mutating func parseSkins() throws {
        let list = try J.list(json, "skins", max: 1024, what: "skins")
        skins.reserveCapacity(list.count)
        for (i, o) in list.enumerated() {
            guard let arr = J.array(o["joints"]), !arr.isEmpty, arr.count <= max(limits.maxJoints, 1024) else {
                throw GLTFError.malformed("skin \(i) joints are invalid")
            }
            var jointNodes: [Int] = []
            jointNodes.reserveCapacity(arr.count)
            for v in arr {
                guard let j = J.index(v), j < nodes.count else { throw GLTFError.malformed("skin \(i) joint is out of range") }
                jointNodes.append(j)
            }
            var ibms = [GM4](repeating: matrix_identity_float4x4, count: jointNodes.count)
            if let ai = try J.optionalIndex(o, "inverseBindMatrices", below: store.accessors.count, what: "skin \(i)") {
                guard store.count(ai) >= jointNodes.count else { throw GLTFError.malformed("skin \(i) has fewer inverse bind matrices than joints") }
                let f = try store.floats(ai, [.mat4], what: "skin \(i) inverseBindMatrices")
                for k in 0 ..< jointNodes.count {
                    let b = k * 16
                    ibms[k] = GM4(columns: (GF4(f[b], f[b + 1], f[b + 2], f[b + 3]), GF4(f[b + 4], f[b + 5], f[b + 6], f[b + 7]), GF4(f[b + 8], f[b + 9], f[b + 10], f[b + 11]), GF4(f[b + 12], f[b + 13], f[b + 14], f[b + 15])))
                }
            }
            skins.append(GLTFSkin(joints: jointNodes, inverseBind: ibms))
        }
    }

    private mutating func buildSkeleton(animated: Set<Int>) throws {
        let count = nodes.count
        var usedSkins = Set<Int>()
        for n in order where inScene[n] {
            if let s = nodes[n].skin, nodes[n].mesh != nil { usedSkins.insert(s) }
        }
        var meshBelow = [Bool](repeating: false, count: count)
        for n in order.reversed() {
            if inScene[n] && nodes[n].mesh != nil { meshBelow[n] = true }
            if meshBelow[n], parent[n] >= 0 { meshBelow[parent[n]] = true }
        }
        var needed = [Bool](repeating: false, count: count)
        for s in usedSkins.sorted() { for j in skins[s].joints { needed[j] = true } }
        for n in animated where n < count && meshBelow[n] { needed[n] = true }
        for n in order.reversed() where needed[n] && parent[n] >= 0 { needed[parent[n]] = true }
        canonical = [Int](repeating: -1, count: count)
        nodeJoints = [[Int]](repeating: [], count: count)
        for n in order where needed[n] {
            let p = parent[n] >= 0 ? Int32(canonical[parent[n]]) : -1
            canonical[n] = joints.count
            nodeJoints[n].append(joints.count)
            joints.append(GLTFJointEntry(node: n, inverseBind: GLTFMath.safeInverse(global[n]), name: nodes[n].name, parent: p))
            guard joints.count <= limits.maxJoints else { throw GLTFError.limitExceeded("more than \(limits.maxJoints) joints") }
        }
        var claimed = Set<Int>()
        for n in order where inScene[n] {
            guard let mesh = nodes[n].mesh else { continue }
            let primitives = try J.list(meshesJSON[mesh], "primitives", max: limits.maxMeshes, what: "primitives")
            let isSkinned = nodes[n].skin != nil && primitives.allSatisfy {
                let attributes = J.object($0["attributes"])
                return attributes?["JOINTS_0"] != nil && attributes?["WEIGHTS_0"] != nil
            }
            if !isSkinned { claimed.insert(rigidJoint(for: n)) }
        }
        skinJointMap = [[UInt16]](repeating: [], count: skins.count)
        for s in usedSkins.sorted() {
            var map = [UInt16](repeating: 0, count: skins[s].joints.count)
            for (k, node) in skins[s].joints.enumerated() {
                let ibm = skins[s].inverseBind[k]
                guard GLTFMath.isFinite(ibm) else { throw GLTFError.malformed("skin \(s) inverse bind matrix is not finite") }
                if claimed.insert(canonical[node]).inserted { joints[canonical[node]].inverseBind = ibm }
                if let found = nodeJoints[node].first(where: { GLTFMath.close(joints[$0].inverseBind, ibm) }) {
                    map[k] = UInt16(found)
                    continue
                }
                let base = joints[canonical[node]]
                let suffix = "~\(s)"
                let name = GLTFNames.sanitize(base.name, fallback: "joint\(joints.count)", maxBytes: max(1, limits.maxNameBytes / 2)) + suffix
                nodeJoints[node].append(joints.count)
                map[k] = UInt16(joints.count)
                joints.append(GLTFJointEntry(node: node, inverseBind: ibm, name: name, parent: base.parent))
                guard joints.count <= limits.maxJoints else { throw GLTFError.limitExceeded("more than \(limits.maxJoints) joints") }
            }
            skinJointMap[s] = map
        }
    }

    private func rigidJoint(for node: Int) -> Int {
        var n = node
        while n >= 0 {
            if canonical[n] >= 0 { return canonical[n] }
            n = parent[n]
        }
        return -1
    }

    private func bindTransform(for node: Int) -> GM4 {
        let rigid = rigidJoint(for: node)
        guard rigid >= 0 else { return global[node] }
        let joint = joints[rigid].node
        guard GLTFMath.finiteInverse(global[joint]) == nil else { return global[node] }
        var transform = matrix_identity_float4x4
        var n = node
        while n != joint {
            transform = GLTFMath.tqs(nodes[n].t, nodes[n].r, nodes[n].s) * transform
            n = parent[n]
        }
        return GLTFMath.translation(global[joint].columns.3) * transform
    }

    private mutating func primitive(_ p: JObject, node: Int, meshIndex: Int, what: String, copies: Int) throws -> ModelPreviewPayload.Mesh? {
        let mode = p["mode"] == nil ? 4 : try J.index(p["mode"]).orThrow("\(what) mode")
        guard mode <= 6 else { throw GLTFError.malformed("\(what) mode is invalid") }
        guard mode >= 4 else { return nil }
        guard let attributes = J.object(p["attributes"]) else { throw GLTFError.malformed("\(what) has no attributes") }
        let accessorCount = store.accessors.count
        let posIndex = try J.requiredIndex(attributes, "POSITION", below: accessorCount, what: what)
        let vc = store.count(posIndex)
        guard vc <= (limits.maxVertices - vertexTotal) / copies else { throw GLTFError.limitExceeded("more than \(limits.maxVertices) vertices") }
        let indexAccessor = try J.optionalIndex(p, "indices", below: accessorCount, what: what)
        let indexCount = indexAccessor.map { store.count($0) } ?? vc
        let triangles = mode == 4 ? indexCount / 3 : max(0, indexCount - 2)
        guard triangles <= (limits.maxTriangles - triangleTotal) / copies else { throw GLTFError.limitExceeded("more than \(limits.maxTriangles) triangles") }
        vertexTotal += vc * copies
        triangleTotal += triangles * copies
        var positions = try store.floats(posIndex, [.vec3], what: "\(what) POSITION")
        var normals: [Float] = []
        if let ni = try J.optionalIndex(attributes, "NORMAL", below: accessorCount, what: what) {
            guard store.count(ni) == vc else { throw GLTFError.malformed("\(what) NORMAL count differs from POSITION") }
            normals = try store.floats(ni, [.vec3], what: "\(what) NORMAL")
        }
        let material = try J.optionalIndex(p, "material", below: materialsJSON.count, what: what)
        let mapping = material.flatMap { baseColorUV[$0] }
        let uvs = try GLTFTextureCoordinates.read(mapping, attributes: attributes, store: store, vertexCount: vc, what: what)
        var cards: [Float] = []
        if let ci = try J.optionalIndex(attributes, "_CARD", below: accessorCount, what: what) {
            guard store.count(ci) == vc else { throw GLTFError.malformed("\(what) _CARD count differs from POSITION") }
            cards = try store.floats(ci, [.vec2], what: "\(what) _CARD")
        }
        try applyMorphs(p, node: node, meshIndex: meshIndex, vertexCount: vc, positions: &positions, normals: &normals, what: what)

        var indices: [UInt32]
        if let ii = indexAccessor {
            guard store.element(ii) == .scalar else { throw GLTFError.malformed("\(what) indices are not scalars") }
            indices = try store.uints(ii, [.scalar], what: "\(what) indices")
            let bound = UInt32(vc)
            for v in indices where v >= bound { throw GLTFError.malformed("\(what) index is out of range") }
        } else {
            indices = (0 ..< UInt32(vc)).map { $0 }
        }
        indices = GLTFMath.triangles(indices, mode: mode)
        guard !indices.isEmpty else { return nil }

        var jointIndices: [UInt16] = []
        var jointWeights: [Float] = []
        let transform: GM4?
        if let skin = nodes[node].skin, !skinJointMap[skin].isEmpty,
           let j0 = try J.optionalIndex(attributes, "JOINTS_0", below: accessorCount, what: what),
           let w0 = try J.optionalIndex(attributes, "WEIGHTS_0", below: accessorCount, what: what) {
            transform = nil
            var sets = [(j0, w0)]
            if let j1 = try J.optionalIndex(attributes, "JOINTS_1", below: accessorCount, what: what),
               let w1 = try J.optionalIndex(attributes, "WEIGHTS_1", below: accessorCount, what: what) {
                sets.append((j1, w1))
            }
            (jointIndices, jointWeights) = try skinWeights(sets, map: skinJointMap[skin], vertexCount: vc, what: what)
        } else {
            transform = bindTransform(for: node)
            let rigid = rigidJoint(for: node)
            if rigid >= 0 {
                jointIndices = [UInt16](repeating: 0, count: vc * 4)
                jointWeights = [Float](repeating: 0, count: vc * 4)
                let j = UInt16(rigid)
                var b = 0
                for _ in 0 ..< vc {
                    jointIndices[b] = j
                    jointWeights[b] = 1
                    b += 4
                }
            }
        }
        let materialIndex = Int32(material ?? -1)
        var mesh = ModelPreviewPayload.Mesh(positions: positions, normals: normals, texcoords: uvs, indices: indices, material: materialIndex, jointIndices: jointIndices, jointWeights: jointWeights, name: nodes[node].name, cards: cards)
        if nodes[node].instances == nil {
            try bake(&mesh, transform: transform, what: what)
        }
        return mesh
    }

    private static func cardScale(_ m: GM4) -> Double {
        let a0 = Double(m.columns.0.x), a1 = Double(m.columns.0.y), a2 = Double(m.columns.0.z)
        let b0 = Double(m.columns.1.x), b1 = Double(m.columns.1.y), b2 = Double(m.columns.1.z)
        let c0 = Double(m.columns.2.x), c1 = Double(m.columns.2.y), c2 = Double(m.columns.2.z)
        let det = a0 * (b1 * c2 - b2 * c1) - b0 * (a1 * c2 - a2 * c1) + c0 * (a1 * b2 - a2 * b1)
        return pow(abs(det), 1.0 / 3.0)
    }

    private func bake(_ mesh: inout ModelPreviewPayload.Mesh, transform: GM4?, what: String) throws {
        if let m = transform {
            GLTFMath.bake(m, positions: &mesh.positions, normals: &mesh.normals, indices: &mesh.indices)
        }
        if !mesh.cards.isEmpty {
            let scale = transform.map(Self.cardScale) ?? 1.0
            let limit = Double(ModelPreviewPayload.maxCardOffset)
            mesh.cards = mesh.cards.map { Float(min(max(Double($0) * scale, -limit), limit)) }
        }
        for v in mesh.positions where !(abs(v) <= ModelPreviewPayload.maxPositionMagnitude) {
            guard v.isFinite else { throw GLTFError.malformed("\(what) positions are not finite") }
            throw GLTFError.limitExceeded("\(what) positions are beyond ±\(ModelPreviewPayload.maxPositionMagnitude)")
        }
    }

    private func applyMorphs(_ p: JObject, node: Int, meshIndex: Int, vertexCount vc: Int, positions: inout [Float], normals: inout [Float], what: String) throws {
        guard let rawTargets = p["targets"] else { return }
        guard let targets = J.array(rawTargets), targets.count <= options.maxMorphTargets else { throw GLTFError.malformed("\(what) morph targets are invalid") }
        var weights = nodes[node].weights
        if weights == nil, let raw = meshesJSON[meshIndex]["weights"] {
            guard let arr = J.array(raw), arr.count <= options.maxMorphTargets, let w = J.floats(raw, count: arr.count) else { throw GLTFError.malformed("mesh \(meshIndex) weights are invalid") }
            weights = w
        }
        guard let weights else { return }
        for (k, raw) in targets.enumerated() where k < weights.count && weights[k] != 0 {
            guard let target = J.object(raw) else { throw GLTFError.malformed("\(what) morph target is not an object") }
            let w = weights[k]
            if let pi = try J.optionalIndex(target, "POSITION", below: store.accessors.count, what: "\(what) target \(k)") {
                guard store.count(pi) == vc else { throw GLTFError.malformed("\(what) target \(k) count differs from POSITION") }
                let d = try store.floats(pi, [.vec3], what: "\(what) target \(k) POSITION")
                for i in 0 ..< positions.count { positions[i] += w * d[i] }
            }
            if !normals.isEmpty, let ni = try J.optionalIndex(target, "NORMAL", below: store.accessors.count, what: "\(what) target \(k)") {
                guard store.count(ni) == vc else { throw GLTFError.malformed("\(what) target \(k) count differs from POSITION") }
                let d = try store.floats(ni, [.vec3], what: "\(what) target \(k) NORMAL")
                for i in 0 ..< normals.count { normals[i] += w * d[i] }
            }
        }
        for v in positions where !v.isFinite { throw GLTFError.malformed("\(what) morphed positions are not finite") }
        for v in normals where !v.isFinite { throw GLTFError.malformed("\(what) morphed normals are not finite") }
    }

    private func skinWeights(_ sets: [(Int, Int)], map: [UInt16], vertexCount vc: Int, what: String) throws -> ([UInt16], [Float]) {
        var js: [[UInt32]] = []
        var ws: [[Float]] = []
        for (ji, wi) in sets {
            guard store.count(ji) == vc, store.count(wi) == vc else { throw GLTFError.malformed("\(what) skin attribute count differs from POSITION") }
            js.append(try store.uints(ji, [.vec4], what: "\(what) JOINTS"))
            ws.append(try store.floats(wi, [.vec4], what: "\(what) WEIGHTS"))
        }
        var outJ = [UInt16](repeating: 0, count: vc * 4)
        var outW = [Float](repeating: 0, count: vc * 4)
        let fallback = map[0]
        var cj = [UInt16](repeating: 0, count: 8)
        var cw = [Float](repeating: 0, count: 8)
        for v in 0 ..< vc {
            var n = 0
            for s in 0 ..< js.count {
                for c in 0 ..< 4 {
                    let w = ws[s][v * 4 + c]
                    guard w > 0 else { continue }
                    let local = Int(js[s][v * 4 + c])
                    guard local < map.count else { throw GLTFError.malformed("\(what) joint index is out of range") }
                    cj[n] = map[local]
                    cw[n] = w
                    n += 1
                }
            }
            var picked = 0
            var sum: Float = 0
            while picked < 4 && picked < n {
                var best = picked
                for k in picked + 1 ..< max(picked + 1, n) where cw[k] > cw[best] { best = k }
                cj.swapAt(picked, best)
                cw.swapAt(picked, best)
                sum += cw[picked]
                picked += 1
            }
            let b = v * 4
            if sum <= 1e-6 {
                outJ[b] = fallback
                outW[b] = 1
                continue
            }
            for k in 0 ..< picked {
                outJ[b + k] = cj[k]
                outW[b + k] = cw[k] / sum
            }
        }
        return (outJ, outW)
    }

    private mutating func material(_ m: JObject, index: Int) throws -> ModelPreviewPayload.Material {
        let pbr = J.object(m["pbrMetallicRoughness"]) ?? [:]
        var color = GF4(1, 1, 1, 1)
        if let raw = pbr["baseColorFactor"] {
            guard let v = J.floats(raw, count: 4) else { throw GLTFError.malformed("material \(index) baseColorFactor is invalid") }
            color = GF4(GLTFMath.srgb(v[0]), GLTFMath.srgb(v[1]), GLTFMath.srgb(v[2]), min(1, max(0, v[3])))
        }
        var metal = Float(J.number(pbr["metallicFactor"]) ?? 1)
        var rough = Float(J.number(pbr["roughnessFactor"]) ?? 1)
        var texture: Int32 = -1
        if let raw = pbr["baseColorTexture"] {
            let what = "material \(index) baseColorTexture"
            guard let info = J.object(raw) else { throw GLTFError.malformed("\(what) is invalid") }
            let ti = try J.requiredIndex(info, "index", below: texturesJSON.count, what: what)
            baseColorUV[index] = try GLTFTextureCoordinates(info: info, material: index)
            texture = try loadTexture(ti, keepsAlpha: (J.string(m["alphaMode"]) ?? "OPAQUE") != "OPAQUE")
        }
        if let info = J.object(pbr["metallicRoughnessTexture"]), let ti = J.index(info["index"]), ti < texturesJSON.count,
           let averages = try averageMetalRough(ti) {
            rough *= averages.0
            metal *= averages.1
        }
        let extensions = J.object(m["extensions"]) ?? [:]
        let unlit = extensions["KHR_materials_unlit"] != nil
        metal = min(1, max(0, metal))
        rough = min(1, max(0, rough))
        let name = GLTFNames.sanitize(J.string(m["name"]), fallback: "", maxBytes: limits.maxNameBytes)
        return ModelPreviewPayload.Material(color: color, metalness: metal, roughness: rough, texture: texture, lighting: unlit ? .constant : .physicallyBased, isDoubleSided: J.bool(m["doubleSided"]) ?? false, name: name)
    }

    private func imageIndex(forTexture ti: Int) -> Int? {
        let t = texturesJSON[ti]
        if let s = J.index(t["source"]), s < imagesJSON.count { return s }
        if let ext = J.object(t["extensions"]), let webp = J.object(ext["EXT_texture_webp"]), let s = J.index(webp["source"]), s < imagesJSON.count { return s }
        return nil
    }

    private func imageData(_ ii: Int) throws -> Data? {
        let image = imagesJSON[ii]
        if let vi = try J.optionalIndex(image, "bufferView", below: store.views.count, what: "image \(ii)") {
            let length = store.views[vi].length
            guard length <= options.maxImageBytes else { return nil }
            return try store.viewBytes(vi)
        }
        guard let uri = J.string(image["uri"]) else { return nil }
        do {
            return try GLTFStore.load(uri: uri, maxBytes: options.maxImageBytes, options: options)
        } catch GLTFError.unsupported(_) {
            return nil
        } catch GLTFError.limitExceeded(_) {
            return nil
        }
    }

    private mutating func loadTexture(_ ti: Int, keepsAlpha: Bool) throws -> Int32 {
        guard let ii = imageIndex(forTexture: ti) else { return -1 }
        let key = TextureKey(image: ii, keepsAlpha: keepsAlpha)
        if let found = textureForImage[key] { return found }
        textureForImage[key] = -1
        let sibling = textureForImage[TextureKey(image: ii, keepsAlpha: !keepsAlpha)] ?? -1
        guard sibling >= 0 || textures.count < limits.maxTextures, let data = try imageData(ii),
              let decoded = GLTFImages.rgba(data, maxDimension: limits.maxTextureDimension, maxSourcePixels: options.maxSourceImagePixels, keepsAlpha: keepsAlpha) else { return -1 }
        if sibling >= 0, textures[Int(sibling)] == decoded {
            textureForImage[key] = sibling
            return sibling
        }
        guard textures.count < limits.maxTextures, textureBytes + decoded.pixels.count <= limits.maxTextureBytes else { return -1 }
        let index = Int32(textures.count)
        textures.append(decoded)
        textureBytes += decoded.pixels.count
        textureForImage[key] = index
        return index
    }

    private mutating func averageMetalRough(_ ti: Int) throws -> (Float, Float)? {
        guard let ii = imageIndex(forTexture: ti) else { return nil }
        if let cached = metalRoughAverages[ii] { return cached }
        guard let data = try imageData(ii),
              let small = GLTFImages.rgba(data, maxDimension: 32, maxSourcePixels: options.maxSourceImagePixels, keepsAlpha: false) else { return nil }
        var g: Float = 0, b: Float = 0
        guard (1...32).contains(small.width), (1...32).contains(small.height) else { return nil }
        let pixels = small.width * small.height
        guard small.pixels.count == pixels * 4 else { return nil }
        for offset in stride(from: small.pixels.startIndex, to: small.pixels.endIndex, by: 4) {
            g += Float(small.pixels[offset + 1])
            b += Float(small.pixels[offset + 2])
        }
        let scale = 1 / (255 * Float(max(1, pixels)))
        let averages = (g * scale, b * scale)
        let image = imagesJSON[ii]
        if options.resolveURI == nil || image["bufferView"] != nil || J.string(image["uri"])?.hasPrefix("data:") == true {
            metalRoughAverages[ii] = averages
        }
        return averages
    }
}

enum GLTFNames {
    static func sanitize(_ raw: String?, fallback: String, maxBytes: Int) -> String {
        guard let raw, !raw.isEmpty else { return fallback }
        var out = String.UnicodeScalarView()
        var bytes = 0
        for scalar in raw.unicodeScalars {
            let v = scalar.value
            let mapped: Unicode.Scalar = (v < 32 || v == 127 || v == 47 || v == 92) ? "_" : scalar
            let size = String(mapped).utf8.count
            guard bytes + size <= maxBytes else { break }
            out.append(mapped)
            bytes += size
        }
        let s = String(out)
        return s.isEmpty ? fallback : s
    }
}
