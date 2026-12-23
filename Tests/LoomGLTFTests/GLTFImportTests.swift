import XCTest
import LoomSIMD
import LoomUI
import LoomModelPayload
import Loom3D
@testable import LoomGLTF

final class GLTFImportTests: XCTestCase {
    static let demo = DemoGLTF3D.glb()

    func triangleWriter(mode: Int = 4, indices: [UInt16]? = [0, 1, 2]) -> GLTFWriter {
        var w = GLTFWriter()
        let pos = w.floats([0, 0, 0, 1, 0, 0, 0, 1, 0, 1, 1, 0], type: "VEC3", minMax: true)
        var prim: [String: Any] = ["attributes": ["POSITION": pos], "mode": mode]
        if let indices { prim["indices"] = w.uint16(indices, type: "SCALAR") }
        w.meshes = [["primitives": [prim]]]
        w.nodes = [["mesh": 0]]
        w.sceneNodes = [0]
        return w
    }

    func json(_ object: [String: Any]) -> Data {
        try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }

    func expectError(_ data: Data, options: GLTFImportOptions = .standard, file: StaticString = #filePath, line: UInt = #line, _ match: (GLTFError) -> Bool) {
        do {
            _ = try GLTFImporter.payload(from: data, options: options)
            XCTFail("expected an error", file: file, line: line)
        } catch let e as GLTFError {
            XCTAssertTrue(match(e), "unexpected \(e)", file: file, line: line)
        } catch {
            XCTFail("unexpected \(error)", file: file, line: line)
        }
    }

    func isMalformed(_ e: GLTFError) -> Bool { if case .malformed = e { return true }; return false }
    func isLimit(_ e: GLTFError) -> Bool { if case .limitExceeded = e { return true }; return false }
    func isUnsupported(_ e: GLTFError) -> Bool { if case .unsupported = e { return true }; return false }

    func testDemoImportsWithSkeletonClipsMaterialsAndTexture() throws {
        let payload = try GLTFImporter.payload(from: Self.demo)
        let joints = try XCTUnwrap(payload.skeleton).joints
        XCTAssertEqual(joints.count, 19)
        XCTAssertEqual(joints[0].name, "robot")
        XCTAssertEqual(joints[0].parentIndex, -1)
        XCTAssertTrue(joints.contains { $0.name == "rightHand" })
        XCTAssertTrue(joints.contains { $0.name == "antenna" })
        XCTAssertEqual(payload.meshes.count, 5)
        XCTAssertTrue(payload.meshes.allSatisfy { $0.isSkinned })
        XCTAssertEqual(Set(payload.animations.map(\.name)), Set(DemoGLTF3D.clipNames))
        XCTAssertEqual(payload.materials.count, 4)
        XCTAssertEqual(payload.materials[3].lighting, .constant)
        XCTAssertEqual(payload.materials[2].texture, 0)
        XCTAssertEqual(payload.textures.count, 1)
        XCTAssertEqual(payload.textures[0].width, 256)
        XCTAssertEqual(payload.textures[0].height, 128)
        XCTAssertEqual(payload.materials[0].metalness, 0.55, accuracy: 1e-4)
        XCTAssertEqual(payload.materials[0].color.x, 0xE9 / 255.0, accuracy: 0.01)
        XCTAssertNoThrow(try payload.validate(limits: .plugin))
        XCTAssertNoThrow(try ModelPreviewPayload.decode(payload.encoded(), limits: .plugin))
    }

    func testUnalignedGLBSlicePreservesAllPayloadSections() throws {
        let glb = DemoGLTF3D.glb()
        let framed = Data([1, 2, 3]) + glb + Data([4, 5])
        let slice = framed[3..<(3 + glb.count)]
        XCTAssertTrue(GLTFImporter.isGLB(slice))
        XCTAssertEqual(try GLTFImporter.payload(from: slice, options: .plugin),
                       try GLTFImporter.payload(from: glb, options: .plugin))
    }

    func testSharedMaterialImageKeepsFactorsAndExternalResolverBehavior() throws {
        let png = Data(try XCTUnwrap(LoomPortablePNG.encodeRGBA(width: 1, height: 1, pixels: [0, 128, 64, 255])))

        var w = triangleWriter()
        let texture = w.image(png: png)
        w.textures.append(["source": 0])
        w.materials = [
            ["pbrMetallicRoughness": ["metallicRoughnessTexture": ["index": texture]]],
            ["pbrMetallicRoughness": ["metallicRoughnessTexture": ["index": texture + 1],
                                      "metallicFactor": 0.5, "roughnessFactor": 0.25]],
        ]
        let primitive = try XCTUnwrap((w.meshes[0]["primitives"] as? [[String: Any]])?.first)
        var first = primitive, second = primitive
        first["material"] = 0
        second["material"] = 1
        w.meshes[0]["primitives"] = [first, second]
        let payload = try GLTFImporter.payload(from: w.glb())
        XCTAssertEqual(payload.materials.count, 2)
        XCTAssertEqual(payload.materials[0].roughness, 128.0 / 255, accuracy: 0.01)
        XCTAssertEqual(payload.materials[0].metalness, 64.0 / 255, accuracy: 0.01)
        XCTAssertEqual(payload.materials[1].roughness, payload.materials[0].roughness * 0.25)
        XCTAssertEqual(payload.materials[1].metalness, payload.materials[0].metalness * 0.5)

        w.images[0] = ["uri": "surface.png"]
        var options = GLTFImportOptions.standard
        var resolutions = 0
        options.resolveURI = { filename in
            XCTAssertEqual(filename, "surface.png")
            resolutions += 1
            return png
        }
        let external = try GLTFImporter.payload(from: w.glb(), options: options)
        XCTAssertEqual(external.encoded(), payload.encoded())
        XCTAssertEqual(resolutions, 2)
    }

