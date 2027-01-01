import Foundation
import Dispatch
import Glibc
import HostInput
import PlatformServices
import XCTest

final class LinuxBoardMeasurements: XCTestCase {
    func testOwnedPaste() throws {
        let env = ProcessInfo.processInfo.environment
        guard let folder = env["BOARD_SESSION"], let input = env["BOARD_INPUT"] else {
            throw XCTSkip("No isolated clipboard session")
        }
        let text = env["BOARD_CASE"] == "text"
        let type: PlatformPasteboardType = text ? .string : .png
        let imageOrder = ["public.jpeg", "public.heic", "public.heif", "public.png", "public.tiff", "public.bmp", "public.webp", "com.adobe.pdf", "public.svg-image"].map { PlatformPasteboardType($0) }
        var data = try Data(contentsOf: URL(fileURLWithPath: input))
        let string = text ? String(decoding: data, as: UTF8.self) : nil
        var offer: (() -> Void)?
        var unexpectedSchedules = 0
        let board = try XCTUnwrap(HostPasteboard.connect(schedule: { work in
            if offer != nil { unexpectedSchedules += 1 }
            offer = work
        }))
        var publish: (() -> Bool)?
        if env["BOARD_CASE"] == "prepared" {
            let rgba = PlatformPixels(premultipliedRGBA: data)
            let image = try XCTUnwrap(PlatformImage(width: 2048, height: 2048, pixels: rgba))
            data = try XCTUnwrap(HostPasteboard.png(image))
            publish = board.prepareWrite(fileURLs: [], images: [image])
            _ = board.types
        }
        func now() -> UInt64 { DispatchTime.now().uptimeNanoseconds }
        func barrier(_ phase: String) throws {
            let path = folder + "/" + phase
            try Data(String(getpid()).utf8).write(to: URL(fileURLWithPath: path), options: .atomic)
            let until = now() + 15_000_000_000
            while !FileManager.default.fileExists(atPath: path + ".seen") {
                if now() >= until { XCTFail("No observer for " + phase); return }
                usleep(1000)
            }
        }
        let keys = ["ingest", "offer", "copy", "probes", "payload", "paste"]
        var series = Dictionary(uniqueKeysWithValues: keys.map { ($0, [UInt64]()) })
        var ready = 0
        data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            for index in stride(from: 0, to: bytes.count, by: 4096) { ready &+= Int(bytes[index]) }
        }
        print("Input pages checked", ready, "bytes", data.count)
        usleep(40_000)
        try barrier("start")
        let warm = 5
        let count = data.count < 4096 ? 61 : 31
        for iteration in (-warm)..<count {
            let prior = board.changeCount
            let t0 = now()
            let declared: Int
            let accepted: Bool
            if let publish {
                declared = prior + 1
                accepted = publish()
            } else {
                declared = board.declareTypes([type])
                accepted = board.setData(data, forType: type)
            }
            let t1 = now()
            let emit = offer
            offer = nil
            emit?()
            let t2 = now()
            XCTAssertTrue(accepted)
            XCTAssertNotNil(emit)
            XCTAssertEqual(board.changeCount, declared)
            if iteration == -warm {
                usleep(40_000)
                if let marker = env["BOARD_SWITCH"] {
                    data.removeAll(keepingCapacity: false)
                    try barrier("copied")
                    let deadline = now() + 5_000_000_000
                    while now() < deadline {
                        if board.changeCount != declared && board.string(forType: .string) == marker { break }
                        usleep(1_000)
                    }
                    XCTAssertNotEqual(board.changeCount, declared)
                    XCTAssertFalse(board.canReadImage)
                    XCTAssertEqual(board.string(forType: .string), marker)
                    try barrier("foreign")
                    XCTAssertEqual(board.string(forType: .string), marker)
                    return
                }
                try barrier("copied")
            }
            let t3 = now()
            let first = board.pasteboardItems
            let candidate = board.string(forType: .string)
            var found: PlatformPasteboardType?
            var items: [PlatformPasteboardItem] = []
            if !text {
                items = board.pasteboardItems
                found = board.availableType(from: imageOrder)
            }
            let t4 = now()
            let bytes = found.flatMap { board.data(forType: $0) }
            let t5 = text ? t4 : now()
            XCTAssertEqual(first.count, 1)
            XCTAssertEqual(first.first?.types, [type])
            XCTAssertNil(first.first?.fileURL)
            XCTAssertEqual(candidate, string)
            if text {
                XCTAssertTrue(board.hasString)
            } else {
                XCTAssertEqual(items.count, 1)
                XCTAssertEqual(items.first?.types, [.png])
                XCTAssertEqual(found, .png)
                XCTAssertTrue(board.canReadImage)
                XCTAssertEqual(bytes, data)
            }
            XCTAssertEqual(board.changeCount, declared)
            if iteration == -warm { try barrier("pasted") }
            if iteration >= 0 {
                let values = [t1-t0, t2-t1, t2-t0, t4-t3, t5-t4, t5-t3]
                for (key, value) in zip(keys, values) { series[key]!.append(value) }
            }
        }
        XCTAssertEqual(unexpectedSchedules, 0)
        XCTAssertNil(offer)
        try barrier("done")
        try JSONEncoder().encode(series).write(to: URL(fileURLWithPath: folder + "/samples.json"))
        try Data(String(data.count).utf8).write(to: URL(fileURLWithPath: folder + "/bytes"))
        withExtendedLifetime(data) {}
    }
}
