import Foundation
import LoomCompiler
import LoomCore
import LoomDesktop
import LoomNavigation
@testable import LoomUI

// This executable lives only in a disposable copy of the test package.
let program = try LoomHostProgram([], size: CGSize(width: 420, height: 300))
let window = LoomViewWindow(size: program.size)
let body = try String(contentsOfFile: CommandLine.arguments[1], encoding: .utf8)
let track = LoomView(document: try LoomCompiler.compile(body), context: LoomUIContext(theme: .light, localize: { $0 }),
                     frame: CGRect(x: 28, y: 80, width: 120, height: 120), trust: .app)
window.root.backgroundColor = .white
window.root.addSubview(track)

// LayerStageTests.testAMaskedLayerIsDrawnAsOnePictureOfWhatTheMaskLeaves
let bounds = CGRect(x: 0, y: 0, width: 80, height: 80)
let layer = SimpleLayer(frame: bounds), red = SimpleLayer(frame: bounds)
red.backgroundColor = LoomColor.loomSRGB(red: 1, green: 0, blue: 0, alpha: 1)
layer.addSublayer(red)
let mask = LoomEffects.shapeLayer(scale: 1)
mask.path = LoomShapePath(data: "M60 40 C60 45.52284749830794 51.04569499661587 50 40 50 S20 45.52284749830794 20 40 S28.95430500338413 30 40 30 S60 34.47715250169206 60 40 Z")
precondition(mask.path != nil)
layer.mask = mask
let host = LoomLayerView(layer)
func place(_ x: CGFloat) { host.frame = CGRect(x: x, y: 80, width: 80, height: 80) }
place(200)
window.root.addSubview(host)

func report(_ phase: String) {
    FileHandle.standardOutput.write(Data("MASK \(phase) main=\(Thread.isMainThread)\n".utf8))
}
Thread {
    while let command = readLine() {
        DispatchQueue.main.async {
            switch command {
            case "clear":
                _ = track.handle("clearTrack", [])
                layer.mask = nil
                place(200)
            case "play":
                track.set("enabled", .bool(true))
                layer.mask = mask
                place(260)
            case "stop":
                report("stop")
                exit(0)
            default: return
            }
            track.updateNow()
            report(command)
        }
    }
}.start()
report("start")
exit(try program.run(window, title: "Loom Shape Witness") ? 0 : 1)
