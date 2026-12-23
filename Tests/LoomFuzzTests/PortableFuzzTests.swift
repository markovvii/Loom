import Foundation
import LoomCompiler
import LoomCore
@testable import LoomFuzz
import XCTest

final class PortableFuzzTests: XCTestCase {
    private func makeDirectory(_ prefix: String = "loom-fuzz-test") throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    func testTargetListParsingAndValidation() {
        XCTAssertNil(LoomFuzz.Target.list(""))
        XCTAssertNil(LoomFuzz.Target.list("typo"))
        XCTAssertNil(LoomFuzz.Target.list("json,typo"))
        XCTAssertEqual(LoomFuzz.Target.list("json,regex,gltf"), [.json, .regex, .gltf])
        XCTAssertEqual(LoomFuzz.Target.allCases.count, 11)
    }

    func testAllTenTargetsProduceDeterministicInputsAndExecuteCleanly() {
        let counts: [(LoomFuzz.Target, Int)] = [
            (.decoder, 40),
            (.compiler, 40),
            (.vm, 60),
            (.runtime, 20),
            (.json, 40),
            (.regex, 40),
            (.date, 40),
            (.modelPayload, 40),
            (.audioPayload, 40),
            (.gltf, 20),
            (.shader, 400),
        ]
        for (target, count) in counts {
            XCTAssertEqual(LoomFuzz.input(target, seed: 7, iteration: 3), LoomFuzz.input(target, seed: 7, iteration: 3), target.rawValue)
            let completionSession = target == .compiler ? LoomCompletionSession() : nil
            defer { withExtendedLifetime(completionSession) {} }
            for i in 0..<count {
                LoomFuzz.run(target, seed: 0x10AD, iteration: i)
            }
        }
    }

    func testHistoricalRegressionCasesStayFastAndClean() {
        let cases: [(LoomFuzz.Target, UInt64, Int)] = [
            (.vm, 1, 16720),
            (.vm, 1, 17233),
            (.vm, 4269, 496),
            (.vm, 99, 47794),
            (.runtime, 2, 75),
            (.runtime, 2, 437),
            (.runtime, 2, 978),
            (.runtime, 7, 989),
        ]
        for (target, seed, iteration) in cases {
            let start = Date()
            LoomFuzz.run(target, seed: seed, iteration: iteration)
            XCTAssertLessThan(Date().timeIntervalSince(start), 30, "\(target.rawValue) \(seed) \(iteration)")
        }
    }

