#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif
import Dispatch
import Foundation
import LoomCompiler

public enum LoomFuzzDriver {
    public struct Failure {
        public let target: LoomFuzz.Target
        public let seed: UInt64
        public let iteration: Int
        public let kind: String
        public let input: URL?
    }

    private static func withPool<T>(_ body: () throws -> T) rethrows -> T {
        #if canImport(ObjectiveC)
        return try autoreleasepool(invoking: body)
        #else
        return try body()
        #endif
    }

    private static func stop(_ process: Process) {
        #if os(Windows)
        process.terminate()
        #else
        kill(process.processIdentifier, SIGKILL)
        #endif
    }

    public static func child(target: LoomFuzz.Target, seed: UInt64, start: Int, count: Int) {
        let completionSession = target == .compiler ? LoomCompletionSession() : nil
        defer { withExtendedLifetime(completionSession) {} }
        for i in start..<(start + count) {
            FileHandle.standardOutput.write(Data("\(i)\n".utf8))
            withPool { LoomFuzz.run(target, seed: seed, iteration: i) }
        }
        FileHandle.standardOutput.write(Data("done\n".utf8))
    }

    public static func run(executable: URL, extraArguments: [String] = [], targets: [LoomFuzz.Target], seconds: Double, seed: UInt64, out: URL, caseTimeout: Double = 10, batch: Int = 400, log: (String) -> Void) -> [Failure] {
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        var failures: [Failure] = []
        let share = seconds / Double(max(1, targets.count))
        for target in targets {
            let end = Date().addingTimeInterval(share)
            let effectiveBatch = target == .modelPayload ? max(batch, 5000) : (target == .gltf ? max(batch, 1000) : batch)
            var next = 0
            var cases = 0
            while Date() < end {
                let outcome = spawn(executable, arguments: ["fuzz-run", target.rawValue, String(seed), String(next), String(effectiveBatch)] + extraArguments, caseTimeout: caseTimeout, until: end)
                if outcome.failure == "spawn" {
                    failures.append(Failure(target: target, seed: seed, iteration: next, kind: "spawn", input: nil))
                    log("SPAWN \(target.rawValue): could not start \(executable.path)")
                    return failures
                }
                cases += max(0, outcome.last - next + 1)
                if let kind = outcome.failure {
                    let iteration = max(next, outcome.last)
                    let input = save(target, seed: seed, iteration: iteration, kind: kind, out: out)
                    failures.append(Failure(target: target, seed: seed, iteration: iteration, kind: kind, input: input))
                    log("\(kind.uppercased()) \(target.rawValue) seed \(seed) iteration \(iteration)\(input.map { " -> \($0.path)" } ?? "")")
                    next = iteration + 1
                } else if outcome.finished {
                    next += effectiveBatch
                } else {
                    next = outcome.last + 1
                }
            }
            log("\(target.rawValue): \(cases) cases, \(failures.filter { $0.target == target }.count) failures")
        }
        return failures
    }

    struct Outcome {
        var last: Int
        var finished: Bool
        var failure: String?
    }

    static func spawn(_ executable: URL, arguments: [String], caseTimeout: Double, until end: Date) -> Outcome {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        let start = arguments.count > 3 ? (Int(arguments[3]) ?? 0) : 0
        let lock = NSLock()
        var last = start - 1
        var finished = false
        var progress = Date()
        do { try process.run() } catch { return Outcome(last: start - 1, finished: false, failure: "spawn") }
        let reader = pipe.fileHandleForReading
        let doneReading = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .userInitiated).async {
            defer { doneReading.signal() }
            var buffer = Data()
            func recordLine(_ raw: String) {
                let line = raw.hasSuffix("\r") ? String(raw.dropLast()) : raw
                if line == "done" { finished = true } else if let i = Int(line) { last = i }
            }
            while true {
                let chunk = reader.availableData
                if chunk.isEmpty { break }
                lock.lock()
                buffer.append(chunk)
                while let newline = buffer.firstIndex(of: 10) {
                    let text = String(decoding: buffer[buffer.startIndex..<newline], as: UTF8.self)
                    buffer.removeSubrange(buffer.startIndex...newline)
                    recordLine(text)
                    progress = Date()
                }
                lock.unlock()
            }
            if !buffer.isEmpty {
                lock.lock()
                for part in String(decoding: buffer, as: UTF8.self).split(separator: "\n") {
                    recordLine(String(part))
                }
                lock.unlock()
            }
        }
        var hung = false
        var stopped = false
        while process.isRunning {
            Thread.sleep(forTimeInterval: 0.02)
            lock.lock()
            let quiet = Date().timeIntervalSince(progress)
            lock.unlock()
            if quiet > caseTimeout {
                hung = true
                stop(process)
                break
            }
            if Date() > end.addingTimeInterval(caseTimeout) {
                stopped = true
                stop(process)
                break
            }
        }
        process.waitUntilExit()
        _ = doneReading.wait(timeout: .now() + 2)
        lock.lock()
        let outcome = Outcome(last: last, finished: finished, failure: hung ? "hang" : (stopped || (finished && process.terminationStatus == 0) ? nil : "crash"))
        lock.unlock()
        return outcome
    }

    static func save(_ target: LoomFuzz.Target, seed: UInt64, iteration: Int, kind: String, out: URL) -> URL? {
        let ext: String
        switch target {
        case .decoder: ext = "loomb"
        case .compiler, .runtime: ext = "loom"
        case .vm, .json, .regex, .date: ext = "txt"
        case .modelPayload: ext = "lmp"
        case .audioPayload: ext = "tga"
        case .gltf: ext = "glb"
        case .shader: ext = "metal"
        }
        let url = out.appendingPathComponent("\(kind)-\(target.rawValue)-\(seed)-\(iteration).\(ext)")
        do {
            try LoomFuzz.input(target, seed: seed, iteration: iteration).write(to: url)
            return url
        } catch {
            return nil
        }
    }
}

