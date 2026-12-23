import Foundation
import LoomCompiler
import LoomCore

extension LoomFuzz {
    static let shaderSamples = [
        """
        static float soft(float a, float b, float k) {
            float h = pow(clamp(0.5 + 0.5 * (a - b) / k, 0.0, 1.0), 0.6);
            return mix(a, b, h) - k * h * (1.0 - h);
        }
        constant float3 ramp[3] = {float3(1, 0, 0), float3(0, 1, 0), float3(0, 0, 1)};
        LOOM_FILL(s) {
            float2 p = position / max(u.size, float2(1));
            float d = soft(length(p - 0.5), 0.3, 0.1);
            int i = int(clamp(p.x * 3, 0.0, 2.0));
            float3 c = ramp[i] * smoothstep(0.02, 0.0, d);
            for (int k = 0; k < 4; k++) { c.rg += 0.01 * float(k); if (c.r > 2) { break; } }
            return half4(half3(c), 1.0h);
        }
        """,
        """
        LOOM_LAYER_EFFECT(s) {
            float2 cell = max(floor(u.args[0].xy), float2(1));
            float2 block = u.size / cell;
            half4 a = layer.sample(floor(position / block) * block);
            uint h = uint(position.x) * 747796405u + 2891336453u;
            h = (h >> 16) ^ h;
            return a * half(float(h & 255u) / 255.0) + inputs.sample0(position / u.size);
        }
        """,
        """
        LOOM_MATERIAL(s) {
            float facet = abs(dot(surface.normal, normalize(float3(0.3, 0.8, 0.5))));
            float3 r = reflect(-surface.view, surface.normal);
            float3 t = refract(-surface.view, surface.normal, 1.0 / 2.4);
            float3x3 m = float3x3(1);
            return half4(half3(m * (r + t) * facet), 1.0h) * loom_arg(u, 1, 0.5);
        }
        """,
    ]

    static let shaderTokens = ["LOOM_FILL(s)", "LOOM_COLOR_EFFECT(s)", "LOOM_LAYER_EFFECT(s)", "float", "float2", "float3", "half4", "int", "uint", "bool", "float3x3", "for", "if", "else", "return", "break", "continue", "(", ")", "{", "}", "[", "]", ";", ",", ".", "=", "+=", "*", "/", "%", "<", "<<", "&&", "?", ":", "-", "!", "~", "0", "1", "7", "1024", "0.5", "1e30", "0xFF", "3u", "i", "x", "position", "color", "u.args[0]", "u.time", "inputs.sample0", "layer.sample", "sin", "mix", "clamp", "normalize", "loom_color", "struct", "#", "//", "/*", "*/", "\n", "constant", "static", "thread", "&", "device"]

    static func shaderInput(_ rng: inout LoomFuzzRng, iteration: Int) -> Data {
        if iteration.isMultiple(of: 3) {
            var source = ""
            for _ in 0 ..< (1 + rng.below(80)) { source += rng.pick(shaderTokens) + (rng.chance(70) ? " " : "") }
            return Data(source.utf8)
        }
        let sample = Data(rng.pick(shaderSamples).utf8)
        return iteration.isMultiple(of: 7) ? sample : mutate(sample, &rng)
    }

    static func executeShader(_ data: Data, _ rng: inout LoomFuzzRng) {
        let source = String(decoding: data, as: UTF8.self)
        if let program = try? LoomShaderLanguage.compile(source, name: "s") {
            precondition((try? program.validate()) != nil)
            let decoded = try? LoomShaderProgram(value: program.value)
            precondition(decoded == program)
            _ = program.metalSource(name: "s")
            _ = program.wgslSource()
        }
        let document = "shader s \"\"\"\n\(source)\n\"\"\"\nMetalView(\"s\").frame(width: 20, height: 20)"
        if let doc = try? LoomCompiler.compile(document, trust: .untrusted) {
            for info in LoomShaderCode.shaders(in: doc.meta) {
                precondition(info.program.flatMap { try? LoomShaderProgram(value: $0) } != nil)
            }
        }
    }
}
