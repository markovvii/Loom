import AppKit
import Metal
import XCTest
@testable import LoomCompiler
@testable import LoomCore
@testable import LoomTools
@testable import LoomUI

final class ShaderBlockTests: XCTestCase {
    static let red = """
    shader solid \"\"\"
    LOOM_FILL(solid) {
        return loom_color(u.args[0]);
    }
    \"\"\"
    """

    static let metalRed = red.replacingOccurrences(of: "return loom_color(u.args[0]);", with: "return loom_color(u.args[0]) * half(metal::fast::sin(1.5707964));")

    func compileError(_ source: String, trust: LoomTrust = .app) -> String? {
        do {
            _ = try LoomCompiler.compile(source, trust: trust)
            return nil
        } catch let e as CompileError {
            return e.message
        } catch {
            return "\(error)"
        }
    }

    func testBlocksAreStoredWithTheirKindArgumentsAndLine() throws {
        let doc = try LoomCompiler.compile(ShaderBlockTests.red + "\nMetalView(\"solid\", \"red\").frame(width: 10, height: 10)")
        let shaders = LoomShaderCode.shaders(in: doc.meta)
        XCTAssertEqual(shaders.count, 1)
        XCTAssertEqual(shaders[0].name, "solid")
        XCTAssertEqual(shaders[0].kind, "fill")
        XCTAssertEqual(shaders[0].argCount, 1)
        XCTAssertEqual(shaders[0].colorArgs, [0])
        XCTAssertEqual(shaders[0].line, 2)
        let decoded = try Document(data: doc.encoded())
        XCTAssertEqual(LoomShaderCode.shaders(in: decoded.meta), shaders)
    }

    func testCallSitesAreChecked() {
        let block = ShaderBlockTests.red + "\n"
        XCTAssertNotNil(compileError(block + "Text(\"a\").shader(\"solid\")")?.range(of: "MetalView"))
        XCTAssertNotNil(compileError(block + "MetalView(\"solid\", \"red\", 2)")?.range(of: "reads 1 argument but gets 2"))
        XCTAssertNotNil(compileError(block + "MetalView(\"solid\", 3)")?.range(of: "is a colour"))
        let effect = "shader dim \"\"\"\nLOOM_COLOR_EFFECT(dim) { return color * half(loom_arg(u, 0, 0.5)); }\n\"\"\"\n"
        XCTAssertNil(compileError(effect + "Text(\"a\").colorEffect(\"dim\", 0.3)"))
        XCTAssertNotNil(compileError(effect + "Text(\"a\").layerEffect(\"dim\")")?.range(of: "needs a layer shader"))
        XCTAssertNotNil(compileError(effect + "Text(\"a\").colorEffect(\"dim\", \"red\")")?.range(of: "is a number"))
        XCTAssertNotNil(compileError("shader x \"\"\"\nLOOM_FILL(y) { return half4(1); }\n\"\"\"\nText(\"a\")")?.range(of: "must define"))
    }

    func testUntrustedDocumentsGetOnlyTheBuiltIns() {
        XCTAssertNotNil(compileError(ShaderBlockTests.metalRed + "\nText(\"a\")", trust: .untrusted)?.range(of: "needs app trust"))
        XCTAssertNotNil(compileError(ShaderBlockTests.metalRed + "\nText(\"a\")", trust: .user)?.range(of: "needs app trust"))
        XCTAssertNil(compileError(ShaderBlockTests.red + "\nMetalView(\"solid\", \"red\")", trust: .untrusted))
        XCTAssertNotNil(compileError("Text(\"a\").shader(\"mine\")", trust: .untrusted)?.range(of: "built-in"))
        XCTAssertNil(compileError("Text(\"a\").colorEffect(\"glow\", \"red\")", trust: .untrusted))
    }

