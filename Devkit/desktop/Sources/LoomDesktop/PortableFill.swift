import Foundation
import LoomCore

final class PortableFills {
    static let movingSide = 1024.0
    static let stillSide = 1024.0
    private static let placedMovingSide = 384.0
    private static let placedStillSide = 1024.0
    private static let movingWork = 2e6
    private static let stillWork = 2e7
    private static let leastWork = movingWork / 32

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
    private var spent = 0.0
    private(set) var computed = 0
    let shaders: DocumentShaders

    init(_ document: Document) {
        shaders = DocumentShaders(document)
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
        guard let shader = shaders[name], shader.kind == .fill, size.width > 0, size.height > 0 else { return nil }
        let wanted = max(Double(size.width), Double(size.height)) * magnitude, area = Double(size.width) * Double(size.height) * magnitude * magnitude
        let work = moving ? max(Self.movingWork - spent, Self.leastWork) : Self.stillWork
        let fit = min(1, (moving ? Self.movingSide : Self.stillSide) / max(1, wanted), (work / max(1, shader.cost * area)).squareRoot())
        let width = max(1, Int((Double(size.width) * magnitude * fit).rounded())), height = max(1, Int((Double(size.height) * magnitude * fit).rounded()))
        let id = ObjectIdentifier(e), held = shown[id] ?? Shown()
        shown[id] = held
        held.turn = turn
        let key = Key(width: width, height: height, size: size, arguments: arguments.values, time: time)
        if held.key == key { return (held.bgra, width) }
        guard let bgra = shader.picture(width: width, height: height, size: size, arguments: arguments, time: time) else { return nil }
        if moving { spent += shader.cost * Double(width * height) }
        held.key = key
        held.bgra = bgra
        computed += 1
        return (bgra, width)
    }

    func placed(_ name: String, place: String, count: Int, for e: Element, size: CGSize, magnitude: Double, arguments: ShaderArguments, time: Float, moving: Bool, turn: Int) -> (bgra: [UInt8], width: Int)? {
        guard let fragment = machine(name), let placer = machine(place), size.width > 0, size.height > 0 else { return nil }
        let wanted = max(Double(size.width), Double(size.height)) * magnitude
        let fit = min(1, (moving ? Self.placedMovingSide : Self.placedStillSide) / max(1, wanted))
        let width = max(1, Int((Double(size.width) * magnitude * fit).rounded())), height = max(1, Int((Double(size.height) * magnitude * fit).rounded()))
        let id = ObjectIdentifier(e), held = shown[id] ?? Shown()
        shown[id] = held
        held.turn = turn
        let key = Key(width: width, height: height, size: size, arguments: arguments.values, time: time, place: place, count: count)
        if held.key == key { return (held.bgra, width) }
        var color = [SIMD4<Float>](repeating: .zero, count: width * height)
        LoomPlacedSprites.draw(fragment: fragment, placer: placer, count: count, size: SIMD2(Float(size.width), Float(size.height)), width: width, height: height,
                               time: time, arguments: arguments.values, into: &color)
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
        computed += 1
        return (bgra, width)
    }

    func finish(turn: Int) {
        spent = 0
        shown = shown.filter { $0.value.turn >= turn }
    }
}
