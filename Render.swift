
import Dispatch

extension ListTableTests {
    private func pulseReport(_ mode: String, _ count: Int, _ times: [UInt64]) {
        let sorted = times.sorted()
        let n = sorted.count
        let median = (sorted[(n - 1) / 2] + sorted[n / 2]) / 2
        let p95 = sorted[(95 * n - 1) / 100]
        print("PULSE mode=\(mode) rows=\(count) n=\(n) total_us=\(times.reduce(0, +) / 1000) median_ns=\(median) p95_ns=\(p95)")
    }

    @inline(never)
    private func pulsePublish(_ page: LoomRuntime, _ ops: [LoomListOp], _ count: Int, _ rows: inout [Value]) -> UInt64 {
        let start = DispatchTime.now().uptimeNanoseconds
        rows = []
        let result = page.publishList("rows", updates: ops, count: count) { [] }
        rows = result.rows
        let elapsed = DispatchTime.now().uptimeNanoseconds - start
        XCTAssertTrue(result.incremental)
        return elapsed
    }

    func testHistoryPublicationPulse() throws {
        let document = try LoomCompiler.compile("state rows = []\nList { for row in rows key row.k { Text(str(row.r)) } }")
        for count in [300, 3000] {
            for mode in ["one", "four", "reset", "edge"] {
                var expected = (1...count).map { LoomTableRow.row(height: 40, key: $0, revision: 0) }
                let runtime = LoomRuntime(document: document, initialState: ["rows": .list(expected)], trust: .app)
                XCTAssertNotNil(runtime.pageSession)
                _ = runtime.flush()
                var rows = try XCTUnwrap(runtime.value(of: "rows")?.asList)
                var samples: [UInt64] = []
                var flush: [UInt64] = []
                var afterReset: [UInt64] = []
                for step in -7...100 {
                    let reset = mode == "reset" && step > 0 && step.isMultiple(of: 12)
                    if reset {
                        if step.isMultiple(of: 24) {
                            runtime.set("rows", .list([]))
                            _ = runtime.flush()
                            XCTAssertEqual(runtime.listCount(of: "rows"), 0)
                        }
                        expected.swapAt(0, 1)
                        expected[2] = LoomTableRow.row(height: 55, key: 3, revision: step)
                        runtime.set("rows", .list(expected))
                        _ = runtime.flush()
                    }
                    var ops: [LoomListOp] = []
                    if mode == "edge" {
                        if step.isMultiple(of: 2) {
                            expected.removeLast()
                            ops.append(.remove(key: .int(count + 1), at: count))
                        } else {
                            let row = LoomTableRow.row(height: 40, key: count + 1, revision: step + 8)
                            expected.append(row)
                            ops.append(.insert(at: count, record: row))
                        }
                    } else {
                        let indices = mode == "four" ? [0, count / 3, 2 * count / 3, count - 1] : [count - 1]
                        for index in indices {
                            let row = LoomTableRow.row(height: 40, key: index + 1, revision: step + 8)
                            expected[index] = row
                            ops.append(.update(key: .int(index + 1), record: row, at: index))
                        }
                    }
                    let ns = pulsePublish(runtime, ops, expected.count, &rows)
                    let begin = DispatchTime.now().uptimeNanoseconds
                    _ = runtime.flush()
                    let elapsed = DispatchTime.now().uptimeNanoseconds - begin
                    guard rows == expected else { return XCTFail("\(mode) \(count) at step \(step)") }
                    if reset || step == 100 {
                        XCTAssertTrue(runtime.value(of: "rows")?.asList == expected)
                    }
                    if step > 0 {
                        samples.append(ns)
                        flush.append(elapsed)
                    }
                    if reset { afterReset.append(ns) }
                }
                pulseReport(mode, count, samples)
                pulseReport("flush_" + mode, count, flush)
                if !afterReset.isEmpty { pulseReport("after_reset", count, afterReset) }
            }
            pulseControls(count)
        }
    }

    private func pulseControls(_ count: Int) {
        let keys = Array(1...count)
        let rows = keys.map { LoomTableRow.row(height: 40, key: $0, revision: 0) }
        let inserted = LoomTableRow.row(height: 40, key: count + 1, revision: 0)
        let changed = LoomTableRow.row(height: 40, key: 2, revision: 1)
        let plan = LoomListMerge.Result(removed: [0], inserted: [(count - 1, inserted, nil)], updated: [(0, changed, 1)])
        let expected: [LoomListOp] = [.remove(key: .int(1), at: 0), .insert(at: count - 1, record: inserted),
                                      .patch(key: .int(2), fields: ["r": .int(1)], at: 0)]
        var merge: [UInt64] = []
        var index: [UInt64] = []
        for step in -7...100 {
            let start = DispatchTime.now().uptimeNanoseconds
            let ops = LoomListMerge.ops(from: plan, left: rows, key: { .int(LoomTableRow.identity($0)!.key) }, record: { $0 })
            let middle = DispatchTime.now().uptimeNanoseconds
            var positions = LoomReversedListIndex(keys)
            let removed = positions.applyRemove(at: 0, removed: keys.prefix(1), tail: keys.dropFirst(), total: count - 1)
            let added = positions.applyInsert(at: count - 1, inserted: [count + 1], tail: [], total: count)
            let end = DispatchTime.now().uptimeNanoseconds
            XCTAssertEqual(ops, expected)
            XCTAssertTrue(removed && added && positions[1] == nil && positions[2] == count - 1 && positions[count + 1] == 0)
            if step > 0 {
                merge.append(middle - start)
                index.append(end - middle)
            }
        }
        pulseReport("merge", count, merge)
        pulseReport("index", count, index)
    }
}