    func testDriverStopsWhenChildCannotStart() throws {
        let folder = try makeDirectory("loom-fuzz-missing")
        let executable = folder.appendingPathComponent("missing-executable")
        var lines: [String] = []
        let failures = LoomFuzzDriver.run(executable: executable, targets: [.json, .date], seconds: 2, seed: 7, out: folder, log: { lines.append($0) })
        XCTAssertEqual(failures.map(\.kind), ["spawn"])
        XCTAssertEqual(failures.map(\.target), [.json])
        XCTAssertTrue(failures.compactMap(\.input).isEmpty)
        XCTAssertEqual(lines, ["SPAWN json: could not start \(executable.path)"])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [])
    }

    func testDriverDetectsChildCrashAndSavesReproducer() throws {
        let folder = try makeDirectory("loom-fuzz-crash")
        let out = folder.appendingPathComponent("out")
        #if os(Windows)
        let executable = URL(fileURLWithPath: ProcessInfo.processInfo.environment["ComSpec"] ?? #"C:\Windows\System32\cmd.exe"#)
        let outcome = LoomFuzzDriver.spawn(executable, arguments: ["/c", "echo 0&echo done&exit /b 3"], caseTimeout: 5, until: Date().addingTimeInterval(5))
        XCTAssertEqual(outcome.last, 0)
        XCTAssertTrue(outcome.finished)
        XCTAssertEqual(outcome.failure, "crash")
        let saved = LoomFuzzDriver.save(.json, seed: 7, iteration: 0, kind: "crash", out: out)
        XCTAssertNil(saved)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let written = try XCTUnwrap(LoomFuzzDriver.save(.json, seed: 7, iteration: 0, kind: "crash", out: out))
        XCTAssertEqual(try Data(contentsOf: written), LoomFuzz.input(.json, seed: 7, iteration: 0))
        #else
        let executable = folder.appendingPathComponent("child")
        try "#!/bin/sh\necho \"$4\"\necho done\nexit 3\n".write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        let failures = LoomFuzzDriver.run(executable: executable, targets: [.json], seconds: 0.5, seed: 7, out: out, log: { _ in })
        XCTAssertEqual(failures.first?.kind, "crash")
        XCTAssertEqual(failures.first?.iteration, 0)
        let inputURL = try XCTUnwrap(failures.first?.input)
        XCTAssertEqual(try Data(contentsOf: inputURL), LoomFuzz.input(.json, seed: 7, iteration: 0))
        #endif
    }

    func testDriverDetectsChildHang() throws {
        #if os(Windows)
        let executable = URL(fileURLWithPath: #"C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe"#)
        let outcome = LoomFuzzDriver.spawn(executable, arguments: ["-NoProfile", "-Command", "Start-Sleep -Seconds 5"], caseTimeout: 0.25, until: Date().addingTimeInterval(5))
        XCTAssertEqual(outcome.failure, "hang")
        #else
        let folder = try makeDirectory("loom-fuzz-hang")
        let executable = folder.appendingPathComponent("hang")
        try "#!/bin/sh\nsleep 5\n".write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        let outcome = LoomFuzzDriver.spawn(executable, arguments: ["fuzz-run", "json", "7", "0", "10"], caseTimeout: 0.25, until: Date().addingTimeInterval(5))
        XCTAssertEqual(outcome.failure, "hang")
        #endif
    }

    func testFuzzCommandRejectsInvalidTargetsAndInvalidChildArguments() throws {
        let folder = try makeDirectory("loom-fuzz-cmd")
        let badTargets = LoomFuzzCommand.runFuzz(
            args: ["loomc", "fuzz", "--targets", "nope"],
            executable: folder.appendingPathComponent("missing"),
            repositoryRoot: nil,
            screens: { _ in [:] },
            log: { _ in }
        )
        XCTAssertEqual(badTargets.exitCode, 2)
        XCTAssertTrue(badTargets.stderr.contains("--targets takes a comma-separated list"))

        let badSeed = LoomFuzzCommand.runFuzz(
            args: ["loomc", "fuzz", "--seed", "abc"],
            executable: folder.appendingPathComponent("missing"),
            repositoryRoot: nil,
            screens: { _ in [:] },
            log: { _ in }
        )
        XCTAssertEqual(badSeed.exitCode, 2)
        XCTAssertTrue(badSeed.stderr.contains("--seed takes an unsigned integer"))

        for value in ["0", "-1", "nan", "inf", "abc"] {
            let badSeconds = LoomFuzzCommand.runFuzz(
                args: ["loomc", "fuzz", "--seconds", value],
                executable: folder.appendingPathComponent("missing"),
                repositoryRoot: nil,
                screens: { _ in [:] },
                log: { _ in }
            )
            XCTAssertEqual(badSeconds.exitCode, 2, value)
            XCTAssertTrue(badSeconds.stderr.contains("--seconds takes a positive finite number"), value)
        }

        XCTAssertEqual(
            LoomFuzzCommand.runFuzzChild(args: ["loomc", "fuzz-run"], repositoryRoot: nil, fuzzCorpusDirectory: nil, screens: { _ in [:] }),
            2
        )
        XCTAssertEqual(
            LoomFuzzCommand.runFuzzChild(args: ["loomc", "fuzz-run", "bogus", "1", "0", "5"], repositoryRoot: nil, fuzzCorpusDirectory: nil, screens: { _ in [:] }),
            2
        )
    }
}