    func testTextureAlphaIsIgnoredUnlessTheMaterialUsesIt() throws {
        let png = Data(try XCTUnwrap(LoomPortablePNG.encodeRGBA(width: 2, height: 1, pixels: [200, 100, 50, 0, 40, 80, 160, 128])))
        let webp = try XCTUnwrap(Data(base64Encoded: "UklGRiIAAABXRUJQVlA4TBYAAAAvAQAAEA9wMvaDIV/GbQBDGhWI6H8A"))
        for (name, image) in [("png", png), ("webp", webp)] {
            var w = triangleWriter()
            let texture = w.image(png: image)
            let look: [String: Any] = ["baseColorTexture": ["index": texture], "metallicRoughnessTexture": ["index": texture]]
            w.materials = [["pbrMetallicRoughness": look], ["pbrMetallicRoughness": look, "alphaMode": "OPAQUE"], ["pbrMetallicRoughness": look, "alphaMode": "MASK"]]
            let primitive = try XCTUnwrap((w.meshes[0]["primitives"] as? [[String: Any]])?.first)
            w.meshes[0]["primitives"] = w.materials.indices.map { primitive.merging(["material": $0]) { $1 } }
            let payload = try GLTFImporter.payload(from: w.glb())
            XCTAssertEqual(payload.materials.map(\.texture), [0, 0, 1], name)
            XCTAssertEqual(payload.textures.map { Array($0.pixels) }, [[200, 100, 50, 255, 40, 80, 160, 255], [0, 0, 0, 0, 20, 40, 80, 128]], name)
            XCTAssertEqual(payload.materials[0].roughness, 90 / 255.0, accuracy: 0.003, name)
            XCTAssertEqual(payload.materials[0].metalness, 105 / 255.0, accuracy: 0.003, name)
        }
    }

    func testOpaqueAndMaskedMaterialsShareATextureWithoutAlpha() throws {
        var w = triangleWriter()
        let texture = w.image(png: Data(try XCTUnwrap(LoomPortablePNG.encodeRGBA(width: 1, height: 1, pixels: [200, 100, 50, 255]))))
        let look = ["baseColorTexture": ["index": texture]]
        w.materials = [["pbrMetallicRoughness": look, "alphaMode": "BLEND"], ["pbrMetallicRoughness": look]]
        let payload = try GLTFImporter.payload(from: w.glb())
        XCTAssertEqual(payload.materials.prefix(2).map(\.texture), [0, 0])
        XCTAssertEqual(payload.textures.count, 1)
    }

    func testMaterialNamesReachThePayload() throws {
        var w = triangleWriter()
        w.materials = [["name": "Scarf.002"], ["name": "bad/name"]]
        let primitive = try XCTUnwrap((w.meshes[0]["primitives"] as? [[String: Any]])?.first)
        var first = primitive, second = primitive
        first["material"] = 0
        second["material"] = 1
        w.meshes[0]["primitives"] = [first, second]
        let payload = try GLTFImporter.payload(from: w.glb())
        XCTAssertEqual(payload.materials.map(\.name), ["Scarf.002", "bad_name"])
        XCTAssertTrue(payload.meshes.allSatisfy { !$0.name.isEmpty }, "mesh node names reach the payload")
        XCTAssertEqual(try ModelPreviewPayload.decode(payload.encoded(), limits: .standard).meshes.map(\.name), payload.meshes.map(\.name))
        XCTAssertEqual(try ModelPreviewPayload.decode(payload.encoded(), limits: .standard).materials.map(\.name), ["Scarf.002", "bad_name"])
    }

    func testEmbeddedGLTFMatchesGLB() throws {
        let a = try GLTFImporter.payload(from: Self.demo)
        let b = try GLTFImporter.payload(from: DemoGLTF3D.gltf())
        XCTAssertEqual(a, b)
    }

    func testMorphTargetIsBakedWithDefaultWeights() throws {
        let payload = try GLTFImporter.payload(from: Self.demo)
        let head = try XCTUnwrap(payload.meshes.first { $0.material == 2 })
        var top: Float = -.greatestFiniteMagnitude
        var i = 1
        while i < head.positions.count { top = max(top, head.positions[i]); i += 3 }
        XCTAssertEqual(top, 1.80 + 0.17 * (1 - 0.35 * 0.22), accuracy: 2e-3)
    }

    func testBindPoseMatchesNodesAndSkinsToIdentity() throws {
        let asset = try Model3DAsset(id: "robot", payload: GLTFImporter.payload(from: Self.demo))
        let skel = try XCTUnwrap(asset.skeleton)
        let hand = try XCTUnwrap(skel.jointIndex(named: "rightHand"))
        let c = skel.bindGlobal[hand].columns.3
        XCTAssertEqual(c.x, 0.25, accuracy: 1e-5)
        XCTAssertEqual(c.y, 0.93, accuracy: 1e-5)
        let player = AnimationPlayer3D(asset: asset)
        player.evaluatePose()
        for m in player.skinMatrices {
            XCTAssertEqual(simd_length(m.columns.3 - F4(0, 0, 0, 1)), 0, accuracy: 1e-4)
        }
        let antenna = try XCTUnwrap(asset.submeshes.first { $0.materialIndex == 3 })
        let j = try XCTUnwrap(skel.jointIndex(named: "antenna"))
        XCTAssertTrue(antenna.vertices.allSatisfy { Int($0.j0) == j && $0.w0 == 1 })
        XCTAssertGreaterThan(antenna.lo.y, 1.85)
    }

    func testClipsAnimateJointsAndRigidNodes() throws {
        let asset = try Model3DAsset(id: "robot", payload: GLTFImporter.payload(from: Self.demo))
        let skel = try XCTUnwrap(asset.skeleton)
        let player = AnimationPlayer3D(asset: asset)
        player.play(clip: "walk")
        player.advance(dt: 0.25)
        player.evaluatePose()
        let thigh = try XCTUnwrap(skel.jointIndex(named: "rightThigh"))
        let foot = try XCTUnwrap(skel.jointIndex(named: "rightFoot"))
        let footPos = player.globalPose[foot].columns.3
        XCTAssertLessThan(footPos.z, -0.1)
        XCTAssertEqual(player.globalPose[thigh].columns.3.y, 0.95 - 0.025 - 0.05, accuracy: 0.01)
        let antenna = try XCTUnwrap(skel.jointIndex(named: "antenna"))
        let axis = player.globalPose[antenna].columns.0
        XCTAssertEqual(axis.x, 0, accuracy: 0.15)
        XCTAssertEqual(abs(axis.z), 1, accuracy: 0.05)
    }

