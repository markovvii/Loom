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
        var place = ""
        var count = 0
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
            if let program = LoomShaderCode.program(info), [.fill, .instance, .place].contains(program.kind) { programs[info.name] = program }
        }
        self.programs = programs
    }

    func draws(_ name: String) -> Bool { programs[name]?.kind == .fill }

    func places(_ name: String, with place: String) -> Bool { programs[name]?.kind == .instance && programs[place]?.kind == .place }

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

    func placed(_ name: String, place: String, count: Int, for e: Element, size: CGSize, magnitude: Double, arguments: ShaderArguments, time: Float, moving: Bool, turn: Int) -> (bgra: [UInt8], width: Int)? {
        guard let fragment = machine(name), let placer = machine(place), size.width > 0, size.height > 0 else { return nil }
        let wanted = max(Double(size.width), Double(size.height)) * magnitude
        let fit = min(1, (moving ? Self.movingSide : Self.stillSide) / max(1, wanted))
        let width = max(1, Int((Double(size.width) * magnitude * fit).rounded())), height = max(1, Int((Double(size.height) * magnitude * fit).rounded()))
        let id = ObjectIdentifier(e), held = shown[id] ?? Shown()
        shown[id] = held
        held.turn = turn
        let key = Key(width: width, height: height, size: size, arguments: arguments.values, time: time, place: place, count: count)
        if held.key == key { return (held.bgra, width) }
        let scale = SIMD2(Float(width) / Float(size.width), Float(height) / Float(size.height))
        for machine in [fragment, placer] {
            machine.set(.size, SIMD4(Float(size.width), Float(size.height), 0, 0))
            machine.set(.targetSize, SIMD4(Float(size.width), Float(size.height), 0, 0))
            machine.set(.scale, SIMD4(scale.x, 0, 0, 0))
            machine.set(.time, SIMD4(time, 0, 0, 0))
            for (i, v) in arguments.values.enumerated() { machine.setArgument(i, v) }
        }
        placer.set(.instanceOpacity, SIMD4(1, 0, 0, 0))
        placer.set(.instanceCellRect, SIMD4(0, 0, 1, 1))
        fragment.set(.instanceCellRect, SIMD4(0, 0, 1, 1))
        var color = [SIMD4<Float>](repeating: .zero, count: width * height)
        for index in 0 ..< count {
            placer.set(.instanceIndex, SIMD4(Float(index), 0, 0, 0))
            let p = placer.place()
            guard p.count == 16, p.allSatisfy(\.isFinite), p[12] > 0, p[2] > 0 else { continue }
            let center = SIMD2(p[0], p[1]), side = p[2], turn = SIMD2(cos(p[3]), sin(p[3]))
            let reach = side * 0.5 * (abs(turn.x) + abs(turn.y))
            let x0 = max(0, Int(((center.x - reach) * scale.x).rounded(.down))), x1 = min(width, Int(((center.x + reach) * scale.x).rounded(.up)))
            let y0 = max(0, Int(((center.y - reach) * scale.y).rounded(.down))), y1 = min(height, Int(((center.y + reach) * scale.y).rounded(.up)))
            guard x0 < x1, y0 < y1 else { continue }
            fragment.set(.instanceOpacity, SIMD4(min(p[12], 1), 0, 0, 0))
            fragment.set(.instanceCell, SIMD4(p[13], 0, 0, 0))
            fragment.set(.instanceIndex, SIMD4(Float(index), 0, 0, 0))
            fragment.set(.instanceArgs, SIMD4(p[4], p[5], p[6], p[7]))
            fragment.set(.instanceCellBox, SIMD4(p[8], p[9], p[10], p[11]))
            for y in y0 ..< y1 {
                for x in x0 ..< x1 {
                    let point = SIMD2((Float(x) + 0.5) / scale.x, (Float(y) + 0.5) / scale.y), d = point - center
                    let uv = SIMD2(d.x * turn.x + d.y * turn.y, d.y * turn.x - d.x * turn.y) / side + 0.5
                    guard uv.x >= 0, uv.x <= 1, uv.y >= 0, uv.y <= 1 else { continue }
                    fragment.set(.position, SIMD4(point.x, point.y, 0, 0))
                    fragment.set(.instanceUV, SIMD4(uv.x, uv.y, 0, 0))
                    fragment.set(.instanceCellUV, SIMD4(uv.x, uv.y, 0, 0))
                    let v = fragment.run()
                    guard v.x.isFinite, v.y.isFinite, v.z.isFinite, v.w.isFinite else { continue }
                    let src = SIMD4(max(v.x, 0), max(v.y, 0), max(v.z, 0), min(max(v.w, 0), 1)), at = y * width + x
                    color[at] = src + color[at] * (1 - src.w)
                }
            }
        }
        func byte(_ v: Float) -> UInt8 { UInt8(min(max(v, 0), 1) * 255 + 0.5) }
        var bgra = [UInt8](repeating: 0, count: width * height * 4)
        for (at, v) in color.enumerated() {
            let a = min(v.w, 1)
            bgra[at * 4] = byte(min(v.z, a))
            bgra[at * 4 + 1] = byte(min(v.y, a))
            bgra[at * 4 + 2] = byte(min(v.x, a))
            bgra[at * 4 + 3] = byte(a)
        }
        held.key = key
        held.bgra = bgra
        return (bgra, width)
    }

    func finish(turn: Int) {
        shown = shown.filter { $0.value.turn == turn }
    }
}