    func testHeaderMatchesTheMetalFile() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../Sources/LoomUI/Shaders/LoomShaderHeader.metal")
        XCTAssertEqual(LoomShaderCode.header.trimmingCharacters(in: .whitespacesAndNewlines), try String(contentsOf: url, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines))
    }

    func testMetalErrorsPointAtTheLoomLine() throws {
        try XCTSkipUnless(LoomShaders.isAvailable, "no Metal device")
        let source = "state a = 1\n\nshader bad \"\"\"\nLOOM_FILL(bad) {\n    return half4(undefinedThing);\n}\n\"\"\"\nMetalView(\"bad\")"
        let doc = try LoomCompiler.compile(source)
        let e = try XCTUnwrap(LoomShaders.compileError(doc))
        XCTAssertEqual(e.line, 5)
        XCTAssertTrue(e.message.contains("undefinedThing"), e.message)
        XCTAssertThrowsError(try LoomCompilation.inProcess(source, prelude: nil, libraries: nil, trust: .app)) { error in
            XCTAssertEqual((error as? LoomCompilation.Failure)?.line, 5)
        }
        XCTAssertEqual(LoomShaderCode.firstError("screen.loom:12:7: error: oops\nmore", file: "screen.loom")?.line, 12)
    }

    func testEmbeddedLibraryLoadsWithoutCompiling() throws {
        try XCTSkipUnless(LoomShaders.isAvailable, "no Metal device")
        var doc = try LoomCompiler.compile(ShaderBlockTests.red.replacingOccurrences(of: "solid", with: "solidEmbedded") + "\nMetalView(\"solidEmbedded\", \"red\")")
        try LoomShaderBuild.embedLibrary(&doc, file: "embedded.loom")
        XCTAssertNotNil(doc.meta["shaderLibrary"])
        let decoded = try Document(data: doc.encoded())
        var called = false
        let key = try XCTUnwrap(LoomShaders.library(for: decoded.meta, shaders: LoomShaderCode.shaders(in: decoded.meta)) { called = true })
        XCTAssertNotNil(LoomShaders.shared.pipeline("solidEmbedded", library: key))
        XCTAssertFalse(called)
        let image = try XCTUnwrap(LoomShaders.renderImage("solidEmbedded", content: nil, size: CGSize(width: 4, height: 4), scale: 1, args: [.string("#ff0000")], library: key))
        let ctx = CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 16, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: 4, height: 4))
        let p = ctx.data!.assumingMemoryBound(to: UInt8.self)
        XCTAssertEqual(p[0], 255)
        XCTAssertEqual(p[1], 0)
        XCTAssertEqual(p[3], 255)
    }

    func view(_ source: String, trust: LoomTrust) throws -> (LoomView, NSWindow) {
        let doc = try Document(data: LoomCompiler.compile(source).encoded())
        let view = LoomView(document: doc, theme: .light, frame: NSRect(x: 0, y: 0, width: 100, height: 100))
        view.trust = trust
        let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        view.updateNow()
        return (view, window)
    }

    func shaded(_ view: LoomView, _ id: String) -> LoomShaderState? {
        (view.element(id: id)?.renderObject as? LoomLayer)?.shader
    }

    func wait(_ condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(10)
        while !condition() && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
    }

    func testDocumentsBelowAppTrustRunOnlyTheirLoomShaders() throws {
        try XCTSkipUnless(LoomShaders.isAvailable, "no Metal device")
        let portable = ShaderBlockTests.red.replacingOccurrences(of: "solid", with: "solidPortable") + "\nVStack { MetalView(\"solidPortable\", \"red\").frame(width: 20, height: 20).id(\"m\") }"
        let metal = ShaderBlockTests.metalRed.replacingOccurrences(of: "solid", with: "solidAtLoad") + "\nVStack { MetalView(\"solidAtLoad\", \"red\").frame(width: 20, height: 20).id(\"m\") }"
        for trust in [LoomTrust.user, .untrusted] {
            let (shown, w1) = try view(portable, trust: trust)
            wait { shaded(shown, "m") != nil }
            XCTAssertEqual(shaded(shown, "m")?.budget, 0.002)
            let (plain, w2) = try view(metal, trust: trust)
            RunLoop.main.run(until: Date().addingTimeInterval(0.2))
            XCTAssertNil(shaded(plain, "m"))
            w1.close(); w2.close()
        }
        var doc = try LoomCompiler.compile(portable)
        try LoomShaderBuild.embedLibrary(&doc, file: "portable.loom")
        var info = try XCTUnwrap(LoomShaderCode.shaders(in: doc.meta).first)
        info.source = "LOOM_FILL(solidPortable) { return half4(0, 1, 0, 1); }"
        XCTAssertEqual(LoomShaderCode.portable(info)?.source, LoomShaderCode.shaders(in: doc.meta).first?.source)
        info.name = "solidPortable) { } fragment half4 x("
        XCTAssertNil(LoomShaderCode.portable(info))
    }

    func testRaisingTrustAfterTheFirstRenderLoadsTheBlocks() throws {
        try XCTSkipUnless(LoomShaders.isAvailable, "no Metal device")
        let source = "shader stripesLate \"\"\"\nLOOM_COLOR_EFFECT(stripesLate) {\n    float band = metal::step(0.5, fract((position.x + position.y) / loom_arg(u, 0, 12.0)));\n    return mix(color, color * 0.6h, half(band));\n}\n\"\"\"\nVStack { Text(\"a\").padding(10).background(\"accent\").colorEffect(\"stripesLate\", 10).id(\"s\") }"
        let (v, w) = try view(source, trust: .untrusted)
        XCTAssertNil(shaded(v, "s"))
        v.trust = .app
        wait { shaded(v, "s") != nil }
        XCTAssertNotNil(shaded(v, "s"))
        w.close()
    }

    func testUntrustedViewsUseOnlyCuratedShadersWithBoundedArguments() throws {
        try XCTSkipUnless(LoomShaders.isAvailable, "no Metal device")
        let (v, w) = try view("VStack { Text(\"a\").layerEffect(\"pixellate\", 500).id(\"p\"); Text(\"b\").shader(\"identity\").id(\"i\") }", trust: .untrusted)
        let p = try XCTUnwrap(shaded(v, "p"))
        XCTAssertEqual(p.args[0], LoomShaderCode.maxUntrustedArgument)
        XCTAssertEqual(p.budget, 0.002)
        v.trust = .app
        v.updateNow()
        XCTAssertEqual(shaded(v, "p")?.args[0], 500)
        w.close()
    }

    func testWatchdogTurnsAnOverBudgetShaderOff() throws {
        try XCTSkipUnless(LoomShaders.isAvailable, "no Metal device")
        let (v, w) = try view("VStack { Text(\"a\").colorEffect(\"noise\", 0.1).id(\"n\") }", trust: .untrusted)
        let s = try XCTUnwrap(shaded(v, "n"))
        s.recordGPUTime(0.01)
        s.recordGPUTime(0.001)
        s.recordGPUTime(0.01)
        s.recordGPUTime(0.01)
        XCTAssertNotNil(shaded(v, "n"))
        s.recordGPUTime(0.01)
        XCTAssertNil(shaded(v, "n"))
        v.runtime.set("x", .int(1))
        v.updateNow()
        XCTAssertNil(shaded(v, "n"))
        LoomShaders.shared.tripped.removeAll()
        w.close()
    }

    func testFormatterKeepsShaderSourceVerbatim() throws {
        let source = "VStack {\nText(\"a\")\n}\nshader dim \"\"\"\nLOOM_COLOR_EFFECT(dim) {\n        return color;\n}\n\"\"\"\n"
        let formatted = LoomFormatter.format(source)
        XCTAssertTrue(formatted.contains("    Text(\"a\")"))
        XCTAssertTrue(formatted.contains("\n        return color;\n"))
        XCTAssertEqual(LoomShaderCode.shaders(in: try LoomCompiler.compile(formatted).meta).first?.source, LoomShaderCode.shaders(in: try LoomCompiler.compile(source).meta).first?.source)
    }

    func testShadersTopicIsServed() {
        XCTAssertNotNil(LoomDocs.text("shaders")?.range(of: "LOOM_COLOR_EFFECT"))
    }
}
