#if os(Windows) && LOOM_PLATFORM_SERVICES
import Foundation
import LoomAudioPayload
import PlatformServices
import PlatformWindows
import XCTest
@testable import WindowsClipboard

final class SoundTests: XCTestCase {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("loom-sounds-\(UUID().uuidString)")

    override func setUpWithError() throws { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: folder) }

    func testThePlatformPlaysAndStopsASound() throws {
        let saved = Platform.current
        defer { Platform.install(saved) }
        WindowsPlatform.install()
        let file = folder.appendingPathComponent("Звук.wav")
        try silence.write(to: file)
        let sound = try XCTUnwrap(Platform.current.sounds.sound(contentsOf: file, byReference: false))
        try FileManager.default.removeItem(at: file)
        sound.volume = 0
        XCTAssertFalse(sound.stop())
        XCTAssertTrue(sound.play())
        XCTAssertTrue(sound.play())
        XCTAssertTrue(sound.stop())
        XCTAssertFalse(sound.stop())
    }

    func testNamesStayInTheMediaFolder() throws {
        let media = folder.appendingPathComponent("Media")
        try FileManager.default.createDirectory(at: media, withIntermediateDirectories: true)
        for path in ["Media/Ding.wav", "Media/Windows Notify System Generic.wav", "Outside.wav"] { try silence.write(to: folder.appendingPathComponent(path)) }
        let sounds = HostSounds(media: media)
        XCTAssertNotNil(sounds.makeSound(named: "Ding"))
        XCTAssertNotNil(sounds.makeSound(named: "Glass"))
        for name in ["Missing", "../Outside", "..\\Outside", "C:Ding"] { XCTAssertNil(sounds.makeSound(named: name), name) }
    }

    func testMissingEmptyAndOversizedFilesMakeNoSound() throws {
        let sounds = HostSounds()
        let file = folder.appendingPathComponent("file.wav")
        XCTAssertNil(sounds.makeSound(fileURL: file, byReference: true))
        XCTAssertNil(sounds.makeSound(fileURL: folder, byReference: true))
        try Data().write(to: file)
        XCTAssertNil(sounds.makeSound(fileURL: file, byReference: true))
        try Data(count: WindowsFeedback.defaultMaxSoundDataBytes + 1).write(to: file)
        XCTAssertNil(sounds.makeSound(fileURL: file, byReference: true))
    }

    func testFormatsThatTelegramUsesAreDecodedHere() throws {
        let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../media/fixtures").standardizedFileURL
        func decoded(_ name: String) throws -> LoomAudioPayload? { try DecodedSounds.decode(Data(contentsOf: fixtures.appendingPathComponent(name)), repeating: false) }
        for name in ["tone.mp3", "tone.flac", "tone.m4a", "tone.aac", "tone.caf", "tone.ogg", "tone.aiff"] { XCTAssertGreaterThan(try XCTUnwrap(decoded(name), name).frames, 0, name) }
        XCTAssertNil(try decoded("tone.opus"))
        XCTAssertEqual(DecodedSounds.decode(silence, repeating: false)?.frames, 144)
        for data in [Data(), Data("not a sound".utf8), silence.prefix(50)] { XCTAssertNil(DecodedSounds.decode(data, repeating: false)) }
    }

    func testLongSoundsAreLeftToWindowsUnlessItCannotPlayThem() {
        XCTAssertEqual(DecodedSounds.decode(wave(seconds: 10), repeating: false)?.frames, 80_000)
        XCTAssertNil(DecodedSounds.decode(wave(seconds: 11), repeating: false))
        for repeating in [false, true] {
            XCTAssertEqual(DecodedSounds.decode(caf(seconds: 180), repeating: repeating)?.frames, 180 * 8000)
            XCTAssertNil(DecodedSounds.decode(caf(seconds: 181), repeating: repeating))
        }
        XCTAssertEqual(DecodedSounds.decode(wave(seconds: 180), repeating: true)?.frames, 180 * 8000)
        XCTAssertNil(DecodedSounds.decode(wave(seconds: 181), repeating: true))
    }

    func testRepeatingSoundsNeedAFileWithData() throws {
        let file = folder.appendingPathComponent("ring.wav"), sounds = HostSounds()
        XCTAssertNil(sounds.makeRepeatingSound(fileURL: file, repeats: -1))
        try Data().write(to: file)
        XCTAssertNil(sounds.makeRepeatingSound(fileURL: file, repeats: -1))
        try silence.write(to: file)
        for repeats in [Int.min, -1, 3, .max] {
            let sound = try XCTUnwrap(sounds.makeRepeatingSound(fileURL: file, repeats: repeats))
            sound.volume = 0
            XCTAssertTrue(sound.play())
            XCTAssertTrue(sound.stop())
            XCTAssertFalse(sound.stop())
        }
    }

    func testASoundIsDecodedOnceAlsoWhenItCannotBePlayedHere() {
        let decodes = Counter()
        let sounds = DecodedSounds {
            decodes.add(1)
            return DecodedSounds.decode($0, repeating: $1)
        }
        let long = wave(seconds: 11), results = Counter()
        for (file, frames) in [(silence, 144), (Data("not a sound".utf8), 0), (long, 0)] {
            decodes.files = []
            results.files = []
            for _ in 0..<8 { sounds.load(file, repeating: false, isWanted: { true }) { results.add($0?.frames ?? 0) } }
            wait(until: { results.files.count == 8 })
            XCTAssertEqual(results.files, Array(repeating: frames, count: 8))
            XCTAssertEqual(decodes.files.count, 1)
        }
        XCTAssertEqual(play(long, in: sounds, repeating: true)?.frames, 88_000)
        XCTAssertNil(play(long, in: sounds))
        XCTAssertEqual(decodes.files.count, 2)
    }

    func testASoundStoppedBeforeItsTurnIsNotDecoded() {
        let decodes = Counter(), asked = Counter()
        let sounds = DecodedSounds { file, _ in
            decodes.add(Int(file[0]))
            return nil
        }
        sounds.load(Data([1]), repeating: false, isWanted: { asked.add(1); return false }) { _ in decodes.add(9) }
        XCTAssertNil(play(Data([2]), in: sounds))
        XCTAssertEqual([asked.files, decodes.files], [[1], [2]])
    }

    func testTheSoundThatRestedLongestMakesRoom() {
        let decodes = Counter()
        let third = DecodedSounds.maxKeptBytes / 3 - 64
        let sounds = DecodedSounds { file, _ in
            decodes.add(Int(file[0]))
            let count = file[0] == 9 ? DecodedSounds.maxKeptBytes / 4 : third / 4
            return LoomAudioPayload(sampleRate: 48000, channels: 1, frames: count, samples: [Float](repeating: 0, count: count))
        }
        for file in [1, 2, 3, 1, 4, 9, 1, 3, 4, 2] as [UInt8] { XCTAssertNotNil(play(Data([file]), in: sounds)) }
        XCTAssertEqual(decodes.files, [1, 2, 3, 4, 9, 2])
        XCTAssertLessThanOrEqual(sounds.keptBytes, DecodedSounds.maxKeptBytes)
    }

    func testOnlySoundsThatAreNotDecodedHereGoToWindows() throws {
        try XCTSkipUnless(HostSounds().isAudible(.playback), "needs an audio device")
        for (file, here) in [(wave(seconds: 5), true), (wave(seconds: 11), false)] {
            let sound = HostSound(file)
            sound.volume = 0
            XCTAssertTrue(sound.play())
            Thread.sleep(forTimeInterval: 0.5)
            XCTAssertEqual(sound.isDecodedHere, here)
            XCTAssertTrue(sound.stop())
            XCTAssertFalse(sound.isDecodedHere)
        }
    }

    private final class Counter {
        private let lock = NSLock()
        private var values: [Int] = []
        var files: [Int] {
            get { lock.withLock { values } }
            set { lock.withLock { values = newValue } }
        }
        func add(_ value: Int) { lock.withLock { values.append(value) } }
    }

    private func wait(until done: () -> Bool) {
        let end = Date(timeIntervalSinceNow: 10)
        while !done(), Date() < end { Thread.sleep(forTimeInterval: 0.005) }
        XCTAssertTrue(done())
    }

    private func play(_ file: Data, in sounds: DecodedSounds, repeating: Bool = false) -> LoomAudioPayload? {
        let done = Counter()
        var played: LoomAudioPayload?
        sounds.load(file, repeating: repeating, isWanted: { true }) {
            played = $0
            done.add(1)
        }
        wait(until: { done.files == [1] })
        return played
    }

    private func number(_ value: Int, _ width: Int) -> Data { Data((0..<width).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) }) }

    private func wave(seconds: Int) -> Data {
        let length = seconds * 16_000
        let format = Data("RIFF".utf8) + number(length + 36, 4) + Data("WAVEfmt ".utf8) + number(16, 4) + number(1, 2) + number(1, 2)
        return format + number(8000, 4) + number(16_000, 4) + number(2, 2) + number(16, 2) + Data("data".utf8) + number(length, 4) + Data(count: length)
    }

    private func caf(seconds: Int) -> Data {
        func big(_ value: Int, _ width: Int) -> Data { Data(number(value, width).reversed()) }
        let length = seconds * 8000
        let format = big(Int(8000.0.bitPattern), 8) + Data("lpcm".utf8) + big(0, 4) + big(1, 4) + big(1, 4) + big(1, 4) + big(8, 4)
        return Data("caff".utf8) + big(1 << 16, 4) + Data("desc".utf8) + big(32, 8) + format + Data("data".utf8) + big(length + 4, 8) + Data(count: length + 4)
    }

    private var silence: Data {
        var wave = Data("RIFF".utf8) + [68, 1, 0, 0] + Data("WAVEfmt ".utf8) + [16, 0, 0, 0, 1, 0, 1, 0, 0xC0, 0x5D, 0, 0, 0x80, 0xBB, 0, 0, 2, 0, 16, 0]
        wave += Data("data".utf8) + [32, 1, 0, 0] + Data(count: 288)
        return wave
    }
}
#endif
