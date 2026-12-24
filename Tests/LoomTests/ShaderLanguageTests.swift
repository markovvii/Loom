import Foundation
import LoomCompiler
@testable import LoomCore
import XCTest

final class ShaderLanguageTests: XCTestCase {
    static let packageRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    static func builtInCorpus() throws -> [(name: String, source: String)] {
        let text = try String(contentsOf: packageRoot.appendingPathComponent("Sources/LoomUI/Shaders/LoomShaders.metal"), encoding: .utf8)
        var chunks: [String] = []
        var current = ""
        var depth = 0
        for line in text.components(separatedBy: "\n") {
            if depth == 0, current.isEmpty, line.hasPrefix("#") || line.trimmingCharacters(in: .whitespaces).isEmpty { continue }
            current += line + "\n"
            depth += line.filter { $0 == "{" }.count - line.filter { $0 == "}" }.count
            if depth == 0, line.contains("}") || line.hasSuffix(";") {
                chunks.append(current)
                current = ""
            }
        }
        let helpers = chunks.filter { $0.hasPrefix("static ") || $0.hasPrefix("constant ") }
        return chunks.compactMap { chunk -> (String, String)? in
            guard chunk.hasPrefix("LOOM_"), let open = chunk.firstIndex(of: "("), let close = chunk.firstIndex(of: ")") else { return nil }
            let name = String(chunk[chunk.index(after: open) ..< close])
            let used = helpers.filter { h in
                guard let paren = h.firstIndex(of: h.hasPrefix("constant ") ? "[" : "(") else { return false }
                if h.hasPrefix("constant ") { return chunk.contains(h[..<paren].split(separator: " ").last.map(String.init) ?? "_") }
                let helperName = h[..<paren].split(separator: " ").last.map(String.init) ?? ""
                return chunk.contains(helperName + "(") || helpers.contains { $0 != h && $0.contains(helperName + "(") && chunk.contains(($0[..<($0.firstIndex(of: "(") ?? $0.endIndex)].split(separator: " ").last.map(String.init) ?? "_") + "(") }
            }
            return (name, used.joined() + chunk)
        }
    }

    func testBuiltInShadersAreInsideTheSubset() throws {
        let corpus = try Self.builtInCorpus()
        XCTAssertGreaterThanOrEqual(corpus.count, 16)
        var failures: [String] = []
        let dump = ProcessInfo.processInfo.environment["LOOM_SHADER_DUMP"].map { URL(fileURLWithPath: $0) }
        for (name, source) in corpus {
            do {
                let program = try LoomShaderLanguage.compile(source, name: name)
                let decoded = try LoomShaderProgram(value: program.value)
                XCTAssertEqual(decoded, program, name)
                if let dump {
                    try (LoomShaderCode.header + "\n" + program.metalSource(name: name)).write(to: dump.appendingPathComponent("\(name).metal"), atomically: true, encoding: .utf8)
                    try program.wgslSource().write(to: dump.appendingPathComponent("\(name).wgsl"), atomically: true, encoding: .utf8)
                }
            } catch {
                failures.append("\(name): \(error)")
            }
        }
        XCTAssertEqual(failures, ["loom_blob: 26:25: a for loop counts with constants: for (int i = 0; i < 8; i++); for a bound known only at run time, loop to a constant maximum and break"])
    }

    func testWGSLFixturesAreCurrent() throws {
        let dir = Self.packageRoot.appendingPathComponent("Tests/Fixtures/shader-language")
        let update = ProcessInfo.processInfo.environment["LOOM_UPDATE_SHADER_FIXTURES"] != nil
        if update { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
        var expected: Set<String> = []
        let material = ("material_surface", """
        LOOM_MATERIAL(material_surface) {
            float3 axis = surface.model * normalize(surface.localNormal);
            float facing = saturate(dot(surface.normal, surface.view)) + saturate(dot(surface.localNormal, surface.localView));
            half4 behind = inputs.sample0(surface.screen);
            float3 tint = surface.color.rgb * 0.5 + surface.local * 0.25 + surface.world * 0.25 + axis * 0.1;
            return mix(behind, half4(half3(tint * facing + u.camera.xyz * 0.0 + u.light.xyz * u.light.w * 0.0), 1), half(loom_arg(u, 0, 0.5)));
        }
        """)
        let place = ("place_orbit", """
        float orbit(float i, float t) { return i * 0.7 + t; }
        LOOM_PLACE(place_orbit) {
            float a = orbit(instance.index, u.time);
            float2 center = u.size * 0.5 + float2(cos(a), sin(a)) * u.size.y * 0.4;
            return float4x4(float4(center, 6.0 + u.args[0].x, a), float4(1, 0.5, 0, 1), float4(0), float4(fract(a), 0, 0, 0));
        }
        """)
        for (name, source) in try Self.builtInCorpus() + [material, place] {
            guard let program = try? LoomShaderLanguage.compile(source, name: name) else { continue }
            let file = dir.appendingPathComponent("\(name).wgsl")
            expected.insert(file.lastPathComponent)
            if update { try program.wgslSource().write(to: file, atomically: true, encoding: .utf8) }
            XCTAssertEqual(try? String(contentsOf: file, encoding: .utf8), program.wgslSource(), "\(name): run with LOOM_UPDATE_SHADER_FIXTURES=1")
        }
        let present = Set(try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasSuffix(".wgsl") })
        XCTAssertEqual(present, expected)
    }