    func testStepAndCubicSamplersAreResampled() throws {
        let payload = try GLTFImporter.payload(from: Self.demo)
        let dance = try XCTUnwrap(payload.animations.first { $0.name == "dance" })
        let wave = try XCTUnwrap(payload.animations.first { $0.name == "wave" })
        XCTAssertEqual(dance.tracks[0].times.count, 9 + 8)
        XCTAssertEqual(wave.tracks[0].times.count, 9)
        let asset = try Model3DAsset(id: "robot", payload: payload)
        let hips = try XCTUnwrap(asset.skeleton?.jointIndex(named: "hips"))
        let player = AnimationPlayer3D(asset: asset)
        player.play(clip: "dance", loop: false)
        player.setTime(0.2499)
        player.evaluatePose()
        let before = player.globalPose[hips].columns.0
        player.setTime(0.2501)
        player.evaluatePose()
        let after = player.globalPose[hips].columns.0
        XCTAssertGreaterThan(simd_length(before - after), 0.5)
        let rotation = try XCTUnwrap(wave.tracks.first)
        let q = SIMD4<Float>(rotation.rotations[4], rotation.rotations[5], rotation.rotations[6], rotation.rotations[7])
        XCTAssertEqual(simd_length(q), 1, accuracy: 1e-4)
    }

    func testCubicSplineBetweenTwoKeysKeepsItsEasing() throws {
        var w = triangleWriter()
        let input = w.floats([0, 2], type: "SCALAR", minMax: true)
        let eased = w.floats([0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 10, 0, 0, 0, 0, 0], type: "VEC3")
        let straight = w.floats([0, 0, 0, 1, 1, 1, 1, 1, 1, 1, 1, 1, 3, 3, 3, 0, 0, 0], type: "VEC3")
        for (path, output) in [("translation", eased), ("scale", straight)] {
            w.animations.append([
                "name": path,
                "samplers": [["input": input, "output": output, "interpolation": "CUBICSPLINE"]],
                "channels": [["sampler": 0, "target": ["node": 0, "path": path]]],
            ])
        }
        let clips = try GLTFImporter.payload(from: w.glb()).animations
        let track = try XCTUnwrap(clips.first?.tracks.first)
        for step in 0 ... 16 {
            let time = Float(step) / 8
            let upper = try XCTUnwrap(track.times.firstIndex { $0 >= time })
            let lower = max(0, upper - 1)
            let span = track.times[upper] - track.times[lower]
            let share = span > 0 ? (time - track.times[lower]) / span : 0
            let from = track.translations[lower * 3], to = track.translations[upper * 3]
            let u = time / 2
            XCTAssertEqual(from + (to - from) * share, 10 * u * u * (3 - 2 * u), accuracy: 0.11, "\(time)")
        }
        XCTAssertEqual(clips.last?.tracks.first?.times, [0, 1, 2])
    }

    func testSharedAnimationSamplesKeepJointPathsAndKeyLimits() throws {
        var w = triangleWriter()
        w.nodes = Array(repeating: ["mesh": 0], count: 3)
        w.sceneNodes = [0, 1, 2]
        let input = w.floats([0, 1], type: "SCALAR")
        let output = w.floats([1, 1, 1, 2, 2, 2], type: "VEC3")
        w.animations = [[
            "samplers": [["input": input, "output": output]],
            "channels": [
                ["sampler": 0, "target": ["node": 0, "path": "translation"]],
                ["sampler": 0, "target": ["node": 1, "path": "scale"]],
                ["sampler": 0, "target": ["node": 2, "path": "translation"]],
            ],
        ]]
        let tracks = try XCTUnwrap(GLTFImporter.payload(from: w.glb()).animations.first?.tracks)
        XCTAssertEqual(tracks.map(\.jointIndex), [0, 1, 2])
        XCTAssertEqual(tracks.filter { !$0.translations.isEmpty }.count, 2)
        XCTAssertEqual(tracks.filter { !$0.scales.isEmpty }.count, 1)
        for track in tracks {
            XCTAssertEqual(track.times, [0, 1])
            XCTAssertEqual(track.translations + track.scales, [1, 1, 1, 2, 2, 2])
        }
        var options = GLTFImportOptions.standard
        options.limits.maxTotalKeyframes = 5
        XCTAssertThrowsError(try GLTFImporter.payload(from: w.glb(), options: options))
    }

    func testStepAtLongTimestampRetainsHoldKey() throws {
        var w = triangleWriter()
        let input = w.floats([0, 3000], type: "SCALAR", minMax: true)
        let positions = w.floats([0, 0, 0, 1, 0, 0], type: "VEC3")
        w.animations = [[
            "samplers": [["input": input, "output": positions, "interpolation": "STEP"]],
            "channels": [["sampler": 0, "target": ["node": 0, "path": "translation"]]],
        ]]
        let track = try XCTUnwrap(GLTFImporter.payload(from: w.glb()).animations.first?.tracks.first)
        XCTAssertEqual(track.times, [0, Float(3000).nextDown, 3000])
        XCTAssertEqual(track.translations, [0, 0, 0, 0, 0, 0, 1, 0, 0])
    }

    private func sampler(_ times: [Float], _ interpolation: GLTFInterpolation) -> GLTFSamplerData {
        GLTFSamplerData(times: times, values: [], interpolation: interpolation, comps: 1)
    }

