@testable import LoomDesktop
import LoomCompiler
import LoomCore
import XCTest

final class PortableFillTests: XCTestCase {
    private static let halves = """
    shader halves \"\"\"
    LOOM_FILL(halves) {
        return position.x < u.size.x * 0.5 ? half4(1, 0, 0, 1) : loom_color(u.args[0]);
    }
    \"\"\"
    MetalView("halves", "#0000FF80").frame(width: 100, height: 60).id("fill")
    """

    private func stage(_ trust: LoomTrust) throws -> (Painter, Element, LoomLayoutSession) {
        let images = try Images(icons: nil, media: nil), type = Typesetter(palette: try Palette(file: nil, name: "Day"), images: images)
        let session = LoomLayoutSession(document: try LoomCompiler.compile(Self.halves, trust: trust), measurer: type)
        let painter = Painter(type: type, images: images, document: session.runtime.document)
        let size = CGSize(width: 200, height: 200)
        XCTAssertNil(painter.paint(session.layout(in: size), size: size, background: .clear))
        var element: Element?
        let root = try XCTUnwrap(session.runtime.root)
        if root.style.id == "fill" { element = root }
        root.forEachDescendant { if $0.style.id == "fill" { element = $0 } }
        return (painter, try XCTUnwrap(element), session)
    }

    func testLoomShaderFillsAreDrawnOnTheCPUAtEveryTrust() throws {
        for trust in [LoomTrust.untrusted, .user, .app] {
            let (painter, fill, _) = try stage(trust)
            XCTAssertTrue(painter.portableFills.draws("halves"))
            let arguments = ShaderArguments([.string("#0000FF80")], painter.palette)
            let picture = try XCTUnwrap(painter.portableFills.picture("halves", for: fill, size: CGSize(width: 100, height: 60), magnitude: 2, arguments: arguments, time: 0, moving: false, turn: 1))
            XCTAssertEqual(picture.width, 200)
            XCTAssertEqual(picture.bgra.count, 200 * 120 * 4)
            XCTAssertEqual(Array(picture.bgra[0..<4]), [0, 0, 255, 255])
            let right = (10 * 200 + 190) * 4
            XCTAssertEqual(Array(picture.bgra[right..<right + 4]), [128, 0, 0, 128])
        }
    }

    func testLargeAndMovingFillsAreDrawnAtABoundedSize() throws {
        let (painter, element, _) = try stage(.app)
        let fills = painter.portableFills
        let arguments = ShaderArguments([], try Palette(file: nil, name: "Day"))
        let still = try XCTUnwrap(fills.picture("halves", for: element, size: CGSize(width: 2000, height: 1000), magnitude: 2, arguments: arguments, time: 0, moving: false, turn: 0))
        XCTAssertEqual(still.width, Int(PortableFills.stillSide))
        let moving = try XCTUnwrap(fills.picture("halves", for: element, size: CGSize(width: 2000, height: 1000), magnitude: 2, arguments: arguments, time: 1, moving: true, turn: 0))
        XCTAssertEqual(moving.width, Int(PortableFills.movingSide))
        XCTAssertNil(fills.picture("missing", for: element, size: CGSize(width: 10, height: 10), magnitude: 1, arguments: arguments, time: 0, moving: false, turn: 0))
    }

    func testCustomMetalOutsideTheSubsetIsNotAPortableFill() throws {
        let source = """
        shader raw \"\"\"
        LOOM_FILL(raw) { thread half4 *p = nullptr; return half4(1); }
        \"\"\"
        MetalView("raw").frame(width: 10, height: 10)
        """
        XCTAssertFalse(PortableFills(try LoomCompiler.compile(source)).draws("raw"))
    }
}
