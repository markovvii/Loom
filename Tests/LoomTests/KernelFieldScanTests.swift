import XCTest
@testable import LoomCompiler
@testable import LoomCore

final class KernelFieldScanTests: XCTestCase {
    private static let operations: [EachOp] = [.find, .findIndex, .any, .all, .count, .filter]
    private static let long = String(repeating: "peer", count: 20)
    private static let samples: [Value] = [
        .int(1), .double(1), .int(0), .double(-0.0), .int(.max), .double(9.3e18), .double(.nan), .double(2.5), .bool(true), .bool(false), .null,
        .string("caf\u{E9}"), .string("cafe\u{301}"), .string("1"), .string(""), .string(long), .string(long + "x"),
        .list([.int(1)]), .list([.double(1)]), .record(["kind": .string("a"), "n": .int(1)]), .record(["kind": .string("b")]),
    ]

    private func scans(_ kernel: Kernel) -> Int {
        kernel.code.filter { $0.op == .scanFieldV || $0.op == .scanFieldS }.count
    }

    private func same(_ a: Value?, _ b: Value?) -> Bool {
        switch (a, b) {
        case (nil, nil): return true
        case let (a?, b?): return KConstant.identical(a, b)
        default: return false
        }
    }

    private func check(_ slots: [Value], _ locals: [Value], _ fused: Kernel, _ general: Kernel, _ program: [Expr], _ message: @autoclosure () -> String,
                       file: StaticString = #filePath, line: UInt = #line) {
        var steps = 0, expectedSteps = 0
        let got = fused.run(slots, ValueBuffer(locals), nil, program, &steps)
        let expected = general.run(slots, ValueBuffer(locals), nil, program, &expectedSteps)
        XCTAssertTrue(same(got, expected), message(), file: file, line: line)
        XCTAssertEqual(steps, expectedSteps, message(), file: file, line: line)
        guard let got else { return }
        XCTAssertTrue(same(got, VM.eval(program[0], slots: slots, locals: locals, env: nil, program: program)), message(), file: file, line: line)
        var limit = VM.stepLimit - steps
        XCTAssertTrue(same(fused.run(slots, ValueBuffer(locals), nil, program, &limit), got), message(), file: file, line: line)
        XCTAssertEqual(limit, VM.stepLimit, message(), file: file, line: line)
        limit = VM.stepLimit - steps + 1
        XCTAssertNil(fused.run(slots, ValueBuffer(locals), nil, program, &limit), message(), file: file, line: line)
    }

    private func pair(_ op: EachOp, _ base: UInt8, _ field: [Instr], _ key: [Instr], _ comparison: BinaryOp, speculate: Bool) throws -> (Kernel, Kernel, [Expr]) {
        let source = Expr(code: [.slot(0), .each(op, 1, base)])
        let program = [source, Expr(code: field + key + [.binary(comparison)])]
        let swapped = [source, Expr(code: key + field + [.binary(comparison)])]
        let fused = try XCTUnwrap(Kernel.build(0, program, speculate: speculate))
        let general = try XCTUnwrap(Kernel.build(0, swapped, speculate: speculate))
        XCTAssertEqual(scans(fused), 1)
        XCTAssertFalse(fused.code.contains { $0.op == .loopTest })
        XCTAssertEqual(scans(general), 0)
        return (fused, general, program)
    }

    func testFieldScansMatchTheGeneralKernel() throws {
        let id = LoomFieldSite.make("id")
        let oneShape = Value.list(KernelFieldScanTests.samples.map { .record(["id": $0]) })
        let otherRows = Value.list(KernelFieldScanTests.samples.enumerated().map { i, value in
            i % 2 == 0 ? .record(["id": value, "at": .int(i)]) : .record(["extra": .bool(true), "id": value, "at": .int(i)])
        } + [.record(["at": .int(-1)]), .null, .int(4), .string("text"), .list([.int(1)])])
        for op in KernelFieldScanTests.operations {
            for comparison in [BinaryOp.eq, .ne] {
                for speculate in [true, false] {
                    for field in [[Instr.local(1), .field(id)], [.localField(1, id)]] {
                        let bySlot = try pair(op, 1, field, [.slot(1)], comparison, speculate: speculate)
                        let bySlotField = try pair(op, 1, field, [.slot(2), .field(id)], comparison, speculate: speculate)
                        let byLocal = try pair(op, 1, field, [.local(0)], comparison, speculate: speculate)
                        let byLocalField = try pair(op, 1, field, [.localField(0, id)], comparison, speculate: speculate)
                        for key in KernelFieldScanTests.samples {
                            let byConstant = key.isCollection ? nil : try pair(op, 1, field, [.push(key)], comparison, speculate: speculate)
                            for rows in [oneShape, otherRows] {
                                let label = "\(op) \(comparison) \(key) speculate \(speculate)"
                                let slots = [rows, key, .record(["id": key])]
                                check(slots, [.null], bySlot.0, bySlot.1, bySlot.2, label)
                                check(slots, [.null], bySlotField.0, bySlotField.1, bySlotField.2, label)
                                check(slots, [key], byLocal.0, byLocal.1, byLocal.2, label)
                                check(slots, [.record(["id": key])], byLocalField.0, byLocalField.1, byLocalField.2, label)
                                guard let byConstant else { continue }
                                check(slots, [.null], byConstant.0, byConstant.1, byConstant.2, label)
                            }
                        }
                    }
                }
            }
        }
    }

