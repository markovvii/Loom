import LoomCompiler
@testable import LoomCore
import XCTest

final class ShaderMachineTests: XCTestCase {
    func machine(_ source: String) throws -> LoomShaderMachine {
        try LoomShaderMachine(try LoomShaderLanguage.compile(source, name: "s"))
    }

    func testControlFlowCallsAndArrays() throws {
        let m = try machine("""
        constant float weights[4] = {1, 2, 3, 4};
        static float twice(float x) { return x * 2; }
        static float pick(int i) { const float local[3] = {10, 20, 30}; return local[i]; }
        LOOM_FILL(s) {
            float sum = 0;
            for (int i = 0; i < 10; i++) {
                if (i == 1) { continue; }
                if (i == 4) { break; }
                sum += weights[i];
            }
            float3 v = float3(1, 2, 3);
            v.zx = v.xz;
            float2x2 m = float2x2(float2(1, 2), float2(3, 4));
            float2 w = m * float2(1, 1);
            return half4(sum, twice(twice(v.x)) + pick(7), w.x + w.y, position.x + u.args[1].y);
        }
        """)
        m.set(.position, SIMD4(5, 6, 0, 0))
        m.setArgument(1, SIMD4(0, 0.5, 0, 0))
        XCTAssertEqual(m.run(), SIMD4(8, 42, 10, 5.5))
    }

    func testIntegersWrapLikeTheGPU() throws {
        let m = try machine("""
        LOOM_FILL(s) {
            uint h = 4000000000u * 3u;
            int d = 7 / (int(position.x) - 5);
            int r = -7 % 3;
            uint shifted = 1u << 33;
            return half4(float(h % 1000u), float(d), float(r), float(shifted));
        }
        """)
        m.set(.position, SIMD4(5, 0, 0, 0))
        let out = m.run()
        XCTAssertEqual(out[0], Float((UInt32(4_000_000_000) &* 3) % 1000))
        XCTAssertEqual(out[1], 7)
        XCTAssertEqual(out[2], -1)
        XCTAssertEqual(out[3], 2)
    }

    func testSixteenPointsTakeTheirOwnWayThroughAProgram() throws {
        let m = try machine("""
        static float walk(float x) {
            float list[3] = {1, 2, 3};
            for (int i = 0; i < 6; i++) {
                if (x < 0) { return -x; }
                if (i == int(x)) { break; }
                if (i % 2 == 0) { continue; }
                list[i % 3] += x;
                x -= 0.25;
            }
            return x + list[int(x * 3) % 3];
        }
        LOOM_FILL(s) {
            float2 p = position - 6.0;
            float left = p.x > 0 && walk(p.x) > 3 ? walk(p.y) : 0.5;
            int whole = int(p.x * 7) / int(p.y);
            uint turned = uint(position.x) << uint(position.y);
            if (p.x + p.y < -4) { return half4(left, 1, 2, 3); }
            left += walk(p.x - p.y);
            return half4(left, float(whole % 5), float(turned >> 3u), sqrt(p.x) > 1 ? 1.0 : pow(abs(p.y), 1.5));
        }
        """)
        let points = (0 ..< 160).map { SIMD4<Float>(Float($0 % 16) * 0.83, Float($0 / 16) * 1.37, 0, 0) }
        let one = points.map { point in
            m.set(.position, point)
            return m.run()
        }
        XCTAssertGreaterThan(Set(one).count, 100)
        for count in [16, 7, 1] {
            for start in stride(from: 0, to: points.count, by: count) {
                let ready = min(count, points.count - start)
                for lane in 0 ..< ready { m.set(.position, lane: lane, points[start + lane]) }
                m.run(lanes: ready)
                for lane in 0 ..< ready { XCTAssertEqual(m.color(lane), one[start + lane], "\(start + lane) of \(count)") }
            }
        }
    }

    func testATextureIsReadOnlyForThePointsThatAskForIt() throws {
        let m = try machine("""
        LOOM_LAYER_EFFECT(s) {
            if (position.x < 3) { return half4(0.25); }
            return layer.sample(position);
        }
        """)
        var asked: [Float] = []
        m.sampler = { _, at, _ in
            asked.append(at.x)
            return SIMD4(at.x, at.y, 0, 1)
        }
        for lane in 0 ..< LoomShaderMachine.lanes { m.set(.position, lane: lane, SIMD4(Float(lane), 9, 0, 0)) }
        m.run(lanes: 6)
        XCTAssertEqual(asked, [3, 4, 5])
        XCTAssertEqual(m.color(2), SIMD4(repeating: 0.25))
        XCTAssertEqual(m.color(5), SIMD4(5, 9, 0, 1))
    }

    private func chain(_ branches: [Int]) -> LoomShaderProgram {
        let functions = branches.enumerated().map { i, count in
            let one = LoomShaderExpr.construct(.float4, [.float(1)])
            let inner: [LoomShaderStmt] = [.result(i == 0 ? one : .call(i - 1, []))]
            let body = (0 ..< count).reduce(inner) { body, _ in [.branch(.bool(true), body, []), .result(one)] }
            return LoomShaderFunction(parameters: 0, locals: [], returns: .float4, body: body)
        }
        return LoomShaderProgram(kind: .fill, globals: [], globalValues: [], functions: functions)
    }

    func testAChainOfCallsInsideBranchesIsRefused() throws {
        let long = chain(Array(repeating: 40, count: 128))
        XCTAssertNoThrow(try long.validate())
        XCTAssertThrowsError(try LoomShaderMachine(long))
    }

    func testTheDeepestProgramRunsInTheStackOfAWorker() throws {
        var branches = [40]
        while (try? LoomShaderMachine(chain(branches + [0]))) != nil { branches.append(0) }
        XCTAssertGreaterThan(branches.count, 80)
        let machine = try LoomShaderMachine(chain(branches)), done = expectation(description: "drawn")
        let thread = Thread {
            XCTAssertEqual(machine.run(), SIMD4(1, 1, 1, 1))
            done.fulfill()
        }
        thread.stackSize = 1 << 20
        thread.start()
        wait(for: [done], timeout: 10)
    }

    func testBuiltInCorpusRunsOnTheCPU() throws {
        for (name, source) in try ShaderLanguageTests.builtInCorpus() {
            guard let program = try? LoomShaderLanguage.compile(source, name: name) else { continue }
            let m = try LoomShaderMachine(program)
            m.sampler = { _, uv, _ in SIMD4(uv.x, uv.y, 0, 1) }
            m.set(.size, SIMD4(64, 32, 0, 0))
            m.set(.scale, SIMD4(2, 0, 0, 0))
            m.set(.time, SIMD4(0.5, 0, 0, 0))
            for i in 0 ..< 8 { m.setArgument(i, SIMD4(0.3, 0.6, 0.9, 1)) }
            for y in stride(from: 0, to: 32, by: 7) {
                for x in stride(from: 0, to: 64, by: 9) {
                    m.set(.position, SIMD4(Float(x), Float(y), 0, 0))
                    m.set(.color, SIMD4(0.2, 0.4, 0.6, 1))
                    let v = m.run()
                    XCTAssertFalse(v.x.isNaN || v.w.isNaN, "\(name) \(x),\(y)")
                }
            }
        }
    }
}