    func testPreludeFamiliesShareTheirShadersWithTheDocumentsThatUseThem() throws {
        let prelude = #"""
        component Plain() { Text("plain") }
        //@family glows
        shader familyGlow """
        LOOM_FILL(familyGlow) { return half4(half3(loom_arg(u, 0, 0.5)), 1); }
        """
        component Glow(level = 0.5) { MetalView("familyGlow", args: [level]).frame(width: 40, height: 40) }
        """#
        let using = try LoomCompiler.compile("Glow(level: 0.25)", prelude: prelude, trust: .user)
        let shaders = LoomShaderCode.shaders(in: using.meta)
        XCTAssertEqual(shaders.map(\.name), ["familyGlow"])
        XCTAssertNotNil(shaders.first?.program)
        let other = try LoomCompiler.compile("Plain()", prelude: prelude, trust: .user)
        XCTAssertTrue(LoomShaderCode.shaders(in: other.meta).isEmpty)
        let own = try LoomCompiler.compile(#"""
        shader familyGlow """
        LOOM_FILL(familyGlow) { return half4(1, 0, half(loom_arg(u, 0, 0)), 1); }
        """
        Glow()
        """#, prelude: prelude, trust: .user)
        let replaced = try XCTUnwrap(LoomShaderCode.shaders(in: own.meta).first?.source)
        XCTAssertNotEqual(replaced, shaders.first?.source)
    }

    func testRejectsEverythingOutsideTheSubset() {
        let cases: [(String, String)] = [
            ("#include <metal_stdlib>\nLOOM_FILL(s) { return half4(1); }", "preprocessor"),
            ("LOOM_FILL(s) { device float *p; return half4(1); }", "unknown type device"),
            ("LOOM_FILL(s) { float a = 1; float *p = &a; return half4(1); }", "pointers"),
            ("LOOM_FILL(s) { float a = 0; while (a < 1) { a += 0.1; } return half4(a); }", "while loops"),
            ("LOOM_FILL(s) { float a = 0; for (int i = 0; i < int(u.time); i++) { a += 1; } return half4(a); }", "counts with constants"),
            ("LOOM_FILL(s) { float a = 0; for (int i = 0; i < 2000; i++) { a += 1; } return half4(a); }", "at most 1024"),
            ("LOOM_FILL(s) { float a = 0; for (int i = 0; i < 1000; i++) { for (int j = 0; j < 1000; j++) { a += 1; } } return half4(a); }", "nested for loops"),
            ("LOOM_FILL(s) { float a = 0; for (int i = 0; i < 8; i--) { a += 1; } return half4(a); }", "never ends"),
            ("LOOM_FILL(s) { float a = 0; for (int i = 0; i < 8; i++) { i = 7; a += 1; } return half4(a); }", "read-only"),
            ("float f(float x) { return g(x); }\nfloat g(float x) { return f(x); }\nLOOM_FILL(s) { return half4(f(1)); }", "unknown function g"),
            ("float f(float x) { return f(x); }\nLOOM_FILL(s) { return half4(f(1)); }", "unknown function f"),
            ("void f(thread float &x) { x = 1; }\nLOOM_FILL(s) { return half4(1); }", "return a value"),
            ("float f(thread float &x) { return x; }\nLOOM_FILL(s) { return half4(1); }", "references"),
            ("LOOM_FILL(s) { float a = 1.5 % 2.0; return half4(a); }", "use fmod"),
            ("LOOM_FILL(s) { return half4(texture.sample(position)); }", "unknown name texture"),
            ("LOOM_FILL(s) { return layer.sample(position); }", "unknown name layer"),
            ("LOOM_COLOR_EFFECT(s) { return color * surface.world.x; }", "unknown name surface"),
            ("LOOM_FILL(s) { return half4(u.camera); }", "not available in a fill shader"),
            ("LOOM_FILL(s) { int2 i = float3(1); return half4(i.x); }", "expected int2, got float3"),
            ("LOOM_FILL(s) { if (1) { return half4(1); } return half4(0); }", "a condition is a bool"),
            ("LOOM_FILL(s) { float a[300]; return half4(1); }", "array size"),
            ("LOOM_FILL(s) { switch (1) { } return half4(1); }", "switch"),
            ("LOOM_FILL(s) { discard_fragment(); return half4(1); }", "discard_fragment"),
            ("LOOM_FILL(s) { return half4(as_type<float>(1u)); }", "as_type"),
            ("LOOM_FILL(t) { return half4(1); }", "must define"),
            ("LOOM_FILL(s) { return half4(1); }\nLOOM_FILL(t) { return half4(0); }", "own shader block"),
            ("LOOM_KERNEL(s) { }", "unknown entry"),
            ("LOOM_FILL(s) { float x = 1; float x = 2; return half4(x); }", "declared twice"),
            ("LOOM_FILL(s) { return half4(1) }", "expected ;"),
            ("LOOM_FILL(s) { return half4(1); ", "expected }"),
            ("LOOM_FILL(s) { return half4(" + String(repeating: "(", count: 400) + "1" + String(repeating: ")", count: 400) + "); }", "nested too deeply"),
            ("LOOM_FILL(s) { float a = 1e40; return half4(a); }", "out of range"),
            ("LOOM_FILL(s) { int a = 99999999999; return half4(a); }", "out of range"),
            ("LOOM_FILL(s) { return half4(position.q); }", "has no member q"),
            ("LOOM_FILL(s) { float2 p = position; p.xx = float2(1); return half4(p.x); }", "each component once"),
            ("LOOM_FILL(s) { return half4(1); } @", "unexpected character @"),
        ]
        for (source, expected) in cases {
            let started = Date()
            defer { XCTAssertLessThan(Date().timeIntervalSince(started), 0.2, source) }
            XCTAssertThrowsError(try LoomShaderLanguage.compile(source, name: "s"), source) { error in
                XCTAssertTrue("\(error)".contains(expected), "\(source): \(error)")
            }
        }
    }

    func testLoopsBecomeCountedLoops() throws {
        let cases: [(String, Int32, Int, Int32)] = [
            ("for (int i = 0; i < 8; i++)", 0, 8, 1),
            ("for (int i = 1; i <= 7; ++i)", 1, 7, 1),
            ("for (int i = 6; i >= 0; i--)", 6, 7, -1),
            ("for (uint i = 0; i < 10; i += 3)", 0, 4, 3),
            ("for (int i = 10; i > 0; i -= 4)", 10, 3, -4),
            ("for (int i = 0; 5 > i; i++)", 0, 5, 1),
            ("for (int i = 0; i != 6; i += 2)", 0, 3, 2),
            ("for (int i = 0; i < N * 2; i++)", 0, 8, 1),
        ]
        for (header, start, count, step) in cases {
            let source = "constant int N = 4;\nLOOM_FILL(s) { float a = 0; \(header) { if (a > 3) { break; } a += 1; } return half4(a); }"
            let program = try LoomShaderLanguage.compile(source, name: "s")
            let loops = program.entry.body.compactMap { stmt -> (Int32, Int, Int32)? in
                if case let .loop(_, s, c, d, _) = stmt { return (s, c, d) }
                return nil
            }
            XCTAssertEqual(loops.count, 1, header)
            XCTAssertEqual(loops.first?.0, start, header)
            XCTAssertEqual(loops.first?.1, count, header)
            XCTAssertEqual(loops.first?.2, step, header)
        }
    }

    func testImplicitConversionsBecomeExplicit() throws {
        let program = try LoomShaderLanguage.compile("""
        static float twice(float x) { return x * 2; }
        LOOM_FILL(s) {
            int k = 3;
            float3 c = 0;
            c += float(k) / 4;
            c.rg = max(c.rg, 0.5h);
            half4 r = half4(half3(c), 1.0h) * twice(k);
            return r;
        }
        """, name: "s")
        let wgsl = program.wgslSource()
        XCTAssertTrue(wgsl.contains("lf0(f32(v1))"), wgsl)
        XCTAssertTrue(wgsl.contains("vec3<f32>(0.0f)"), wgsl)
        XCTAssertTrue(wgsl.contains("let lt1 = max(v2.xy, vec2<f32>(0.5f));"), wgsl)
        let metal = program.metalSource(name: "s")
        XCTAssertTrue(metal.contains("LOOM_FILL(s) {"), metal)
        XCTAssertTrue(metal.contains("static float ls_s_f0(float v0, constant LoomUniforms &u, LoomShaderInputs inputs)"), metal)
    }

    func testDocumentsBelowAppTrustCompileLoomShadersOnly() throws {
        let portable = """
        shader pulse \"\"\"
        LOOM_COLOR_EFFECT(pulse) {
            float k = 0.3 + 0.2 * sin(u.time * 3);
            return color + loom_color(u.args[0]) * half(k) * color.a;
        }
        \"\"\"
        Text("Premium").colorEffect("pulse", "#FFD60A", animated: true)
        """
        for trust in [LoomTrust.untrusted, .user, .app] {
            let doc = try LoomCompiler.compile(portable, trust: trust)
            let info = try XCTUnwrap(LoomShaderCode.shaders(in: doc.meta).first)
            XCTAssertEqual(info.colorArgs, [0])
            let program = try LoomShaderProgram(value: try XCTUnwrap(info.program))
            XCTAssertEqual(info.source, program.metalSource(name: "pulse"))
        }
        let metal = portable.replacingOccurrences(of: "float k = 0.3", with: "float k = metal::fast::sin(0.3)")
        XCTAssertNoThrow(try LoomCompiler.compile(metal, trust: .app))
        XCTAssertNil(LoomShaderCode.shaders(in: try LoomCompiler.compile(metal, trust: .app).meta).first?.program)
        XCTAssertThrowsError(try LoomCompiler.compile(metal, trust: .user)) { error in
            XCTAssertEqual((error as? CompileError)?.line, 3)
            XCTAssertTrue("\(error)".contains("Loom shaders"), "\(error)")
        }
    }

    func testDecoderRejectsMalformedProgramsWithoutCrashing() throws {
        var seeds: [Value] = []
        for (name, source) in try Self.builtInCorpus() {
            if let program = try? LoomShaderLanguage.compile(source, name: name) { seeds.append(program.value) }
        }
        var state: UInt64 = 0x9E37_79B9_7F4A_7C15
        func next(_ n: Int) -> Int {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((state >> 33) % UInt64(max(n, 1)))
        }
        func mutate(_ v: Value, depth: Int) -> Value {
            switch v {
            case let .list(items) where !items.isEmpty:
                var items = items
                let i = next(items.count)
                switch next(6) {
                case 0: items[i] = .int(next(40) - 4)
                case 1: items.remove(at: i)
                case 2: items.insert(items[next(items.count)], at: i)
                case 3: items[i] = .double(Double(next(1000)) / 7)
                default: items[i] = mutate(items[i], depth: depth + 1)
                }
                return .list(items)
            case let .record(r):
                var fields: [String: Value] = [:]
                for k in r.keys { fields[k] = r[k] }
                let keys = fields.keys.sorted()
                if !keys.isEmpty {
                    let key = keys[next(keys.count)]
                    fields[key] = mutate(fields[key]!, depth: depth + 1)
                }
                return .record(fields)
            case let .int(i): return .int(i + next(7) - 3)
            default: return .int(next(9))
            }
        }
        var accepted = 0
        for iteration in 0 ..< 3000 {
            var v = seeds[iteration % seeds.count]
            for _ in 0 ... next(3) { v = mutate(v, depth: 0) }
            if let program = try? LoomShaderProgram(value: v) {
                accepted += 1
                _ = program.metalSource(name: "s")
                _ = program.wgslSource()
            }
        }
        XCTAssertLessThan(accepted, 3000)
    }

    #if os(macOS)
    func testGeneratedMetalCompiles() throws {
        var shaders: [LoomShaderInfo] = []
        for (name, source) in try Self.builtInCorpus() {
            guard let program = try? LoomShaderLanguage.compile(source, name: name), var info = LoomShaderCode.analyze(name: name, source: source, line: 1) else { continue }
            info.source = program.metalSource(name: name)
            shaders.append(info)
        }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("loom-shader-language-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("all.metal")
        try LoomShaderCode.program(shaders).write(to: file, atomically: true, encoding: .utf8)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        process.arguments = ["-sdk", "macosx", "metal", "-ffast-math", "-c", file.path, "-o", dir.appendingPathComponent("all.air").path]
        let errors = Pipe()
        process.standardError = errors
        do { try process.run() } catch { throw XCTSkip("no Metal toolchain") }
        let log = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        if log.contains("unable to find utility") { throw XCTSkip("no Metal toolchain") }
        XCTAssertEqual(process.terminationStatus, 0, log)
    }
    #endif
}
