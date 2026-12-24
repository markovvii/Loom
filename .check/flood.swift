import Foundation
import LoomAudioPayload
let path = CommandLine.arguments[1], mode = CommandLine.arguments[2]
if mode == "read" {
    let data = try! Data(contentsOf: URL(fileURLWithPath: path)), start = Date()
    do { let p = try LoomAudioPayload.decodeFile(data, limits: .standard); print("frames", p.frames, Date().timeIntervalSince(start)) } catch { print(error, Date().timeIntervalSince(start)) }
    let status = (try? String(contentsOfFile: "/proc/self/status", encoding: .utf8)) ?? ""
    print(status.split(separator: "\n").first { $0.hasPrefix("VmHWM") } ?? "")
} else {
    var file = OggBuilder()
    file.page([VorbisBuilder.header()], granule: 0, kind: 2)
    file.page([VorbisBuilder.comment, VorbisBuilder.setup()], granule: 0)
    let size = mode == "empty" ? 0 : 1
    file.page([[0], [0], [0]], granule: 64)
    var out = Data(file.bytes)
    while out.count < (32 << 20) - 700 {
        file.bytes = []
        file.page(sizes: [UInt8](repeating: UInt8(size), count: 255), [UInt8](repeating: 0, count: 255 * size), granule: 64)
        out += file.bytes
    }
    try! out.write(to: URL(fileURLWithPath: path)); print(out.count)
}
