import Foundation
import LoomCore

final class PortableFills {
    static let movingSide = 128.0
    static let stillSide = 384.0

    private struct Key: Equatable {
        let width: Int
        let height: Int
        let size: CGSize
        let arguments: [SIMD4<Float>]
        let time: Float
    }

    private final class Shown {
        var key: Key?
        var bgra: [UInt8] = []
        var turn = 0
    }

    private let programs: [String: LoomShaderProgram]
    private var machines: [String: LoomShaderMachine] = [:]
    private var shown: [ObjectIdentifier: Shown] = [:]

    init(_ document: Document) {
        var programs: [String: LoomShaderProgram] = [:]
        for info in LoomShaderCode.shaders(in: document.meta) {
            if let program = LoomShaderCode.program(info), program.kind == .fill { programs[info.name] = program }
        }
        self.programs = programs
    }

    func draws(_ name: String) -> Bool { programs[name] != nil }

    private func machine(_ name: String) -> LoomShaderMachine? {
        if let known = machines[name] { return known }
        guard let program = programs[name], let made = try? LoomShaderMachine(program) else { return nil }
        machines[name] = made
        return made
    }

    func picture(_ name: String, for e: Element, size: CGSize, magnitude: Double, arguments: ShaderArguments, time: Float, moving: Bool, turn: Int) -> (bgra: [UInt8], width: Int)? {
        guard let machine = machine(name), size.width > 0, size.height > 0 else { return nil }
        let wanted = max(Double(size.width), Double(size.height)) * magnitude
        let fit = min(1, (moving ? Self.movingSide : Self.stillSide) / max(1, wanted))
        let width = max(1, Int((Double(size.width) * magnitude * fit).rounded())), height = max(1, Int((Double(size.height) * magnitude * fit).rounded()))
        let id = ObjectIdentifier(e), held = shown[id] ?? Shown()
        shown[id] = held
        held.turn = turn
        let key = Key(width: width, height: height, size: size, arguments: arguments.values, time: time)
        if held.key == key { return (held.bgra, width) }
        let step = SIMD2(Float(size.width) / Float(width), Float(size.height) / Float(height))
        machine.set(.size, SIMD4(Float(size.width), Float(size.height), 0, 0))
        machine.set(.targetSize, SIMD4(Float(size.width), Float(size.height), 0, 0))
        machine.set(.scale, SIMD4(Float(width) / Float(size.width), 0, 0, 0))
        machine.set(.time, SIMD4(time, 0, 0, 0))
        for (i, v) in arguments.values.enumerated() { machine.setArgument(i, v) }
        var bgra = [UInt8](repeating: 0, count: width * height * 4)
        func byte(_ v: Float) -> UInt8 { v.isNaN ? 0 : UInt8(min(max(v, 0), 1) * 255 + 0.5) }
        for y in 0 ..< height {
            for x in 0 ..< width {
                machine.set(.position, SIMD4((Float(x) + 0.5) * step.x, (Float(y) + 0.5) * step.y, 0, 0))
                let v = machine.run(), a = min(max(v.w, 0), 1), at = (y * width + x) * 4
                bgra[at] = byte(min(v.z, a))
                bgra[at + 1] = byte(min(v.y, a))
                bgra[at + 2] = byte(min(v.x, a))
                bgra[at + 3] = byte(a)
            }
        }
        held.key = key
        held.bgra = bgra
        return (bgra, width)
    }

    func finish(turn: Int) {
        shown = shown.filter { $0.value.turn == turn }
    }
}