    func testStepOneULPAfterLinearKeyKeepsStepValue() throws {
        let linearKey = Float(31) / 30
        let stepKey = linearKey.nextUp
        var w = triangleWriter()
        let moveTimes = w.floats([0, linearKey, 3], type: "SCALAR")
        let positions = w.floats([0, 0, 0, 1, 0, 0, 2, 0, 0], type: "VEC3")
        let scaleTimes = w.floats([0, stepKey], type: "SCALAR")
        let scales = w.floats([1, 1, 1, 3, 3, 3], type: "VEC3")
        w.animations = [[
            "samplers": [
                ["input": moveTimes, "output": positions, "interpolation": "LINEAR"],
                ["input": scaleTimes, "output": scales, "interpolation": "STEP"],
            ],
            "channels": [
                ["sampler": 0, "target": ["node": 0, "path": "translation"]],
                ["sampler": 1, "target": ["node": 0, "path": "scale"]],
            ],
        ]]
        var options = GLTFImportOptions.standard
        options.limits.maxTotalKeyframes = 4
        let payload = try GLTFImporter.payload(from: w.glb(), options: options)
        let track = try XCTUnwrap(payload.animations.first?.tracks.first)
        XCTAssertEqual(track.times, [0, stepKey - 1e-4, stepKey, 3])
        XCTAssertEqual(track.scales, [1, 1, 1, 1, 1, 1, 3, 3, 3, 3, 3, 3])
        XCTAssertEqual(track.translations[6], 1, accuracy: 1e-6)
    }

    func testStepMergePreservesNeighbouringKeysAndHolds() {
        let step = 1 + 6 * Float.ulpOfOne
        let next = 1 + 12 * Float.ulpOfOne
        let late = Float(1).nextUp
        let chained = [sampler([0, 1, next, 3], .linear), sampler([0, step], .step)]
        let closeSteps = [sampler([0, 1, late], .step)]
        let lateStart = [sampler([0, 3], .linear), sampler([1, late], .step)]
        XCTAssertEqual(GLTFAnimationSet.unionTimes(chained, maxKeys: 8), [0, step - 1e-4, step, next, 3])
        XCTAssertEqual(GLTFAnimationSet.unionTimes(closeSteps, maxKeys: 8), [0, Float(1) - 1e-4, late])
        XCTAssertEqual(GLTFAnimationSet.unionTimes(lateStart, maxKeys: 8), [0, 1, 3])
    }

    func testCappedAnimationSamplingSkipsSourceKeys() throws {
        var w = triangleWriter()
        let input = w.floats((0 ... 12).map(Float.init), type: "SCALAR")
        let positions = w.floats((0 ... 12).flatMap { [Float($0), 0, 0] }, type: "VEC3")
        let scaleTimes = w.floats([2, 6, 10], type: "SCALAR")
        let scales = w.floats([1, 1, 1, 2, 2, 2, 3, 3, 3], type: "VEC3")
        w.animations = [[
            "samplers": [
                ["input": input, "output": positions, "interpolation": "LINEAR"],
                ["input": scaleTimes, "output": scales, "interpolation": "STEP"],
            ],
            "channels": [
                ["sampler": 0, "target": ["node": 0, "path": "translation"]],
                ["sampler": 1, "target": ["node": 0, "path": "scale"]],
            ],
        ]]
        var options = GLTFImportOptions.standard
        options.limits.maxKeyframesPerTrack = 4
        let payload = try GLTFImporter.payload(from: w.glb(), options: options)
        let track = try XCTUnwrap(payload.animations.first?.tracks.first)
        XCTAssertEqual(track.times, [0, 4, 8, 12])
        XCTAssertEqual(track.translations, [0, 0, 0, 4, 0, 0, 8, 0, 0, 12, 0, 0])
        XCTAssertEqual(track.scales, [1, 1, 1, 1, 1, 1, 2, 2, 2, 3, 3, 3])
    }

    func testTriangleStripFanAndUnindexed() throws {
        let strip = try GLTFImporter.payload(from: triangleWriter(mode: 5, indices: [0, 1, 2, 3]).glb())
        XCTAssertEqual(strip.meshes[0].indices, [0, 1, 2, 2, 1, 3])
        let fan = try GLTFImporter.payload(from: triangleWriter(mode: 6, indices: [0, 1, 3, 2]).glb())
        XCTAssertEqual(fan.meshes[0].indices, [1, 3, 0, 3, 2, 0])
        let plain = try GLTFImporter.payload(from: triangleWriter(indices: nil).glb())
        XCTAssertEqual(plain.meshes[0].indices, [0, 1, 2])
        let lines = triangleWriter(mode: 1)
        expectError(lines.glb(), isMalformed)
    }

    func testMeshesFlattenedByZeroScaleKeepThePlaneNormal() throws {
        for scale in [[1, 1, 0], [0.5, 2, 0], [0.00001, 0.00001, 0]] {
            var w = triangleWriter()
            let normal = w.floats([1, 0, 1, 1, 0, 1, 1, 0, 1, 1, 0, 1], type: "VEC3")
            w.meshes = [["primitives": [["attributes": ["POSITION": 0, "NORMAL": normal]]]]]
            w.nodes = [["mesh": 0, "scale": scale]]
            XCTAssertEqual(Array(try GLTFImporter.payload(from: w.glb()).meshes[0].normals[0 ..< 3]), [0, 0, 1], "\(scale)")
        }
    }

    func testFlattenedMeshesFaceTheirNormals() {
        for step in 1 ... 32 {
            let outer = simd_quatf(angle: Float(step), axis: simd_normalize(SIMD3(1, 2, 3))).vector
            let inner = simd_quatf(angle: Float(step) * 2, axis: simd_normalize(SIMD3(3, 1, 2))).vector
            let flat = GLTFMath.tqs(.zero, outer, SIMD3(1, 1, 0)) * GLTFMath.tqs(.zero, inner, SIMD3(1, 1, 1))
            var positions: [Float] = [0, 0, 0, 1, 0, 1, 0, 1, 1], normals: [Float] = [-1, -1, 1, -1, -1, 1, -1, -1, 1], indices: [UInt32] = [0, 1, 2]
            GLTFMath.bake(flat, positions: &positions, normals: &normals, indices: &indices)
            let p = indices.map { SIMD3(positions[Int($0) * 3], positions[Int($0) * 3 + 1], positions[Int($0) * 3 + 2]) }
            XCTAssertGreaterThan(simd_dot(simd_cross(p[1] - p[0], p[2] - p[0]), SIMD3(normals[0], normals[1], normals[2])), 0, "\(step)")
        }
    }