    func testFieldScanChargesOnlyTheRowsBeforeTheHit() throws {
        let rows = Value.list((0..<10).map { .record(["id": .int($0)]) })
        for (op, comparison) in [(EachOp.find, BinaryOp.eq), (.findIndex, .eq), (.any, .eq), (.all, .ne)] {
            let (fused, general, program) = try pair(op, 0, [.localField(0, LoomFieldSite.make("id"))], [.slot(1)], comparison, speculate: true)
            for (key, passed) in [(0, 0), (9, 9), (10, 10)] {
                check([rows, .int(key)], [], fused, general, program, "\(op) \(key)")
                var steps = 0
                XCTAssertNotNil(fused.run([rows, .int(key)], ValueBuffer([]), nil, program, &steps))
                XCTAssertEqual(steps, fused.baseCost + 5 * passed)
            }
        }
    }

    func testFieldScanStopsAtTheWorkLimit() {
        let rows = (0..<10).map { Value.record(["id": .int($0)]) }
        for op in [EachOp.find, .findIndex, .any, .count, .filter] {
            var cache: UInt64 = 0, steps = VM.stepLimit - 12
            XCTAssertNil(KFieldScan(op: op, negated: false, readsKeyField: false, cache: 0).run(rows, .int(-1), &cache, ["id"], 0, &steps))
            XCTAssertEqual(steps, VM.stepLimit + 3)
        }
    }

    func testFieldScanOfOtherSources() throws {
        let empty: [(EachOp, Value)] = [(.find, .null), (.findIndex, .int(-1)), (.any, .bool(false)), (.all, .bool(true)), (.count, .int(0)), (.filter, .list([]))]
        for (op, expected) in empty {
            let (fused, general, program) = try pair(op, 0, [.localField(0, LoomFieldSite.make("id"))], [.slot(1)], .eq, speculate: true)
            for source in [Value.list([]), .null, .int(3), .string("rows")] {
                var steps = 0
                XCTAssertEqual(fused.run([source, .int(1)], ValueBuffer([]), nil, program, &steps), expected)
                check([source, .int(1)], [], fused, general, program, "\(op) \(source)")
            }
            var steps = 0
            XCTAssertNil(fused.run([.record(["id": .int(1)]), .int(1)], ValueBuffer([]), nil, program, &steps))
            XCTAssertNil(general.run([.record(["id": .int(1)]), .int(1)], ValueBuffer([]), nil, program, &steps))
        }
    }

    func testNestedFieldScansReplaceTheInnerLoop() throws {
        let source = """
        state peers = []
        state chosen = []
        state out = 0
        func has(rows, id) = any(rows, r => r.id == id)
        on fused() {
            out = [filter(peers, (p, i) => findIndex(peers, q => q.id == p.id) == i),
                   filter(peers, p => !any(chosen, c => c.id == p.id)),
                   map(peers, p => find(chosen, c => c.id == p.id)),
                   map(peers, p => count(p.rows, r => r.id != p.id)),
                   map(peers, p => has(chosen, p.id))]
        }
        on general() {
            out = [filter(peers, (p, i) => findIndex(peers, q => p.id == q.id) == i),
                   filter(peers, p => !any(chosen, c => p.id == c.id)),
                   map(peers, p => find(chosen, c => p.id == c.id)),
                   map(peers, p => count(p.rows, r => p.id != r.id)),
                   map(peers, p => any(chosen, r => p.id == r.id))]
        }
        VStack { Text("scan") }
        """
        let document = try LoomCompiler.compile(source)
        let ids: [Value] = [.int(1), .int(2), .int(1), .string("a"), .string("a"), .null, .double(2), .string(KernelFieldScanTests.long)]
        let rows = Value.list(ids.map { .record(["id": $0]) })
        let peers = Value.list(ids.map { .record(["id": $0, "rows": rows]) })
        let slots = [peers, .list([.record(["id": .int(2)]), .record(["name": .int(1)]), .record(["id": .string("a")])]), .int(0)]
        let kernels = document.exprs.indices.compactMap { index in
            Kernel.build(index, document.exprs).flatMap { kernel in kernel.code.contains { $0.op == .mkList } ? (index, kernel) : nil }
        }
        XCTAssertEqual(kernels.count, 2)
        XCTAssertEqual(kernels.map { scans($0.1) }.sorted(), [0, 5])
        XCTAssertEqual(kernels.first { scans($0.1) == 5 }?.1.code.filter { $0.op == .loopTest }.count, 5)
        var results: [Value] = []
        for (index, kernel) in kernels {
            var steps = 0
            let result = try XCTUnwrap(kernel.run(slots, ValueBuffer([]), nil, document.exprs, &steps))
            XCTAssertEqual(result, VM.eval(document.exprs[index], slots: slots, locals: [], env: nil, program: document.exprs))
            results.append(result)
        }
        XCTAssertEqual(results[0], results[1])
        guard case let .list(parts) = results[0], case let .list(distinct) = parts[0] else { return XCTFail("no list") }
        XCTAssertEqual(distinct.map { VM.field($0, "id") }, [.int(1), .int(2), .string("a"), .null, .string(KernelFieldScanTests.long)])
    }

