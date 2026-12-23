import Foundation
import LoomCore

public struct LoomScreenBudget {
    public let kind: String
    public var limits: [String: Double]

    public init(_ document: Document, file: URL?) throws {
        kind = document.meta["presentation"]?.asString ?? "screen"
        let compact = ["modal", "popover", "sheet"].contains(kind)
        limits = ["memoryMB": compact ? 12 : 32, "cpuMs": compact ? 80 : 200,
                  "firstFrameMs": compact ? 50 : 100, "prepareMs": compact ? 25 : 50, "frameMs": 33.34, "hitches": 1]
        if let url = file?.deletingPathExtension().appendingPathExtension("budget.json"), FileManager.default.fileExists(atPath: url.path) {
            let bytes = try Data(contentsOf: url)
            guard bytes.count <= 4096, let overrides = try? JSONDecoder().decode([String: Double].self, from: bytes) else {
                throw LoomToolError("Expected a numeric budget object in " + url.lastPathComponent)
            }
            for (name, value) in overrides {
                guard limits[name] != nil, value.isFinite, value >= 0, name != "hitches" || value.rounded() == value else {
                    throw LoomToolError("Unknown or invalid screen budget: " + name)
                }
                limits[name] = value
            }
        }
    }

    public func report(_ samples: [[String: Double]]) -> [String: Any] {
        var values = [String: Double](), over = [String]()
        for key in limits.keys.sorted() {
            let numbers = samples.compactMap { $0[key] }.sorted()
            guard let limit = limits[key], !numbers.isEmpty else { over.append(key + " unavailable"); continue }
            let value = numbers[numbers.count / 2]
            values[key] = value
            if value > limit { over.append(String(format: "%@ %.3f > %.3f", key, value, limit)) }
        }
        return ["kind": kind, "limits": limits, "measured": values, "samples": samples.count, "regressions": over, "passed": over.isEmpty]
    }
}