    func testStaticNodeTransformsAreBakedAndMirroredWindingFlips() throws {
        var w = triangleWriter()
        w.nodes = [["children": [1], "translation": [0, 2, 0]], ["mesh": 0, "scale": [-1, 1, 1]]]
        let payload = try GLTFImporter.payload(from: w.glb())
        XCTAssertNil(payload.skeleton)
        XCTAssertEqual(Array(payload.meshes[0].positions[0 ..< 6]), [0, 2, 0, -1, 2, 0])
        XCTAssertEqual(payload.meshes[0].indices, [0, 2, 1])
        XCTAssertTrue(payload.meshes[0].normals.isEmpty)
    }

    func testSmallNodeScalesKeepRigidBindingAndNormals() throws {
        for scale in [0.1, 0.001, 0.0001] {
            var w = triangleWriter()
            let normal = w.floats([1, 1, 0, 1, 1, 0, 1, 1, 0, 1, 1, 0], type: "VEC3")
            w.meshes = [["primitives": [["attributes": ["POSITION": 0, "NORMAL": normal]]]]]
            w.nodes = [["children": [1], "scale": [0.1, 0.1, 0.1]], ["mesh": 0, "scale": [scale, scale / 2, scale]]]
            let input = w.floats([0, 1], type: "SCALAR")
            let output = w.floats([0, 0, 0, 1, 0, 0], type: "VEC3")
            w.animations = [["samplers": [["input": input, "output": output]], "channels": [["sampler": 0, "target": ["node": 1, "path": "translation"]]]]]
            let payload = try GLTFImporter.payload(from: w.glb())
            let mesh = payload.meshes[0]
            let joint = try XCTUnwrap(payload.skeleton?.joints[Int(mesh.jointIndices[4])])
            let local = joint.inverseBindMatrix * SIMD4(mesh.positions[3], mesh.positions[4], mesh.positions[5], 1)
            XCTAssertEqual(local.x, 1, accuracy: 1e-4, "\(scale)")
            XCTAssertEqual(mesh.normals[0], 0.4472136, accuracy: 1e-5, "\(scale)")
            XCTAssertEqual(mesh.normals[1], 0.8944272, accuracy: 1e-5, "\(scale)")
        }
        let flat = simd_float4x4(columns: (SIMD4(1, 0, 0, 0), SIMD4(0, 1, 0, 0), SIMD4(0, 0, 0, 0), SIMD4(0, 0, 0, 1)))
        XCTAssertEqual(GLTFMath.safeInverse(flat), matrix_identity_float4x4)
    }

    private func assertCardOffsetsSurviveScale(_ scale: Float) throws {
        let inv = 1 / scale
        var w = GLTFWriter()
        let pos = w.floats([0, 0, 0, inv, 0, 0, 0, inv, 0], type: "VEC3")
        let card = w.floats([0, 0, inv, 0, 0, inv], type: "VEC2")
        let idx = w.uint16([0, 1, 2], type: "SCALAR")
        w.meshes = [["primitives": [["attributes": ["POSITION": pos, "_CARD": card], "indices": idx]]]]
        w.nodes = [["mesh": 0, "scale": [scale, scale, scale]]]
        w.sceneNodes = [0]
        let payload = try GLTFImporter.payload(from: w.glb())
        let cards = try XCTUnwrap(payload.meshes.first?.cards)
        XCTAssertEqual(cards.count, 6)
        XCTAssertTrue(cards.allSatisfy(\.isFinite))
        XCTAssertEqual(cards[0], 0, accuracy: 1e-4)
        XCTAssertEqual(cards[1], 0, accuracy: 1e-4)
        XCTAssertEqual(cards[2], 1, accuracy: 1e-4)
        XCTAssertEqual(cards[3], 0, accuracy: 1e-4)
        XCTAssertEqual(cards[4], 0, accuracy: 1e-4)
        XCTAssertEqual(cards[5], 1, accuracy: 1e-4)
    }

    func testCardOffsetsSurviveLargeNodeScaleOverflow() throws {
        try assertCardOffsetsSurviveScale(1e14)
    }

    func testCardOffsetsSurviveTinyNodeScaleUnderflow() throws {
        try assertCardOffsetsSurviveScale(1e-16)
    }

    func testMeshesOfNodesWithZeroBindScaleFollowTheirJoint() throws {
        for (scale, grown) in [([0.0, 0.0, 0.0], SIMD3<Float>(2, 2, 2)), ([1.0, 0.0, 1.0], SIMD3<Float>(1, 0, 1))] {
            var w = triangleWriter()
            let normal = w.floats([0, 0, 1, 0, 0, 1, 0, 0, 1, 0, 0, 1], type: "VEC3")
            w.meshes = [["primitives": [["attributes": ["POSITION": 0, "NORMAL": normal]]]]]
            w.nodes = [
                ["children": [1], "translation": [1, 2, 0], "scale": scale],
                ["mesh": 0, "translation": [3, 0, 0]],
            ]
            let input = w.floats([0, 1], type: "SCALAR")
            let output = w.floats([Float(scale[0]), Float(scale[1]), Float(scale[2]), grown.x, grown.y, grown.z], type: "VEC3")
            w.animations = [["samplers": [["input": input, "output": output]], "channels": [["sampler": 0, "target": ["node": 0, "path": "scale"]]]]]
            let payload = try GLTFImporter.payload(from: w.glb())
            let mesh = payload.meshes[0]
            let joint = try XCTUnwrap(payload.skeleton?.joints[Int(mesh.jointIndices[4])])
            let local = joint.inverseBindMatrix * SIMD4(mesh.positions[3], mesh.positions[4], mesh.positions[5], 1)
            XCTAssertEqual(mesh.positions[1], 2, "\(scale)")
            let world = GLTFMath.tqs(joint.bindTranslation, joint.bindRotation, grown) * local
            XCTAssertEqual(world.x, 1 + 4 * grown.x, accuracy: 1e-5, "\(scale)")
            XCTAssertEqual(world.y, 2, accuracy: 1e-5, "\(scale)")
            XCTAssertEqual(Array(mesh.normals[0 ..< 3]), [0, 0, 1], "\(scale)")
        }
    }