    func testNestedFieldScanKeepsTheWorkOfTheGeneralKernel() throws {
        let id = LoomFieldSite.make("id")
        func program(_ inner: [Instr]) -> [Expr] {
            [Expr(code: [.slot(0), .each(.filter, 1, 0)]), Expr(code: [.slot(0), .each(.findIndex, 2, 2), .local(1), .binary(.eq)]), Expr(code: inner + [.binary(.eq)])]
        }
        let fusedProgram = program([.localField(2, id), .localField(0, id)]), generalProgram = program([.localField(0, id), .localField(2, id)])
        let fused = try XCTUnwrap(Kernel.build(0, fusedProgram)), general = try XCTUnwrap(Kernel.build(0, generalProgram))
        XCTAssertEqual(scans(fused), 1)
        XCTAssertEqual(scans(general), 0)
        XCTAssertEqual(fused.code.filter { $0.op == .loopTest }.count, 1)
        XCTAssertFalse(fused.code.drop { $0.op != .loopTest }.contains { $0.op == .listLoad })
        let rows = Value.list((0..<40).map { .record(["id": $0 % 3 == 0 ? .int($0 % 9) : .string(KernelFieldScanTests.long + "\($0 % 5)")]) })
        check([rows], [], fused, general, fusedProgram, "nested")
    }

    func testOtherBodiesKeepTheLoop() throws {
        let id = LoomFieldSite.make("id")
        let bodies: [[Instr]] = [
            [.localField(0, id), .localField(0, id), .binary(.eq)],
            [.localField(0, id), .local(1), .binary(.eq)],
            [.localField(0, id), .slot(1), .binary(.lt)],
            [.localField(0, id), .push(.list([.int(1)])), .binary(.eq)],
            [.local(0), .slot(1), .binary(.eq)],
        ]
        for body in bodies {
            let kernel = try XCTUnwrap(Kernel.build(0, [Expr(code: [.slot(0), .each(.count, 1, 0)]), Expr(code: body)]))
            XCTAssertEqual(scans(kernel), 0)
        }
        let map = try XCTUnwrap(Kernel.build(0, [Expr(code: [.slot(0), .each(.map, 1, 0)]), Expr(code: [.localField(0, id), .slot(1), .binary(.eq)])]))
        XCTAssertEqual(scans(map), 0)
    }

    func testFieldScanBytecodeIsValidated() {
        func builds(_ op: KOp, _ operation: EachOp, cache: Int32 = 0, list: Int32 = 0, key: Int32 = 0, name: Int32 = 0) -> Bool {
            let scan = KFieldScan(op: operation, negated: false, readsKeyField: false, cache: cache)
            return Kernel(code: [KI(op: op, d: 0, a: list, b: key, c: scan.packed, e: name), KI(op: .ret)], consts: [], names: ["id"], caches: 1, shapes: [], operands: [],
                          callees: [], sInit: [.null], values: 1, lists: 1, result: 0, baseCost: 1, usesEnvironment: false) != nil
        }
        for operation in EachOp.allCases {
            XCTAssertEqual(builds(.scanFieldV, operation), operation == .find || operation == .filter)
            XCTAssertEqual(builds(.scanFieldS, operation), [.findIndex, .any, .all, .count].contains(operation))
        }
        XCTAssertFalse(builds(.scanFieldV, .find, cache: 1))
        XCTAssertFalse(builds(.scanFieldV, .find, list: 1))
        XCTAssertFalse(builds(.scanFieldV, .find, key: 1))
        XCTAssertFalse(builds(.scanFieldV, .find, name: 1))
        XCTAssertNil(KFieldScan(-1))
    }
}