public enum LoomFuzzCommand {
    public struct RunResult: Equatable {
        public let exitCode: Int32
        public let stderr: String

        public init(exitCode: Int32, stderr: String = "") {
            self.exitCode = exitCode
            self.stderr = stderr
        }
    }

    private static func option(_ name: String, in args: [String]) -> String? {
        args.firstIndex(of: name).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil }
    }

    private static func loadCorpusScreens(at root: URL, screens: (URL) -> [String: URL]) -> [String] {
        screens(root).values.sorted { $0.path < $1.path }.compactMap { try? String(contentsOf: $0, encoding: .utf8) }
    }

    public static func runFuzz(
        args: [String],
        executable: URL,
        repositoryRoot: URL?,
        screens: (URL) -> [String: URL],
        log: (String) -> Void
    ) -> RunResult {
        guard let targets = option("--targets", in: args).map({ LoomFuzz.Target.list($0) }) ?? LoomFuzz.Target.allCases else {
            let names = LoomFuzz.Target.allCases.map { $0.rawValue }.joined(separator: ", ")
            return RunResult(exitCode: 2, stderr: "--targets takes a comma-separated list of \(names)\n")
        }
        let seed: UInt64
        if let rawSeed = option("--seed", in: args) {
            guard let parsed = UInt64(rawSeed) else {
                return RunResult(exitCode: 2, stderr: "--seed takes an unsigned integer\n")
            }
            seed = parsed
        } else {
            seed = UInt64(Date().timeIntervalSince1970)
        }
        let seconds: Double
        if let rawSeconds = option("--seconds", in: args) {
            guard let parsed = Double(rawSeconds), parsed.isFinite, parsed > 0 else {
                return RunResult(exitCode: 2, stderr: "--seconds takes a positive finite number\n")
            }
            seconds = parsed
        } else {
            seconds = 60
        }
        let out = URL(fileURLWithPath: option("--out", in: args) ?? FileManager.default.temporaryDirectory.appendingPathComponent("loom-fuzz").path)
        let extra = repositoryRoot.map { ["--repo", $0.path] } ?? []
        if targets.contains(.decoder), let root = repositoryRoot {
            LoomFuzz.extraCorpus = loadCorpusScreens(at: root, screens: screens)
        }
        log("fuzzing \(targets.map { $0.rawValue }.joined(separator: ", ")) with seed \(seed); failures go to \(out.path)")
        let failures = LoomFuzzDriver.run(executable: executable, extraArguments: extra, targets: targets, seconds: seconds, seed: seed, out: out, log: log)
        return RunResult(exitCode: failures.isEmpty ? 0 : 1)
    }

    public static func runFuzzChild(
        args: [String],
        repositoryRoot: URL?,
        fuzzCorpusDirectory: String?,
        screens: (URL) -> [String: URL]
    ) -> Int32 {
        guard args.count >= 6, let target = LoomFuzz.Target(rawValue: args[2]), let seed = UInt64(args[3]), let start = Int(args[4]), let count = Int(args[5]) else {
            return 2
        }
        if target == .compiler || target == .runtime, let root = repositoryRoot, let corpus = fuzzCorpusDirectory {
            let fixtures = root.appendingPathComponent(corpus)
            LoomFuzz.regressionSources = ((try? FileManager.default.contentsOfDirectory(at: fixtures, includingPropertiesForKeys: nil)) ?? [])
                .filter { $0.pathExtension == "loom" }.sorted { $0.path < $1.path }
                .compactMap { try? String(contentsOf: $0, encoding: .utf8) }
        }
        if target == .decoder, let root = repositoryRoot {
            LoomFuzz.extraCorpus = loadCorpusScreens(at: root, screens: screens)
        }
        LoomFuzzDriver.child(target: target, seed: seed, start: start, count: count)
        return 0
    }
}
