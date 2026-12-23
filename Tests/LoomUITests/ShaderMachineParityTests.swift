import AppKit
import XCTest
@testable import LoomCompiler
@testable import LoomCore
@testable import LoomUI

final class ShaderMachineParityTests: XCTestCase {
    static let sources: [(String, [Value])] = [
        ("""
        static float wave(float x, float k) { return 0.5 + 0.5 * sin(x * k); }
        LOOM_FILL(parityWaves) {
            float2 p = position / u.size;
            float3 c = float3(wave(p.x, 9), wave(p.y, 5), wave(p.x + p.y, 3));
            for (int i = 0; i < 3; i++) { c = mix(c, c.yzx, 0.25); }
            float a = smoothstep(0.1, 0.9, p.y);
            return half4(half3(c * a), half(a));
        }
        """, []),
        ("""
        LOOM_FILL(parityGradient) {
            float4 from = loom_color(u.args[0]);
            float4 to = loom_color(u.args[1]);
            float angle = u.args[2].x * 0.0174533;
            float2 p = position / u.size - 0.5;
            float t = clamp(p.x * cos(angle) - p.y * sin(angle) + 0.5, 0.0, 1.0);
            return half4(mix(from, to, t));
        }
        """, [.list([.double(0.2), .double(0.4), .double(0.9), .double(1)]), .list([.double(1), .double(0.3), .double(0.1), .double(0.8)]), .int(30)]),
    ]

    func pixels(_ image: CGImage) -> [UInt8] {
        let w = image.width, h = image.height
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return [UInt8](Data((ctx.makeImage()!.dataProvider!.data!) as Data))
    }

    func testCPUEvaluatorMatchesMetal() throws {
        try XCTSkipUnless(LoomShaders.isAvailable, "no Metal device")
        for (source, args) in Self.sources {
            let name = String(source[source.range(of: "LOOM_FILL(")!.upperBound...].prefix { $0 != ")" })
            let doc = try LoomCompiler.compile("shader \(name) \"\"\"\n\(source)\n\"\"\"\nMetalView(\"\(name)\").frame(width: 32, height: 24)")
            let shaders = LoomShaderCode.shaders(in: doc.meta)
            var ready = false
            let key = try XCTUnwrap(LoomShaders.library(for: doc.meta, shaders: shaders) { ready = true })
            let deadline = Date().addingTimeInterval(20)
            while LoomShaders.shared.pipeline(name, library: key) == nil, !ready, Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
            let image = try XCTUnwrap(LoomShaders.renderImage(name, content: nil, size: CGSize(width: 32, height: 24), scale: 1, args: args, library: key))
            let gpu = pixels(image)
            let machine = try LoomShaderMachine(try LoomShaderProgram(value: try XCTUnwrap(shaders.first?.program)))
            machine.set(.size, SIMD4(32, 24, 0, 0))
            machine.set(.scale, SIMD4(1, 0, 0, 0))
            let packed = LoomShaderState.pack(args, theme: .light)
            for i in 0 ..< 8 where i * 4 + 3 < packed.count { machine.setArgument(i, SIMD4(packed[i * 4], packed[i * 4 + 1], packed[i * 4 + 2], packed[i * 4 + 3])) }
            var worst = 0
            for y in 0 ..< 24 {
                for x in 0 ..< 32 {
                    machine.set(.position, SIMD4(Float(x) + 0.5, Float(y) + 0.5, 0, 0))
                    let v = machine.run()
                    for c in 0 ..< 4 {
                        let cpu = Int((min(max(v[c], 0), 1) * 255).rounded())
                        worst = max(worst, abs(cpu - Int(gpu[(y * 32 + x) * 4 + c])))
                    }
                }
            }
            XCTAssertLessThanOrEqual(worst, 3, name)
        }
    }
}