    func testMatrixNodesDecompose() throws {
        var w = triangleWriter()
        let q = simd_quatf(angle: .pi / 2, axis: SIMD3(0, 0, 1))
        var m = simd_float4x4(q)
        m.columns.3 = SIMD4(1, 2, 3, 1)
        w.nodes = [["mesh": 0, "matrix": (0 ..< 4).flatMap { c in (0 ..< 4).map { Double(m[c][$0]) } }]]
        let payload = try GLTFImporter.payload(from: w.glb())
        let p = payload.meshes[0].positions
        XCTAssertEqual(p[3], 1, accuracy: 1e-5)
        XCTAssertEqual(p[4], 3, accuracy: 1e-5)
        XCTAssertEqual(p[5], 3, accuracy: 1e-5)
    }

    func testFlattenedMatrixNodesKeepTheirRotation() throws {
        let q = simd_quatf(angle: 1.1, axis: simd_normalize(SIMD3<Float>(1, 2, 3)))
        for scale in [SIMD3<Float>(0, 2, 3), SIMD3(2, 0, 3), SIMD3(2, 3, 0)] {
            let m = GLTFMath.tqs(SIMD3(1, 2, 3), q.vector, scale)
            var w = triangleWriter()
            w.nodes = [["mesh": 0, "matrix": (0 ..< 4).flatMap { c in (0 ..< 4).map { Double(m[c][$0]) } }]]
            let positions = try GLTFImporter.payload(from: w.glb()).meshes[0].positions
            let corner = m * SIMD4<Float>(1, 1, 0, 1)
            XCTAssertEqual(positions[9], corner.x, accuracy: 1e-4, "\(scale)")
            XCTAssertEqual(positions[10], corner.y, accuracy: 1e-4, "\(scale)")
            XCTAssertEqual(positions[11], corner.z, accuracy: 1e-4, "\(scale)")
        }
    }

    func testSecondSkinWithDifferentInverseBindDuplicatesJoint() throws {
        var w = GLTFWriter()
        let pos = w.floats([0, 0, 0, 1, 0, 0, 0, 1, 0], type: "VEC3", minMax: true)
        let joints = w.uint8([0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0], type: "VEC4")
        let weights = w.floats([1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0], type: "VEC4")
        let idx = w.uint16([0, 1, 2], type: "SCALAR")
        w.meshes = [["primitives": [["attributes": ["POSITION": pos, "JOINTS_0": joints, "WEIGHTS_0": weights], "indices": idx]]]]
        let ibmA = w.floats([1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, -1, 0, 1], type: "MAT4")
        let ibmB = w.floats([1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1], type: "MAT4")
        w.skins = [["joints": [0], "inverseBindMatrices": ibmA], ["joints": [0], "inverseBindMatrices": ibmB]]
        w.nodes = [["name": "bone", "translation": [0, 1, 0]], ["mesh": 0, "skin": 0], ["mesh": 0, "skin": 1]]
        w.sceneNodes = [0, 1, 2]
        let payload = try GLTFImporter.payload(from: w.glb())
        let skel = try XCTUnwrap(payload.skeleton)
        XCTAssertEqual(skel.joints.map(\.name), ["bone", "bone~1"])
        XCTAssertEqual(payload.meshes[0].jointIndices[0], 0)
        XCTAssertEqual(payload.meshes[1].jointIndices[0], 1)
        XCTAssertEqual(skel.joints[1].inverseBindMatrix.columns.3.y, 0)
    }

    func testSingleSkinWithOwnInverseBindKeepsOneJointPerNode() throws {
        var w = GLTFWriter()
        let pos = w.floats([0, 0, 0, 1, 0, 0, 0, 1, 0], type: "VEC3", minMax: true)
        let joints = w.uint8([0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0], type: "VEC4")
        let weights = w.floats([1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0], type: "VEC4")
        let idx = w.uint16([0, 1, 2], type: "SCALAR")
        w.meshes = [["primitives": [["attributes": ["POSITION": pos, "JOINTS_0": joints, "WEIGHTS_0": weights], "indices": idx]]]]
        let ibm = w.floats([1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1], type: "MAT4")
        w.skins = [["joints": [0], "inverseBindMatrices": ibm]]
        w.nodes = [["name": "bone", "translation": [0, 1, 0]], ["mesh": 0, "skin": 0]]
        w.sceneNodes = [0, 1]
        let payload = try GLTFImporter.payload(from: w.glb())
        let skel = try XCTUnwrap(payload.skeleton)
        XCTAssertEqual(skel.joints.map(\.name), ["bone"])
        XCTAssertEqual(skel.joints[0].inverseBindMatrix.columns.3.y, 0)
        XCTAssertEqual(payload.meshes[0].jointIndices[0], 0)
    }

