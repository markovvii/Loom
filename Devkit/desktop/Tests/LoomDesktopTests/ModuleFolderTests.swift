import Foundation
import LoomCore
import XCTest
@testable import LoomDesktop

final class ModuleFolderTests: XCTestCase {
    func testScreensImportFromTheWholeEnclosingLoomFolder() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        func page(in folder: String) throws -> String {
            let pages = root.appendingPathComponent("\(folder)/pages")
            try FileManager.default.createDirectory(at: pages, withIntermediateDirectories: true)
            try #"component Tile(text) { Text(text) }"#
                .write(to: root.appendingPathComponent("\(folder)/parts.loom"), atomically: true, encoding: .utf8)
            let page = pages.appendingPathComponent("home.loom")
            try "import parts from \"../parts.loom\"\nparts.Tile(text: \"Ready\")".write(to: page, atomically: true, encoding: .utf8)
            return page.path
        }

        XCTAssertEqual(try Screen(Options([page(in: "Loom")])).runtime.root.style.text, "Ready")
        XCTAssertThrowsError(try Screen(Options([page(in: "Screens")]))) { error in
            XCTAssertTrue("\(error)".hasSuffix("home.loom:1:8: ../parts.loom: module path leaves the source directory"), "\(error)")
        }
    }

    func testReopeningReusesTheDocumentUntilAnInputChanges() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        for name in ["families", "modules"] {
            try FileManager.default.createDirectory(at: folder.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        let inputs = [
            "home.loom": "import parts from \"./parts.loom\"\nVStack { parts.Tile(); Svg(\"icon.svg\") }",
            "parts.loom": #"component Tile() { Text("Ready") }"#,
            "icon.svg": #"<svg viewBox="0 0 4 4"><path d="M0 0H4V4Z"/></svg>"#,
            "prelude.loom": #"component Header() { Text("Title") }"#,
            "families/bars.loom": #"component Bar() { Text("Bar") }"#,
            "modules/reopen.loom": "",
            "TelegramLibraries.json": "[]",
            "contracts.json": #"{"contracts":{}}"#
        ]
        for (name, text) in inputs { try Data(text.utf8).write(to: folder.appendingPathComponent(name)) }
        let page = folder.appendingPathComponent("home.loom")
        let prelude = folder.appendingPathComponent("prelude.loom")
        let options = try Options([page.path, "--prelude", prelude.path])
        let cache = Screen.Cache()
        func open() throws -> LoomDebugSymbols {
            try XCTUnwrap(Screen(options, cache: cache).document.symbols)
        }

        var previous = try open()

        for (name, text) in inputs {
            XCTAssertTrue(try open() === previous, name)
            try Data((text + "\n").utf8).write(to: folder.appendingPathComponent(name))
            let next = try open()
            XCTAssertFalse(next === previous, name)
            previous = next
        }
        let refreshed = try Prelude.cached(prelude)
        let custom = try Screen.compile(page, prelude: refreshed, registry: .standard, cache: cache)
        XCTAssertFalse(custom.symbols === previous)
        XCTAssertTrue(try Screen.compile(page, prelude: refreshed, registry: .standard, cache: cache).symbols === custom.symbols)
    }
}
