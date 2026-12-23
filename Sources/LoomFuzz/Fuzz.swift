import Foundation
import LoomSIMD
import LoomGeometry
import LoomCore
import LoomCompiler
import LoomUI
import LoomModelPayload
import LoomAudioPayload
import Loom3D

#if LOOM_PORTABLE
private final class FuzzTextMeasurer: TextMeasurer {
    func measureText(_ element: Element, maxWidth: CGFloat) -> CGSize {
        let size = max(1, CGFloat(element.effectiveFont.size ?? 13))
        let width = CGFloat(element.style.text.count) * size * 0.6
        if maxWidth.isFinite, maxWidth > 0, width > maxWidth {
            let lines = max(1, ceil(width / maxWidth))
            return CGSize(width: maxWidth, height: lines * size * 1.25)
        }
        return CGSize(width: width, height: size * 1.25)
    }

    func imageSize(_ element: Element) -> CGSize {
        CGSize(width: 20, height: 20)
    }
}
#endif

public struct LoomFuzzRng {
    public var state: UInt64

    public init(seed: UInt64, iteration: Int) {
        state = (seed ^ (UInt64(truncatingIfNeeded: iteration) &* 0x9E37_79B9_7F4A_7C15)) | 1
        for _ in 0..<4 { _ = next() }
    }

    public mutating func next() -> UInt64 {
        state ^= state << 13
        state ^= state >> 7
        state ^= state << 17
        return state
    }

    public mutating func below(_ n: Int) -> Int { Int(next() % UInt64(max(1, n))) }
    public mutating func chance(_ percent: Int) -> Bool { below(100) < percent }
    public mutating func pick<T>(_ items: [T]) -> T { items[below(items.count)] }
}

public enum LoomFuzz {
    public enum Target: String, CaseIterable {
        case decoder
        case compiler
        case vm
        case runtime
        case json
        case regex
        case date
        case modelPayload
        case audioPayload
        case gltf
        case shader

        public static func list(_ names: String) -> [Target]? {
            let parts = names.split(separator: ",")
            let targets = parts.compactMap { Target(rawValue: String($0)) }
            return targets.isEmpty || targets.count != parts.count ? nil : targets
        }
    }

    public static var extraCorpus: [String] = []
    public static var regressionSources: [String] = []
    public static var prelude: String? = LoomHostProfile.current.prelude

