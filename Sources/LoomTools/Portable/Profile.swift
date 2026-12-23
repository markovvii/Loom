import Foundation
import LoomCore

public struct LoomProfileReport: Encodable {
    public struct Phase: Encodable {
        public let name: String
        public let instructions: UInt64?
        public let milliseconds: Double
        public let memoryDeltaBytes: Int
        public let layers: Int
        public let flatLayers: Int
        public let evaluations: Int
        public let renderPasses: Int
        public let elementEvaluations: [String: Int]
        public let dirtyCauses: [String: Int]
        public let renderCauses: [String: Int]
        public let scrollDistance: Double

        public init(
            name: String,
            instructions: UInt64?,
            milliseconds: Double,
            memoryDeltaBytes: Int,
            layers: Int,
            flatLayers: Int,
            evaluations: Int,
            renderPasses: Int,
            elementEvaluations: [String: Int],
            dirtyCauses: [String: Int],
            renderCauses: [String: Int],
            scrollDistance: Double
        ) {
            self.name = name
            self.instructions = instructions
            self.milliseconds = milliseconds
            self.memoryDeltaBytes = memoryDeltaBytes
            self.layers = layers
            self.flatLayers = flatLayers
            self.evaluations = evaluations
            self.renderPasses = renderPasses
            self.elementEvaluations = elementEvaluations
            self.dirtyCauses = dirtyCauses
            self.renderCauses = renderCauses
            self.scrollDistance = scrollDistance
        }
    }

    public let scenario: String
    public let instrumentationAvailable: Bool
    public let updateSlots: [String]
    public let phases: [Phase]
    public var functions: [LoomProfiler.Report] = []
    public var faults: [LoomRuntimeFault] = []

    public init(
        scenario: String,
        instrumentationAvailable: Bool,
        updateSlots: [String],
        phases: [Phase],
        functions: [LoomProfiler.Report] = [],
        faults: [LoomRuntimeFault] = []
    ) {
        self.scenario = scenario
        self.instrumentationAvailable = instrumentationAvailable
        self.updateSlots = updateSlots
        self.phases = phases
        self.functions = functions
        self.faults = faults
    }

    public func summary(top: Int, unavailableReason: String?) -> String {
        let measured = phases.map { phase in
            let instructions = phase.instructions.map(String.init) ?? "n/a"
            return String(format: "%@  %@ instructions  %.2f ms  %d layers (%d flat)  %d evaluations  %+.0f KiB",
                          phase.name, instructions, phase.milliseconds, phase.layers, phase.flatLayers,
                          phase.evaluations, Double(phase.memoryDeltaBytes) / 1024)
        }
        let tables = functions.map { "\n" + $0.text(top: top) }
        let errors = faults.isEmpty ? [] : ["\nruntime errors:"] + faults.prefix(8).map { "  " + $0.description.replacingOccurrences(of: "\n", with: "\n  ") }
        let counters = phases.contains { $0.instructions == nil } ? ["instructions n/a: " + (unavailableReason ?? "the counter read failed")] : []
        return (measured + counters + tables + errors).joined(separator: "\n")
    }
}

public final class ProfileTrace {
    public let diagnostics = LoomDiagnostics()
    public var elements: [String: Int] = [:]
    public var dirty: [String: Int] = [:]
    public var renders: [String: Int] = [:]

    public init() {
        diagnostics.onEvaluation = { [weak self] id, count in self?.elements[id, default: 0] += count }
        diagnostics.onDirty = { [weak self] _, flags in
            let names: [(Dirty, String)] = [(.paint, "paint"), (.layout, "layout"), (.children, "children"), (.created, "created"),
                                           (.inserted, "inserted"), (.opacity, "opacity"), (.transform, "transform"), (.moved, "moved")]
            for (flag, name) in names where flags.contains(flag) { self?.dirty[name, default: 0] += 1 }
        }
        diagnostics.onRender = { [weak self] reason in self?.renders[reason, default: 0] += 1 }
    }

    public func reset() {
        elements.removeAll()
        dirty.removeAll()
        renders.removeAll()
    }
}

public enum LoomProfileUpdate {
    public static func values(_ document: Document, proposed: [String: Value], state: [String: Value]) -> [String: Value] {
        var update = proposed
        if update.isEmpty && !document.state.isEmpty {
            let protectedSlots = document.secretSlots
            for slot in document.state where !protectedSlots.contains(document.slot(named: slot.name) ?? -1) {
                let value = state[slot.name] ?? slot.initial
                switch value {
                case let .bool(value): update[slot.name] = .bool(!value)
                case let .string(value): update[slot.name] = .string(value + " …")
                case let .int(value) where value < Int.max: update[slot.name] = .int(value + 1)
                default: continue
                }
                break
            }
        }
        return update
    }
}

struct LoomLiveProfile: Encodable {
    let report: LoomProfiler.Report
    let faults: [LoomRuntimeFault]
}
