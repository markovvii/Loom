import XCTest
@testable import LoomCompiler
@testable import LoomCore

final class LocalPatchMemoTests: XCTestCase {
    func testRepeatedSignaturesWithNestedBindingsAndWholeRows() throws {
        let body = """
        for row in rows key row.id {
            VStack {
                let detail = ["label": row.title + suffix, "amount": row.progress * 2]
                Text(detail.label).id("title-" + row.id)
                Text(str(detail.amount)).id("amount-" + row.id)
                Text(str(row)).id("whole-" + row.id)
                Text(join(map(range(2), i => str(row.progress + i)), ",")).id("nested-" + row.id)
                for tag in row.tags {
                    Text(row.title + ":" + tag)
                }
                if row.playing { Text("playing").id("playing-" + row.id) }
            }
        }
        """
        for lazy in [false, true] {
            let wrapper = lazy ? "ScrollView { List { \(body) } }" : "VStack { \(body) }"
            let document = try LoomCompiler.compile("""
            state rows = []
            state suffix = "!"
            \(wrapper)
            """)
            for trust in [LoomTrust.app, LoomTrust.untrusted] {
                func row(_ id: String, _ title: String, _ progress: Int, _ playing: Bool) -> Value {
                    .record(["id": .string(id), "title": .string(title), "progress": .int(progress),
                             "playing": .bool(playing), "tags": .list([.string("one"), .string("two")])])
                }
                let session = LoomLayoutSession(document: document, state: ["rows": .list([row("a", "Alpha", 0, false), row("b", "Beta", 0, false)])], measurer: FixedMeasurer(), trust: trust, visibleRowsOnly: true)
                let runtime = session.runtime
                func layout() { _ = session.layout(in: CGSize(width: 500, height: 1000)) }
                func text(_ id: String) -> String? {
                    var result: String?
                    runtime.root.forEachDescendant { if $0.style.id == id { result = $0.style.text } }
                    return result
                }
                func check(_ id: String, _ title: String, _ progress: Int, _ playing: Bool, _ suffix: String = "!") {
                    XCTAssertEqual(text("title-" + id), title + suffix)
                    XCTAssertEqual(text("amount-" + id), String(progress * 2))
                    XCTAssertEqual(text("nested-" + id), "\(progress),\(progress + 1)")
                    XCTAssertEqual(text("playing-" + id) != nil, playing)
                    XCTAssertTrue(text("whole-" + id)?.contains(title) == true)
                }
                func apply(_ ops: [LoomListOp]) { XCTAssertTrue(runtime.applyListOps("rows", ops)); layout() }
                layout(); check("a", "Alpha", 0, false); check("b", "Beta", 0, false)
                apply([.patch(key: .string("a"), fields: ["progress": .int(3)], at: 0), .patch(key: .string("b"), fields: ["progress": .int(8)], at: 1)])
                check("a", "Alpha", 3, false); check("b", "Beta", 8, false)
                apply([.patch(key: .string("a"), fields: ["title": .string("New A")], at: 0), .patch(key: .string("b"), fields: ["playing": .bool(true)], at: 1)])
                check("a", "New A", 3, false); check("b", "Beta", 8, true)
                apply([.patch(key: .string("a"), fields: ["progress": .int(5), "playing": .bool(true)], at: 0), .patch(key: .string("b"), fields: ["title": .string("New B"), "progress": .int(9)], at: 1)])
                check("a", "New A", 5, true); check("b", "New B", 9, true)
                runtime.set("suffix", .string("?")); layout(); check("a", "New A", 5, true, "?"); check("b", "New B", 9, true, "?")
                apply([.update(key: .string("a"), record: row("a", "Full", 10, false), at: 0)])
                check("a", "Full", 10, false, "?"); check("b", "New B", 9, true, "?")
            }
        }
    }
}
