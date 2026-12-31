import CLoomHost
import Foundation
import LoomCompiler
import LoomCore
import LoomDesktop
import LoomNavigation
import LoomUI

let environment = ProcessInfo.processInfo.environment
let program = try LoomHostProgram(Array(CommandLine.arguments.dropFirst()), size: CGSize(width: 1080, height: 680))
let window = LoomViewWindow(size: program.size)
let docs = URL(fileURLWithPath: environment["PROBE_DOCS"] ?? ".")
let kinds = (environment["PROBE_KINDS"] ?? "now").split(separator: ",").map(String.init)
let slow = Double(environment["PROBE_SLOW"] ?? "") ?? 20
let cell = CGSize(width: Double(environment["PROBE_STEP"] ?? "") ?? 265, height: 330), size = CGSize(width: 200, height: 240)

func report(_ text: String) { FileHandle.standardOutput.write(Data("probe: \(text)\n".utf8)) }

func page(_ name: String, _ frame: CGRect, _ state: [String: Value] = [:]) throws -> LoomView {
    let source = try String(contentsOf: docs.appendingPathComponent(name + ".loom"), encoding: .utf8)
    return LoomView(document: try LoomCompiler.compile(source), context: LoomUIContext(theme: .light, localize: { $0 }), initialState: state, frame: frame, trust: .app)
}

let left = try page(environment["PROBE_PAGE"] ?? "colour", CGRect(x: 0, y: 0, width: 400, height: 680))
let right = try page(environment["PROBE_PAGE"] ?? "colour", CGRect(x: 400, y: 0, width: 680, height: 680))
if environment["PROBE_GROUND"] == "1" { window.root.backgroundColor = .loomSRGB(red: 1, green: 1, blue: 1, alpha: 1) }
window.root.addSubview(left)
window.root.addSubview(right)
let overlay = LoomHostView(frame: CGRect(origin: .zero, size: program.size))
overlay.isEventLess = true
var panels: [LoomMenuPanel] = []

func open(_ kind: String, _ index: Int) throws -> LoomMenuPanel {
    let content = try page("rows", CGRect(origin: .zero, size: size), ["title": .string(kind)])
    content.backgroundToken = "clear"
    let radius: [String: Value] = ["radius": .double(Double(LoomMenuPanel.cornerRadius))]
    (LoomMenuPanel.probe, LoomMenuPanel.probePlate, LoomMenuPanel.probeOutset, LoomMenuPanel.probeGrows) = ("", nil, 0, true)
    let isPage = ["page", "tight", "wide"].contains(kind)
    if isPage {
        let plate = try page(kind, CGRect(origin: .zero, size: size), radius)
        plate.backgroundToken = "clear"
        LoomMenuPanel.probePlate = { plate }
    }
    if !["now", "veil"].contains(kind) { LoomMenuPanel.probe = kind }
    if kind == "wide" { LoomMenuPanel.probeOutset = 40 }
    LoomMenuPanel.probeGrows = !["tight", "wide"].contains(kind)
    let fill = LoomColor.loomSRGB(red: 1, green: 1, blue: 1, alpha: kind == "veil" ? 1 : 0.4)
    let own = ["tight", "wide"].contains(kind)
    let panel = LoomMenuPanel(content: content, backdrop: kind == "veil" ? .veil : .glass, fill: fill, rim: !own, shadow: own ? nil : .menu)
    let surface = LoomHostView(frame: CGRect(x: 10 + CGFloat(index % 4) * cell.width, y: 10 + CGFloat(index / 4) * cell.height, width: size.width + 40, height: size.height + 40))
    (surface.isEventLess, surface.masksToBounds) = (true, false)
    surface.addSubview(panel)
    panel.frame = CGRect(x: 20, y: 20, width: size.width, height: size.height)
    overlay.addSubview(surface)
    return panel
}

Thread {
    while let command = readLine() {
        DispatchQueue.main.async {
            switch command {
            case "grow", "show":
                LoomMenuPanel.probeSlow = slow
                window.root.addSubview(overlay)
                for (index, kind) in kinds.enumerated() {
                    do { panels.append(try open(kind, index)) } catch { report("\(kind) \(error)") }
                }
                if command == "grow" { for panel in panels { panel.animateShow(anchor: CGPoint(x: 20, y: 20)) } }
            case "tick":
                left.runtime.set("tick", .int(1))
                right.runtime.set("tick", .int(1))
            case "leave": overlay.probeLeave(after: 8)
            default: return
            }
            report(command)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { report("effects \(loom_glass_supported()) software \(loom_renderer_is_software())") }
        }
    }
}.start()
report("ready radius \(LoomMenuPanel.cornerRadius)")
exit(try program.run(window, title: "Menu probe") ? 0 : 1)