    static let pluginSample = #"""
    import time
    type Entry { name: string, created: string }
    enum Row { empty, entry(Entry) }
    func apply(value, transform: fn) = transform(value)
    func identity<T>(value: T) -> T = value
    state input = "{\"name\":\"hello\",\"created\":\"2026-11-24T12:00:00Z\"}"
    state row: Row = .empty
    on reload() {
        let inputRow = jsonDecode(input, Entry)
        if inputRow != nil { row = Row.entry(inputRow ?? ["name": "", "created": ""]) }
    }
    on run() { try { await race(time.sleep(0), time.sleep(1)) } catch {} }
    VStack {
        let label = value => identity(value)
        Text(match(row, Row.entry, entry => apply(entry.name, label), "Empty"))
        Text(dateFormat(dateParse(jsonDecode(input, Entry)?.created), "UTC"))
    }
    """#

    public static let samples: [String] = [
        """
        title "Settings"
        state notifications = true
        state items = [["id": 1, "title": "One"]]
        state query = ""
        component Row(title, value = "") {
            HStack { Text(title); Spacer(); Text(value).color(.secondary) }.padding(h: 12, v: 8)
        }
        VStack(spacing: 12, alignment: .leading) {
            Text("Hello \\(count(items))").font(.title)
            Toggle(isOn: $notifications)
            TextField("Search", text: $query).limit(20)
            Button("Add") { withAnimation { items.append(["id": count(items) + 1, "title": "Two"]) } }
            if notifications { Text("On").transition(.fade) } else { Text("Off") }
            for item, i in items key item.id { Row(title: item.title, value: "#\\(i)").onTap { items.remove(at: i) } }
        }.padding(16).background(.surface)
        """,
        """
        state count = 300
        state selected = -1
        ScrollView {
            List {
                for i in range(count) {
                    HStack(spacing: 10) {
                        ZStack { Circle().frame(width: 36, height: 36).fill(.accent); Text("U").color(.white) }
                        VStack(spacing: 2, alignment: .leading) { Text("Row \\(i)").font(.headline); Text(i % 2 == 0 ? "online" : "offline").color(.secondary) }
                        Spacer()
                        if selected == i { Image("checkmark") }
                    }.padding(8).onTap { selected = i }
                }
            }
        }
        """,
        """
        state on = false
        state level = 0.5
        state step = 1
        state angle = 0
        VStack(spacing: 8) {
            Rect().frame(width: 120, height: 80).gradient(colors: ["accent", "purple"], angle: 90).cornerRadius(12).shadow(color: .black, radius: 8, x: 0, y: 2, opacity: 0.3)
            Circle().frame(width: 40, height: 40).fill(.red).blur(3).rotation3D(angle, axis: "y", perspective: 500).mask("circle")
            Path("M0 0 L10 0 L5 8 Z").frame(width: 20, height: 16).fill(.accent)
            Text("**Bold** and [link](https://example.com)").markdown().selectable().onLink { emit("link", url) }
            Slider(value: $level, min: 0, max: 1)
            StepSlider(value: step, steps: ["Off", "On", "Max"], markers: [11, 15]).onChange { step = newValue }
            Progress(level)
            Spinner().frame(width: 20, height: 20)
            Text("pulse").keyframes(opacity: [0, 1, 0], times: [0, 0.5, 1], duration: 1, repeat: true).matchedGeometry("p")
            Grid(columns: 3) { for i in range(7) { Text("\\(i)").frame(height: 20).background(.card) } }
            Wrap(spacing: 4) { for w in ["a", "bb", "ccc", "dddd"] { Text(w).padding(4).border(.separator, 1) } }
            Button("Spin") { withAnimation { angle += 45; on.toggle() } }.disabled(!on && level > 0.9)
        }.padding(12).onDrag { angle = dx }
        """,
    ]

    static let corpus: [Data] = {
        (samples + extraCorpus).compactMap { source in
            (try? LoomCompiler.compile(source, prelude: LoomFuzz.prelude)).map { $0.encoded() }
        }
    }()

    static let modelPayloadCorpus: [Data] = {
        let staticTri = ModelPreviewPayload.Mesh(
            positions: [0, 0, 0, 1, 0, 0, 0, 1, 0],
            normals: [0, 0, 1, 0, 0, 1, 0, 0, 1],
            texcoords: [0, 0, 1, 0, 0, 1],
            indices: [0, 1, 2],
            material: 0
        )
        let mat = ModelPreviewPayload.Material(
            color: SIMD4(1, 0.5, 0.25, 1),
            metalness: 0.2,
            roughness: 0.6,
            texture: 0,
            lighting: .physicallyBased,
            isDoubleSided: true
        )
        let tex = ModelPreviewPayload.Texture(width: 2, height: 2, pixels: Data(repeating: 200, count: 16))
        let v1 = ModelPreviewPayload(meshes: [staticTri], materials: [mat], textures: [tex]).encoded()

        let j0 = ModelPreviewPayload.Joint(name: "root", parentIndex: -1)
        var inv1 = matrix_identity_float4x4
        inv1.columns.3 = SIMD4(0, -1, 0, 1)
        let j1 = ModelPreviewPayload.Joint(name: "tip", parentIndex: 0, bindTranslation: SIMD3(0, 1, 0), inverseBindMatrix: inv1)
        let skinnedMesh = ModelPreviewPayload.Mesh(
            positions: [0, 0, 0, 1, 0, 0, 0, 2, 0],
            normals: [0, 0, 1, 0, 0, 1, 0, 0, 1],
            texcoords: [0, 0, 1, 0, 0, 1],
            indices: [0, 1, 2],
            material: 0,
            jointIndices: [0, 0, 0, 0, 0, 1, 0, 0, 1, 0, 0, 0],
            jointWeights: [1, 0, 0, 0, 0.5, 0.5, 0, 0, 1, 0, 0, 0]
        )
        let q90 = simd_quatf(angle: .pi / 2, axis: SIMD3(0, 0, 1)).vector
        let clip = ModelPreviewPayload.AnimationClip(
            name: "bend",
            duration: 1.0,
            tracks: [
                ModelPreviewPayload.AnimationTrack(
                    jointIndex: 1,
                    times: [0, 0.5, 1.0],
                    translations: [0, 1, 0, 0, 1.2, 0, 0, 1, 0],
                    rotations: [0, 0, 0, 1, q90.x, q90.y, q90.z, q90.w, 0, 0, 0, 1],
                    scales: [1, 1, 1, 1.1, 1.1, 1.1, 1, 1, 1]
                )
            ],
            events: [ModelPreviewPayload.AnimationEvent(time: 0.5, name: "mid")]
        )
        let v2Small = ModelPreviewPayload(
            meshes: [skinnedMesh],
            materials: [mat],
            textures: [tex],
            skeleton: ModelPreviewPayload.Skeleton(joints: [j0, j1]),
            animations: [clip]
        ).encoded()

        let v2StaticRig = ModelPreviewPayload(
            meshes: [skinnedMesh],
            materials: [],
            textures: [],
            skeleton: ModelPreviewPayload.Skeleton(joints: [j0, j1]),
            animations: []
        ).encoded()

        let hero = DemoCharacter3D.payload().encoded()
        return [v1, v2Small, v2StaticRig, hero]
    }()

    static let extremeU32: [UInt32] = [
        0, 1, 2, 3, 4, 7, 16, 255, 256, 257, 65535, 65536, 1_000_000,
        0x7fff_ffff, 0x8000_0000, 0xffff_fffe, 0xffff_ffff,
        0x3f80_0000, 0xbf80_0000, 0x7f80_0000, 0xff80_0000, 0x7fc0_0000
    ]

    static func writeWord(_ word: UInt32, to bytes: inout [UInt8], at offset: Int) {
        for k in 0..<4 { bytes[offset + k] = UInt8(truncatingIfNeeded: word >> (8 * k)) }
    }

    static func mutateModelPayload(_ rng: inout LoomFuzzRng) -> Data {
        if rng.chance(8) {
            let len = rng.below(512)
            var bytes = [UInt8](repeating: 0, count: len)
            for i in 0 ..< len { bytes[i] = UInt8(rng.below(256)) }
            return Data(bytes)
        }
        var data = rng.pick(modelPayloadCorpus)
        if rng.chance(2) { return data }
        var bytes = [UInt8](data)
        let ops = 1 + rng.below(6)
        for _ in 0 ..< ops {
            guard !bytes.isEmpty else { break }
            switch rng.below(8) {
            case 0:
                bytes[rng.below(bytes.count)] ^= UInt8(1 << rng.below(8))
            case 1:
                bytes[rng.below(bytes.count)] = UInt8(rng.below(256))
            case 2:
                if bytes.count >= 4 {
                    let at = rng.chance(60) ? (rng.below(bytes.count / 4) * 4) : rng.below(bytes.count - 3)
                    writeWord(rng.pick(extremeU32), to: &bytes, at: at)
                }
            case 3:
                if bytes.count >= 32 {
                    let headerField = rng.below(8) * 4
                    writeWord(rng.pick(extremeU32), to: &bytes, at: headerField)
                }
            case 4:
                if bytes.count > 4 {
                    let cut = rng.below(bytes.count)
                    bytes.removeSubrange(cut ..< bytes.count)
                }
            case 5:
                let extra = 1 + rng.below(32)
                for _ in 0 ..< extra { bytes.append(UInt8(rng.below(256))) }
            case 6:
                let at = rng.below(bytes.count)
                let n = min(bytes.count - at, 1 + rng.below(24))
                let slice = Array(bytes[at ..< (at + n)])
                bytes.insert(contentsOf: slice, at: rng.below(bytes.count))
            default:
                if bytes.count > 8 {
                    let a = rng.below(bytes.count)
                    let b = min(bytes.count, a + 1 + rng.below(16))
                    bytes.removeSubrange(a ..< b)
                }
            }
        }
        data = Data(bytes)
        return data
    }

    public static func input(_ target: Target, seed: UInt64, iteration: Int) -> Data {
        var rng = LoomFuzzRng(seed: seed, iteration: iteration)
        switch target {
        case .decoder: return mutate(corpus.isEmpty ? Data() : rng.pick(corpus), &rng)
        case .compiler:
            if iteration.isMultiple(of: 2) { return Data(tokenSoup(&rng).utf8) }
            return mutate(Data(rng.pick(samples + [pluginSample] + regressionSources).utf8), &rng)
        case .runtime:
            if iteration.isMultiple(of: 10) { return Data(rng.pick([pluginSample] + regressionSources).utf8) }
            var grammar = LoomFuzzGrammar(rng: rng)
            let program = Data(grammar.program().utf8)
            return iteration.isMultiple(of: 3) ? mutate(program, &rng) : program
        case .json, .regex, .date:
            let examples: [String]
            switch target {
            case .json: examples = ["null", "[1,-2.1,3e4, false]", #"{"a":{"b":["\uD83D\uDE00",null]}}"#, String(repeating: "[", count: 25) + "0" + String(repeating: "]", count: 25)]
            case .regex: examples = ["^\\d+$", "(a+)+b", "[é-☀]", "(a|)*$", "[^0-9]"]
            default: examples = ["2026-11-24T12:34:56Z", "2024-02-29T20:00:00+05:30", "2025-02-29T00:00:00Z", "9999-12-31T23:59:59-01:00"]
            }
            let input = Data(rng.pick(examples).utf8)
            return iteration.isMultiple(of: 6) ? input : mutate(input, &rng)
        case .vm: return Data("vm seed \(seed) iteration \(iteration)\n".utf8)
        case .modelPayload: return mutateModelPayload(&rng)
        case .audioPayload:
            let channels = iteration.isMultiple(of: 2) ? 1 : 2
            let samples = [Float](repeating: 0.25, count: 12 * channels)
            let input = LoomAudioPayload(sampleRate: 8000, channels: channels, frames: 12, samples: samples).encoded()
            return iteration.isMultiple(of: 6) ? input : mutate(input, &rng)
        case .gltf: return mutateGLTF(&rng)
        case .shader: return shaderInput(&rng, iteration: iteration)
        }
    }

    public static func run(_ target: Target, seed: UInt64, iteration: Int) {
        let data = input(target, seed: seed, iteration: iteration)
        var rng = LoomFuzzRng(seed: seed &+ 0x5851_F42D_4C95_7F2D, iteration: iteration)
        if target == .vm { rng = LoomFuzzRng(seed: seed, iteration: iteration) }
        execute(target, data, &rng)
    }

    public static func execute(_ target: Target, _ data: Data, _ rng: inout LoomFuzzRng) {
        switch target {
        case .decoder:
            if let doc = try? Document(data: data) { exercise(doc, &rng) }
        case .compiler, .runtime:
            let source = String(decoding: data, as: UTF8.self)
            if target == .compiler {
                _ = LoomSyntax.tokens(source)
                _ = LoomFormatter.format(source)
                _ = LoomCompletion.complete(source, cursor: rng.below(source.utf16.count + 1), data: LoomCompletionData(prelude: LoomFuzz.prelude))
            }
            let prelude = target == .runtime || rng.chance(25) ? LoomFuzz.prelude : nil
            if let doc = try? LoomCompiler.compile(source, prelude: prelude, trust: .user), let decoded = try? Document(data: doc.encoded()) {
                exercise(decoded, &rng, trust: .user)
            }
        case .json:
            if let value = LoomJSON.parse(String(decoding: data, as: UTF8.self)), let encoded = LoomJSON.encode(value) {
                _ = LoomJSON.parse(encoded)
            }
        case .regex:
            let pattern = String(decoding: data, as: UTF8.self)
            _ = LoomRegex.matches(rng.pick(strings) + String(repeating: "a", count: rng.below(256)), pattern: pattern)
        case .date:
            _ = LoomDate.parse(String(decoding: data, as: UTF8.self))
        case .vm:
            let env = DefaultEnvironment(strings: ["k": "%@ %1$@ {0} %d %2$d", "p": "# item"])
            let verbose = ProcessInfo.processInfo.environment["LOOM_FUZZ_VERBOSE"] != nil
            for _ in 0..<16 {
                let expr = randomExpr(&rng)
                let slots = (0..<4).map { _ in randomValue(&rng, depth: 3) }
                let locals = (0..<3).map { _ in randomValue(&rng, depth: 2) }
                if verbose { FileHandle.standardError.write(Data("code \(expr.code)\nslots \(slots)\nlocals \(locals)\n".utf8)) }
                _ = VM.eval(expr, slots: slots, locals: locals, env: env)
            }
        case .gltf:
            executeGLTF(data, &rng)
        case .shader:
            executeShader(data, &rng)
        case .audioPayload:
            let bytes = (Data([0, 0, 0]) + data).dropFirst(3)
            for limits in [LoomAudioLimits.untrusted, .plugin, .standard] {
                let valid = (try? LoomAudioPayload.validateEncoded(bytes, limits: limits)) != nil
                let payload = try? LoomAudioPayload.decode(bytes, limits: limits)
                precondition(valid == (payload != nil))
                if let payload { precondition(payload.encoded() == bytes) }
            }
        case .modelPayload:
            _ = try? ModelPreviewPayload.decode(data, limits: .untrusted)
            _ = try? ModelPreviewPayload.decode(data, limits: .plugin)
            if let payload = try? ModelPreviewPayload.decode(data, limits: .standard) {
                let reencoded = payload.encoded()
                _ = try? ModelPreviewPayload.decode(reencoded, limits: .standard)
                if let asset = try? Model3DAsset(id: "fuzz", payload: payload, limits: .standard) {
                    let player = AnimationPlayer3D(asset: asset)
                    for clip in asset.clips.prefix(2) {
                        player.play(clip: clip.name, loop: rng.chance(50), blend: rng.chance(50) ? 0.15 : 0)
                        player.advance(dt: Float(rng.below(200)) * 0.01)
                        player.evaluatePose()
                    }
                    if let first = asset.submeshes.first?.vertices.first {
                        _ = AnimationPlayer3D.skinPoint(
                            F3(first.px, first.py, first.pz),
                            normal: F3(first.nx, first.ny, first.nz),
                            joints: SIMD4<UInt16>(first.j0, first.j1, first.j2, first.j3),
                            weights: F4(first.w0, first.w1, first.w2, first.w3),
                            skinMatrices: player.skinMatrices
                        )
                    }
                }
            }
        }
    }

    static func mutate(_ valid: Data, _ rng: inout LoomFuzzRng) -> Data {
        var bytes = [UInt8](valid)
        guard !bytes.isEmpty else { return valid }
        for _ in 0..<(1 + rng.below(8)) {
            switch rng.below(6) {
            case 0: bytes[rng.below(bytes.count)] = UInt8(rng.below(256))
            case 1: bytes[rng.below(bytes.count)] ^= UInt8(1 << rng.below(8))
            case 2: if bytes.count > 8 { bytes.removeSubrange((1 + rng.below(bytes.count - 1))..<bytes.count) }
            case 3: bytes.insert(UInt8(rng.below(256)), at: rng.below(bytes.count))
            case 4:
                let at = rng.below(bytes.count)
                let n = min(bytes.count - at, 1 + rng.below(16))
                bytes.insert(contentsOf: bytes[at..<(at + n)], at: rng.below(bytes.count))
            default: bytes[rng.below(bytes.count)] = rng.pick([0x00, 0x7f, 0x80, 0xff, 0xfe])
            }
        }
        return Data(bytes)
    }

    static let tokens = ["VStack", "HStack", "ZStack", "List", "ScrollView", "Grid", "Text", "Button", "Toggle", "Slider", "Image", "Spacer", "for", "in", "key", "if", "else", "on", "state", "component", "import", "format", "x", "y", "items", "=", "{", "}", "(", ")", "[", "]", ",", ":", ".", "$", "\"s\"", "\"\\(x)\"", "\"\\(", "1", "2.5", "-", "+", "*", "/", "%", "&&", "||", "!", "?", "??", "==", "<", "padding", "frame", "color", "emit", "content", "withAnimation", "append", "remove", "toggle", "range", "sort", "join", "l10n", "\n", " ", ";", "//", "/*", "*/", "#"]

    static func tokenSoup(_ rng: inout LoomFuzzRng) -> String {
        var source = ""
        for _ in 0..<(1 + rng.below(60)) { source += rng.pick(tokens) + (rng.chance(70) ? " " : "") }
        return source
    }

    static let strings: [String] = ["", "a", "Hello, World", "#ff0000", "#12345678", "**b** [l](x)", "%@ %1$@ {0}", "\u{1F600}\u{200D}", String(repeating: "w", count: 300), "checkmark", "../etc/passwd", "k", "p", "\n\t"]

    static func randomValue(_ rng: inout LoomFuzzRng, depth: Int) -> Value {
        switch rng.below(depth > 0 ? 10 : 8) {
        case 0: return .null
        case 1: return .bool(rng.chance(50))
        case 2: return .int(rng.pick([0, 1, -1, 7, 255, 100_000, Int.max, Int.min, Int(Int32.max)]))
        case 3: return .double(rng.pick([0.5, -0.0, 1e300, -1e300, .nan, .infinity, -.infinity, 1e-300, 9.3e18, 1e19, 3.7]))
        case 4, 5: return .string(rng.pick(strings))
        case 6: return .int(rng.below(40))
        case 7: return .string(String(repeating: rng.pick(["x", "é", "\u{1F600}"]), count: rng.below(64)))
        case 8: return .list((0..<rng.below(6)).map { _ in randomValue(&rng, depth: depth - 1) })
        default:
            var r: [String: Value] = [:]
            for _ in 0..<rng.below(4) { r[rng.pick(["id", "title", "count", "f", "x"])] = randomValue(&rng, depth: depth - 1) }
            return .record(r)
        }
    }

    static func randomExpr(_ rng: inout LoomFuzzRng) -> Expr {
        let n = 1 + rng.below(48)
        var code: [Instr] = []
        for pc in 0..<n {
            switch rng.below(14) {
            case 0, 1: code.append(.push(randomValue(&rng, depth: 2)))
            case 2: code.append(.slot(Int32(rng.below(6))))
            case 3: code.append(.local(Int32(rng.below(5))))
            case 4: code.append(.field(rng.pick(["count", "first", "last", "isEmpty", "upper", "lower", "title", "id", "zz"])))
            case 5: code.append(.index)
            case 6: code.append(.unary(rng.chance(50) ? .not : .neg))
            case 7: code.append(.binary(BinaryOp(rawValue: UInt8(rng.below(14))) ?? .add))
            case 8:
                let target = Int32(pc + 1 + rng.below(n - pc))
                switch rng.below(3) {
                case 0: code.append(.jump(target))
                case 1: code.append(.jumpIfFalse(target))
                default: code.append(.shortCircuit(rng.pick([BinaryOp.and, .or, .coalesce]), target))
                }
            case 9, 10: code.append(.call(rng.pick(Builtin.allCases), UInt8(rng.below(5))))
            case 11: code.append(.concat(UInt16(rng.below(5))))
            case 12: code.append(.makeList(UInt16(rng.below(5))))
            default: code.append(.makeRecord((0..<rng.below(4)).map { _ in rng.pick(["id", "title", "x"]) }))
            }
        }
        return Expr(code: code)
    }

    public static func exercise(_ doc: Document, _ rng: inout LoomFuzzRng, trust: LoomTrust = .untrusted) {
        let sizes = [CGSize(width: 0, height: 0), CGSize(width: 1, height: 1), CGSize(width: 320, height: 480), CGSize(width: 2400, height: 300), CGSize(width: 37.5, height: 999.25), CGSize(width: 90, height: 4000)]
        #if LOOM_PORTABLE
        let session = LoomLayoutSession(document: doc, measurer: FuzzTextMeasurer(), trust: trust)
        var viewport = CGSize(width: 320, height: 480)
        _ = session.layout(in: viewport)
        for _ in 0..<(4 + rng.below(12)) {
            if session.runtime.exceeded != nil { break }
            switch rng.below(7) {
            case 0:
                if !doc.state.isEmpty { session.runtime.set(doc.state[rng.below(doc.state.count)].name, randomValue(&rng, depth: 2)) }
            case 1:
                if !doc.actions.isEmpty { session.runtime.perform(action: Int32(rng.below(doc.actions.count)), on: nil, arguments: (0..<rng.below(3)).map { _ in randomValue(&rng, depth: 1) }) }
            case 2:
                if !doc.handlers.isEmpty { _ = session.runtime.handle(rng.pick(doc.handlers).name, (0..<rng.below(3)).map { _ in randomValue(&rng, depth: 1) }) }
            case 3:
                viewport = rng.pick(sizes)
            case 4:
                var tappable: [Element] = []
                session.runtime.root.forEachDescendant { if $0.style.onTap != nil || $0.style.onChange != nil { tappable.append($0) } }
                if !tappable.isEmpty {
                    let e = rng.pick(tappable)
                    if let a = e.style.onTap ?? e.style.onChange { session.runtime.perform(action: a, on: e, arguments: [randomValue(&rng, depth: 1)]) }
                }
            case 5:
                var scroll: Element?
                session.runtime.root.forEachDescendant { if scroll == nil, $0.kind.isScroll { scroll = $0 } }
                if let scroll {
                    scroll.scrollOffset.y = CGFloat(rng.pick([0, 40, 5000, -30, 1e6]))
                }
            default:
                break
            }
            let started = Date()
            _ = session.layout(in: viewport)
            _ = session.runAppearanceHandlers()
            if ProcessInfo.processInfo.environment["LOOM_FUZZ_VERBOSE"] != nil {
                FileHandle.standardError.write(Data("update \(Int(Date().timeIntervalSince(started) * 1000)) ms, \(session.runtime.liveElements) elements, frame \(viewport), exceeded \(session.runtime.exceeded ?? "-")\n".utf8))
            }
        }
        _ = session.runtime.exceeded
        #else
        let view = LoomView(document: doc, frame: CGRect(x: 0, y: 0, width: 320, height: 480), trust: trust)
        view.updateNow()
        for _ in 0..<(4 + rng.below(12)) {
            if view.runtime.exceeded != nil { break }
            switch rng.below(7) {
            case 0:
                if !doc.state.isEmpty { view.runtime.set(doc.state[rng.below(doc.state.count)].name, randomValue(&rng, depth: 2)) }
            case 1:
                if !doc.actions.isEmpty { view.runtime.perform(action: Int32(rng.below(doc.actions.count)), on: nil, arguments: (0..<rng.below(3)).map { _ in randomValue(&rng, depth: 1) }) }
            case 2:
                if !doc.handlers.isEmpty { view.handle(rng.pick(doc.handlers).name, (0..<rng.below(3)).map { _ in randomValue(&rng, depth: 1) }) }
            case 3:
                view.setFrameSize(rng.pick(sizes))
            case 4:
                var tappable: [Element] = []
                view.runtime.root.forEachDescendant { if $0.style.onTap != nil || $0.style.onChange != nil { tappable.append($0) } }
                if !tappable.isEmpty {
                    let e = rng.pick(tappable)
                    if let a = e.style.onTap ?? e.style.onChange { view.runtime.perform(action: a, on: e, arguments: [randomValue(&rng, depth: 1)]) }
                }
            case 5:
                if let scroll = view.firstScroll() {
                    scroll.scrollOffset.y = CGFloat(rng.pick([0, 40, 5000, -30, 1e6]))
                }
            default:
                break
            }
            let started = Date()
            view.updateNow()
            if ProcessInfo.processInfo.environment["LOOM_FUZZ_VERBOSE"] != nil {
                FileHandle.standardError.write(Data("update \(Int(Date().timeIntervalSince(started) * 1000)) ms, \(view.runtime.liveElements) elements, \(view.subviews.count) views, frame \(view.frame.size), exceeded \(view.runtime.exceeded ?? "-")\n".utf8))
            }
        }
        _ = view.runtime.exceeded
        #endif
    }
}