    func testSparseAccessorAndQuantizedPositions() throws {
        var w = GLTFWriter()
        let base = w.uint8([0, 0, 0, 255, 0, 0, 0, 255, 0], type: "VEC3", normalized: true)
        let sparseIdx = w.view(Data([2, 0]))
        var values = Data()
        for f: Float in [0, 0.5, 0.25] { withUnsafeBytes(of: f.bitPattern.littleEndian) { values.append(contentsOf: $0) } }
        let sparseVals = w.view(values)
        let sparsePos = w.floats([0, 0, 0, 1, 0, 0, 0, 1, 0], type: "VEC3")
        w.accessors[sparsePos]["sparse"] = ["count": 1, "indices": ["bufferView": sparseIdx, "componentType": 5123], "values": ["bufferView": sparseVals]]
        let idx = w.uint16([0, 1, 2], type: "SCALAR")
        w.meshes = [["primitives": [["attributes": ["POSITION": base], "indices": idx], ["attributes": ["POSITION": sparsePos], "indices": idx]]]]
        w.nodes = [["mesh": 0]]
        w.sceneNodes = [0]
        let payload = try GLTFImporter.payload(from: w.glb())
        XCTAssertEqual(payload.meshes[0].positions[3], 1, accuracy: 1e-6)
        XCTAssertEqual(Array(payload.meshes[1].positions[6 ..< 9]), [0, 0.5, 0.25])
    }

    func testRejectsMalformedContainers() {
        expectError(Data("hello".utf8)) { $0 == .notGLTF }
        expectError(Data(repeating: 0, count: 64)) { $0 == .notGLTF }
        var glb = triangleWriter().glb()
        glb[8] = glb[8] &+ 4
        expectError(glb, isMalformed)
        var chunk = triangleWriter().glb()
        chunk[12] = 0xFF; chunk[13] = 0xFF; chunk[14] = 0xFF; chunk[15] = 0x7F
        expectError(chunk, isMalformed)
        var version = triangleWriter().glb()
        version[4] = 1
        expectError(version, isUnsupported)
        expectError(json(["asset": ["version": "1.0"]]), isUnsupported)
        expectError(json(["asset": ["version": "2.0"], "extensionsRequired": ["KHR_draco_mesh_compression"]]), isUnsupported)
        let deep = "{\"asset\":{\"version\":\"2.0\"},\"x\":" + String(repeating: "[", count: 100) + String(repeating: "]", count: 100) + "}"
        expectError(Data(deep.utf8), isLimit)
    }

    func testRejectsOutOfRangeAccessorsAndIndices() {
        var w = triangleWriter()
        w.accessors[0]["count"] = 400
        expectError(w.glb(), isMalformed)
        var idx = triangleWriter(indices: [0, 1, 9])
        expectError(idx.glb(), isMalformed)
        idx = triangleWriter()
        idx.accessors[1]["bufferView"] = 99
        expectError(idx.glb(), isMalformed)
        var stride = triangleWriter()
        stride.bufferViews[0]["byteStride"] = 6
        expectError(stride.glb(), isMalformed)
        var huge = triangleWriter()
        huge.accessors.append(["componentType": 5126, "count": 2_000_000_000, "type": "MAT4"])
        huge.meshes = [["primitives": [["attributes": ["POSITION": 0, "NORMAL": 2]]]]]
        expectError(huge.glb()) { _ in true }
        var nan = GLTFWriter()
        let pos = nan.floats([0, .nan, 0, 1, 0, 0, 0, 1, 0], type: "VEC3")
        nan.meshes = [["primitives": [["attributes": ["POSITION": pos]]]]]
        nan.nodes = [["mesh": 0]]
        nan.sceneNodes = [0]
        expectError(nan.glb(), isMalformed)
    }

    func testPositionsBeyondTheAssetBoundAreRejected() throws {
        var far = GLTFWriter()
        let pos = far.floats([0, 0, 0, 2e9, 0, 0, 0, 1, 0], type: "VEC3")
        far.meshes = [["primitives": [["attributes": ["POSITION": pos]]]]]
        far.nodes = [["mesh": 0]]
        far.sceneNodes = [0]
        expectError(far.glb(), isLimit)
        expectError(far.glb(), options: .plugin, isLimit)
        var scaled = triangleWriter()
        scaled.nodes = [["mesh": 0, "scale": [3e9, 1, 1]]]
        expectError(scaled.glb(), options: .plugin, isLimit)
        var edge = triangleWriter()
        edge.nodes = [["mesh": 0, "scale": [1e9, 1, 1]]]
        let payload = try GLTFImporter.payload(from: edge.glb(), options: .plugin)
        let decoded = try ModelPreviewPayload.decode(payload.encoded(), limits: .plugin)
        XCTAssertNoThrow(try Model3DAsset(id: "edge", payload: decoded, limits: .plugin))
    }

    func testRejectsBadHierarchies() {
        var cycle = triangleWriter()
        cycle.nodes = [["mesh": 0, "children": [1]], ["children": [0]]]
        cycle.sceneNodes = []
        expectError(cycle.glb(), isMalformed)
        var twoParents = triangleWriter()
        twoParents.nodes = [["children": [2]], ["children": [2]], ["mesh": 0]]
        twoParents.sceneNodes = [0, 1]
        expectError(twoParents.glb(), isMalformed)
        var selfChild = triangleWriter()
        selfChild.nodes = [["mesh": 0, "children": [0]]]
        expectError(selfChild.glb(), isMalformed)
        var deep = triangleWriter()
        deep.nodes = (0 ..< 400).map { $0 == 399 ? ["mesh": 0] : ["children": [$0 + 1]] }
        expectError(deep.glb(), isLimit)
        var badMesh = triangleWriter()
        badMesh.nodes = [["mesh": 7]]
        expectError(badMesh.glb(), isMalformed)
    }

    func testExternalResourcesNeedSafeResolver() {
        var w = triangleWriter()
        var doc = w.document(bufferURI: "model.bin")
        let external = json(doc)
        expectError(external, isUnsupported)
        var opts = GLTFImportOptions.standard
        let bin = w.bin
        opts.resolveURI = { $0 == "model.bin" ? bin : nil }
        XCTAssertNoThrow(try GLTFImporter.payload(from: external, options: opts))
        doc = w.document(bufferURI: "../secret.bin")
        expectError(json(doc), options: opts, isMalformed)
        doc = w.document(bufferURI: "/etc/passwd")
        expectError(json(doc), options: opts, isMalformed)
        doc = w.document(bufferURI: "file:///etc/passwd")
        expectError(json(doc), options: opts, isMalformed)
        doc = w.document(bufferURI: "a/%2E%2E/b.bin")
        expectError(json(doc), options: opts, isMalformed)
        w.bin.append(contentsOf: [1, 2, 3])
        doc = w.document(bufferURI: "data:application/octet-stream,abc")
        expectError(json(doc), isUnsupported)
    }

    func testExternalResourcesRejectPercentEncodedTraversalSchemesAndMalformedEscapes() {
        let w = triangleWriter()
        let bin = w.bin
        var resolved = 0
        var opts = GLTFImportOptions.standard
        opts.resolveURI = { _ in
            resolved += 1
            return bin
        }
        for bad in [
            "%2e%2e%5csecret.bin",
            "%5c%5chost%5cshare",
            "C%3a/Windows/win.ini",
            "file%3a/etc/passwd",
            "mesh%00.bin",
            "a/%2e%2e/%ZZ",
        ] {
            let doc = w.document(bufferURI: bad)
            expectError(json(doc), options: opts, isMalformed)
        }
        XCTAssertEqual(resolved, 0)
    }

    func testTrustLimitsApply() throws {
        let big = DemoGLTF3D.glb()
        var opts = GLTFImportOptions.untrusted
        opts.limits.maxJoints = 8
        expectError(big, options: opts, isLimit)
        var small = GLTFImportOptions.untrusted
        small.limits.maxFileSize = 1024
        expectError(big, options: small, isLimit)
        var verts = GLTFImportOptions.plugin
        verts.limits.maxVertices = 100
        expectError(big, options: verts, isLimit)
        var tex = GLTFImportOptions.plugin
        tex.limits.maxTextures = 0
        let payload = try GLTFImporter.payload(from: big, options: tex)
        XCTAssertTrue(payload.textures.isEmpty)
        XCTAssertEqual(payload.materials[2].texture, -1)
        var dim = GLTFImportOptions.plugin
        dim.limits.maxTextureDimension = 64
        XCTAssertEqual(try GLTFImporter.payload(from: big, options: dim).textures[0].width, 64)
    }

    func testNamesAreSanitized() throws {
        var w = triangleWriter()
        w.nodes = [["mesh": 0, "name": "a/b\\c\u{1}"]]
        XCTAssertNoThrow(try GLTFImporter.payload(from: w.glb()))
        XCTAssertEqual(GLTFNames.sanitize("a/b\\c\u{1}", fallback: "x", maxBytes: 64), "a_b_c_")
        XCTAssertEqual(GLTFNames.sanitize("", fallback: "x", maxBytes: 64), "x")
        XCTAssertEqual(GLTFNames.sanitize("ééé", fallback: "x", maxBytes: 5), "éé")
    }

    func testLongDuplicateClipNamesStayDistinctInAnyScript() throws {
        for (letter, limit) in [("a", 128), ("é", 128), ("Я", 256), ("動", 128), ("🙂", 128), ("e\u{301}", 128)] {
            var w = triangleWriter()
            let input = w.floats([0, 1], type: "SCALAR")
            let output = w.floats([1, 1, 1, 2, 2, 2], type: "VEC3")
            w.animations = Array(repeating: [
                "name": String(repeating: letter, count: limit),
                "samplers": [["input": input, "output": output]],
                "channels": [["sampler": 0, "target": ["node": 0, "path": "translation"]]],
            ], count: 12)
            var options = GLTFImportOptions.standard
            options.limits.maxNameBytes = limit
            let names = try GLTFImporter.payload(from: w.glb(), options: options).animations.map(\.name)
            XCTAssertEqual(Set(names).count, 12, letter)
            XCTAssertTrue(names.allSatisfy { $0.utf8.count <= limit }, letter)
            XCTAssertTrue(names[11].hasSuffix("_12"), names[11])
        }
    }

    func testMutatedInputsNeverCrash() {
        let seeds = [Self.demo, triangleWriter().glb(), DemoGLTF3D.gltf().prefix(4096)]
        var state: UInt64 = 0x9E37_79B9_7F4A_7C15
        func next() -> Int {
            state ^= state << 13; state ^= state >> 7; state ^= state << 17
            return Int(truncatingIfNeeded: state & 0x7fff_ffff)
        }
        var accepted = 0
        for i in 0 ..< 600 {
            var bytes = [UInt8](seeds[i % seeds.count])
            for _ in 0 ..< 1 + next() % 8 {
                let at = next() % bytes.count
                switch next() % 4 {
                case 0: bytes[at] ^= UInt8(1 << (next() % 8))
                case 1: bytes[at] = UInt8(next() % 256)
                case 2: bytes.removeSubrange(at ..< min(bytes.count, at + 1 + next() % 32))
                default: bytes.insert(contentsOf: [0xFF, 0xFF, 0xFF, 0x7F], at: at)
                }
                if bytes.isEmpty { bytes = [0] }
            }
            if let p = try? GLTFImporter.payload(from: Data(bytes), options: .plugin) {
                accepted += 1
                XCTAssertNoThrow(try p.validate(limits: .plugin))
            }
        }
        XCTAssertGreaterThan(accepted, 0)
    }

    func testDataURIBase64PaddingRespectsExactByteLimit() throws {
        let one = try GLTFStore.load(uri: "data:application/octet-stream;base64,QQ==", maxBytes: 1, options: .plugin)
        XCTAssertEqual(one, Data([0x41]))
        let two = try GLTFStore.load(uri: "data:application/octet-stream;base64,QUI=", maxBytes: 2, options: .plugin)
        XCTAssertEqual(two, Data([0x41, 0x42]))
        XCTAssertThrowsError(try GLTFStore.load(uri: "data:application/octet-stream;base64,QUI=", maxBytes: 1, options: .plugin))
    }
}
