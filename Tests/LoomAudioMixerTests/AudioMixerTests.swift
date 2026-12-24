import Foundation
import LoomAudioPayload
@testable import LoomAudio
import LoomUI
import XCTest

private final class SlowOutput: LoomAudioDevice {
    var isRendering = false
    func start() -> Bool { true }
    func pause() {}
}

private struct Seeded: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return state ^ (state >> 32)
    }
}

final class AudioMixerTests: XCTestCase {
    private let mixer = LoomAudioMixer(offline: true)
    private lazy var engine = LoomAudioEngine(offline: true, driver: mixer)
    private lazy var session = LoomAudioSession(engine: engine)

    private func render(_ seconds: Double) -> (left: [Float], right: [Float]) {
        var left: [Float] = [], right: [Float] = []
        var remaining = Int(seconds * LoomAudioEngine.sampleRate)
        while remaining > 0 {
            let count = min(LoomAudioEngine.offlineChunk, remaining)
            XCTAssertTrue(engine.pump(frames: count))
            for index in 0..<count {
                left.append(mixer.rendered[index * 2])
                right.append(mixer.rendered[index * 2 + 1])
            }
            session.update()
            remaining -= count
        }
        return (left, right)
    }

    private func level(_ samples: [Float]) -> Float {
        (samples.reduce(0) { $0 + $1 * $1 } / Float(max(1, samples.count))).squareRoot()
    }

    private func crossings(_ samples: [Float]) -> Int { zip(samples, samples.dropFirst()).filter { $0 < 0 && $1 >= 0 }.count }

    private func tone(_ name: String = "tone", hertz: Double = 440, seconds: Double = 1, rate: Int = 48000, amplitude: Float = 0.5) -> LoomAudioClip {
        let samples = (0..<Int(seconds * Double(rate))).map { amplitude * Float(sin(2 * .pi * hertz * Double($0) / Double(rate))) }
        return LoomAudioClip(name: name, samples: samples, channels: 1, sourceRate: rate)
    }

    func testASoundPlaysOnBothSidesAndEnds() {
        XCTAssertTrue(session.play(tone(seconds: 0.5)))
        let sound = render(0.5)
        XCTAssertEqual(level(sound.left), 0.354, accuracy: 0.01)
        XCTAssertEqual(sound.left, sound.right)
        XCTAssertEqual(level(render(0.2).left), 0, accuracy: 0.001)
        XCTAssertEqual(session.activeVoices, 0)
    }

    func testAClipAtAnotherRateKeepsItsPitchAndLength() {
        session.play(tone(hertz: 1000, rate: 22050))
        let sound = render(1.1).left
        XCTAssertEqual(crossings(sound), 1000, accuracy: 2)
        XCTAssertEqual(level(Array(sound[4800..<43200])), 0.354, accuracy: 0.01)
        XCTAssertEqual(level(Array(sound[48100...])), 0, accuracy: 0.001)
    }

    func testPitchChangesTheFrequencyAndTheLength() {
        session.play(tone(hertz: 500), pitch: 2)
        let sound = render(1).left
        XCTAssertEqual(crossings(Array(sound[..<24000])), 500, accuracy: 2)
        XCTAssertEqual(level(Array(sound[24100...])), 0, accuracy: 0.001)
    }

    func testPanMovesASoundToOneSide() {
        session.play(tone(), pan: 1)
        let sound = render(0.2)
        XCTAssertEqual(level(sound.left), 0, accuracy: 0.001)
        XCTAssertEqual(level(sound.right), 0.354, accuracy: 0.01)
    }

    func testAPositionalSoundFollowsTheListener() {
        session.setListener3D(LoomAudioListener(position: .zero, forward: SIMD3(0, 0, -1), up: SIMD3(0, 1, 0)))
        session.play(tone("near", seconds: 2), at: SIMD3(1, 0, 0), spatial3D: true)
        let right = render(0.2)
        XCTAssertGreaterThan(level(right.right), 0.3)
        XCTAssertLessThan(level(right.left), 0.01)
        session.setListener3D(LoomAudioListener(position: SIMD3(5, 0, 0), forward: SIMD3(0, 0, -1), up: SIMD3(0, 1, 0)))
        _ = render(0.05)
        let left = render(0.2)
        XCTAssertLessThan(level(left.right), 0.01)
        XCTAssertEqual(level(left.left), 0.354 / 4, accuracy: 0.01)
    }

    func testALoopHasNoGapOrClick() {
        session.play(tone(hertz: 480, seconds: 0.1), key: "loop", loop: true)
        let sound = render(1).left
        let largest = zip(sound, sound.dropFirst()).map { abs($1 - $0) }.max() ?? 1
        XCTAssertLessThan(largest, 0.5 * 2 * .pi * 480 / 48000 * 1.05)
        XCTAssertEqual(level(sound), 0.354, accuracy: 0.005)
        session.stop(key: "loop", fade: 0.1)
        _ = render(0.2)
        XCTAssertEqual(level(render(0.1).left), 0)
        XCTAssertFalse(session.isPlaying("loop"))
    }

    func testMusicCrossfades() {
        session.playMusic(tone("first", hertz: 300, seconds: 4), fade: 0)
        XCTAssertEqual(level(render(0.2).left), 0.354, accuracy: 0.01)
        session.playMusic(tone("second", hertz: 900, seconds: 4), fade: 0.5)
        _ = render(0.6)
        let after = render(0.5).left
        XCTAssertEqual(crossings(after), 450, accuracy: 2)
        XCTAssertEqual(level(after), 0.354, accuracy: 0.01)
        XCTAssertEqual(session.currentMusic, "second")
    }

    func testPauseKeepsThePlaceOfASound() {
        session.play(tone(seconds: 0.4))
        _ = render(0.2)
        session.setUserPaused(true)
        XCTAssertEqual(level(render(1).left), 0)
        session.setUserPaused(false)
        XCTAssertGreaterThan(level(render(0.15).left), 0.3)
        _ = render(0.1)
        XCTAssertEqual(level(render(0.1).left), 0, accuracy: 0.001)
    }

    func testManySoundsStayInRange() {
        for index in 0..<16 { session.play(tone("t\(index)", amplitude: 0.9), limit: 16) }
        let sound = render(0.2).left
        XCTAssertLessThanOrEqual(sound.map(abs).max() ?? 2, 1)
        session.close()
        XCTAssertEqual(level(render(0.1).left), 0)
    }

    func testCloseClearsPlaybackAndAllowsANewSessionOnTheSameMixer() {
        let clip = tone("song")
        XCTAssertTrue(session.play(tone("effect"), loop: true))
        session.playMusic(clip, fade: 1)
        XCTAssertTrue(session.hasActivity)
        XCTAssertTrue(session.needsUpdates)
        XCTAssertGreaterThan(level(render(0.1).left), 0.1)
        session.reapIdle()

        session.close()
        XCTAssertFalse(session.isPlaying("song"))
        XCTAssertFalse(session.isPlaying("effect"))
        XCTAssertEqual(session.currentMusic, "")
        XCTAssertEqual(session.activeVoices, 0)
        XCTAssertEqual(session.stats.activeVoices, 0)
        XCTAssertFalse(session.hasActivity)
        XCTAssertFalse(session.needsUpdates)
        XCTAssertFalse(session.play(tone("late")))
        session.playMusic(clip, fade: 0)
        XCTAssertFalse(session.isPlaying("late"))
        XCTAssertFalse(session.isPlaying("song"))
        XCTAssertEqual(session.streamBufferBytes, 0)
        XCTAssertEqual(level(render(0.1).left), 0)

        let reopened = LoomAudioSession(engine: engine)
        defer { reopened.close() }
        reopened.playMusic(clip, fade: 0)
        XCTAssertEqual(reopened.currentMusic, "song")
        XCTAssertGreaterThan(level(render(0.1).left), 0.3)
    }

    private struct ReferenceVoice {
        let clip: LoomAudioClip
        let kind: LoomAudioVoiceKind
        let loop: Bool
        let start: Int
        let rate: Double
        let player: LoomAudioPlayer
        var gain: SIMD2<Float>
        var left: LoomAudioRamp
        var right: LoomAudioRamp
        var base = 0
        var fraction = 0.0

        private func frame(_ index: Int) -> SIMD2<Float> {
            guard loop || (0..<(clip.sourceFrames - start)).contains(index) else { return .zero }
            let at = (start + max(0, index)) % clip.sourceFrames
            guard case let .floats(samples) = clip.storage else { return .zero }
            let left = samples[at], right = samples[(clip.channels - 1) * clip.sourceFrames + at]
            return kind == .spatial && clip.channels > 1 ? SIMD2(repeating: (left + right) * 0.5) : SIMD2(left, right)
        }

        mutating func next() -> SIMD2<Float> {
            guard loop || start + base < clip.sourceFrames else { return .zero }
            let (a, b, c, d) = (frame(base - 1), frame(base), frame(base + 1), frame(base + 2))
            let t = Float(fraction)
            let first = (c - a) * 0.5
            let second = a - b * 2.5 + c * 2 - d * 0.5
            let third = (d - a) * 0.5 + (b - c) * 1.5
            fraction += Double(clip.sourceRate) / LoomAudioEngine.sampleRate * rate
            base += Int(fraction)
            fraction -= Double(Int(fraction))
            return (((third * t + second) * t + first) * t + b) * SIMD2(left.next(), right.next())
        }
    }

    func testTheMixIsExactlyTheSumOfTheVoices() {
        var random = Seeded(state: 41)
        for round in 0..<60 {
            let mixer = LoomAudioMixer(offline: true), graph = mixer.makeGraph()
            graph.attach()
            var volumes = SIMD3<Float>(repeating: 1), ramps = (LoomAudioRamp(1), LoomAudioRamp(1), LoomAudioRamp(1))
            var voices = (0..<Int.random(in: 0...4, using: &random)).map { _ -> ReferenceVoice in
                let channels = Int.random(in: 1...2, using: &random), frames = Int.random(in: 1...3000, using: &random)
                let clip = LoomAudioClip(name: "clip", samples: (0..<(frames * channels)).map { _ in .random(in: -0.4...0.4, using: &random) },
                                         channels: channels, sourceRate: [48000, 48000, 44100, 22050, 96000].randomElement(using: &random)!)
                let kind = [LoomAudioVoiceKind.stereo, .spatial, .music].randomElement(using: &random)!
                let start = Int.random(in: 0...frames, using: &random), loop = Bool.random(using: &random)
                let rate = kind == .spatial ? [1, 0.5, 1.3].randomElement(using: &random)! : 1
                let player = graph.makePlayer(kind)
                player.load(clip, loop: loop, from: (Double(start) + 0.5) / Double(clip.sourceRate))
                player.rate = Float(rate)
                player.play()
                let gain = kind == .spatial ? LoomAudioMixerGraph.equalPower(0) : SIMD2(1, 1)
                return ReferenceVoice(clip: clip, kind: kind, loop: loop, start: start, rate: Double(Float(rate)), player: player,
                                      gain: gain, left: LoomAudioRamp(gain.x), right: LoomAudioRamp(gain.y))
            }
            for block in 0..<8 {
                if block % 3 == 2 {
                    volumes = SIMD3(.random(in: 0...1, using: &random), .random(in: 0...1, using: &random), .random(in: 0...1, using: &random))
                    graph.setVolumes(master: volumes.x, effects: volumes.y, music: volumes.z)
                    ramps.0.move(to: volumes.x)
                    ramps.1.move(to: volumes.y)
                    ramps.2.move(to: volumes.z)
                }
                if block % 3 == 1 {
                    for index in voices.indices {
                        let level = Float.random(in: 0...1, using: &random)
                        voices[index].player.volume = level
                        voices[index].left.move(to: voices[index].gain.x * level)
                        voices[index].right.move(to: voices[index].gain.y * level)
                    }
                }
                var expected: [Float] = []
                let count = [1, 100, 480, 1024].randomElement(using: &random)!
                for _ in 0..<count {
                    var effects = SIMD2<Float>.zero, music = SIMD2<Float>.zero
                    for index in voices.indices {
                        let frame = voices[index].next()
                        if voices[index].kind == .music { music += frame } else { effects += frame }
                    }
                    let frame = (effects * ramps.1.next() + music * ramps.2.next()) * ramps.0.next()
                    expected += [min(1, max(-1, frame.x)), min(1, max(-1, frame.y))]
                }
                XCTAssertEqual(mixer.renderOffline(count), count)
                XCTAssertEqual(mixer.rendered, expected, "round \(round), block \(block)")
            }
        }
    }

    private func withSlowOutput(_ body: (SlowOutput, LoomAudioSession) -> Void) {
        let output = SlowOutput()
        LoomAudioMixer.makeDevice = { _ in output }
        defer { LoomAudioMixer.makeDevice = nil }
        let session = LoomAudioSession(engine: LoomAudioEngine(offline: false, driver: LoomAudioMixer(offline: false)))
        body(output, session)
        session.close()
    }

    private func pass(_ seconds: Double, until done: () -> Bool = { false }) {
        let end = Date(timeIntervalSinceNow: seconds)
        while !done(), Date() < end { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01)) }
    }

    private func playing(_ session: LoomAudioSession) -> [String] {
        (session.voices + session.decks).filter { $0.player.isPlaying }.compactMap { $0.clip?.name }
    }

    func testSoundsThatWaitForASlowOutputPlayWhole() {
        withSlowOutput { output, session in
            XCTAssertTrue(session.play(tone("shot", seconds: 0.3)))
            session.playMusic(tone("song", seconds: 0.3), fade: 0, loop: false)
            pass(0.6)
            session.reapIdle()
            output.isRendering = true
            pass(2) { !playing(session).isEmpty }
            session.reapIdle()
            XCTAssertEqual(playing(session), ["shot", "song"])
            XCTAssertEqual(session.decks[session.deck].began, session.engine.now, accuracy: 0.25)
            pass(2) {
                session.reapIdle()
                return playing(session).isEmpty
            }
            XCTAssertEqual(playing(session), [])
            XCTAssertFalse(session.hasActivity)
        }
    }

    func testAPauseDuringTheWaitCountsOnce() {
        withSlowOutput { output, session in
            session.play(tone("shot", seconds: 2))
            pass(0.3)
            session.setUserPaused(true)
            pass(0.6)
            session.setUserPaused(false)
            pass(0.3)
            output.isRendering = true
            pass(2) { !playing(session).isEmpty }
            XCTAssertEqual(playing(session), ["shot"])
            XCTAssertEqual(session.voices[0].ends - session.engine.now, 2.05, accuracy: 0.2)
        }
    }

    func testALoopStoppedDuringTheWaitEndsWithoutTheOutput() {
        withSlowOutput { output, session in
            session.play(tone("engine"), key: "engine", loop: true)
            pass(0.05)
            session.stop(key: "engine", fade: 0.1)
            pass(0.3)
            session.reapIdle()
            XCTAssertFalse(session.hasActivity)
            output.isRendering = true
            pass(0.1)
            XCTAssertEqual(playing(session), [])
        }
    }

    func testAOneShotIsDroppedWhenTheOutputStaysSilent() {
        withSlowOutput { _, session in
            session.play(tone("shot", seconds: 0.1))
            pass(4) { session.engine.droppedStarts == 1 }
            XCTAssertEqual(session.engine.droppedStarts, 1)
            pass(2) { !session.hasActivity }
            XCTAssertFalse(session.hasActivity)
        }
    }

    private func loseOutput(_ session: LoomAudioSession) {
        (session.engine.driver as? LoomAudioMixer)?.deviceLost()
    }

    func testALostOutputKeepsAOneShotOnlyWhileItWaits() {
        withSlowOutput { output, session in
            session.play(tone("shot", seconds: 0.5))
            session.play(tone("engine"), key: "engine", loop: true)
            session.playMusic(tone("song"), fade: 0)
            pass(0.3)
            loseOutput(session)
            output.isRendering = true
            pass(2) { playing(session).count == 3 }
            XCTAssertEqual(playing(session), ["shot", "engine", "song"])
            loseOutput(session)
            pass(0.1)
            XCTAssertEqual(playing(session), ["engine", "song"])
        }
    }

    func testALostOutputDoesNotExtendTheWaitOfAOneShot() {
        withSlowOutput { _, session in
            session.play(tone("shot", seconds: 0.1))
            pass(1.2)
            loseOutput(session)
            XCTAssertEqual(session.activeVoices, 1)
            pass(1.4) { session.engine.droppedStarts == 1 }
            XCTAssertEqual(session.engine.droppedStarts, 1)
        }
    }

    func testAPausedOrClosedSessionKeepsNoOneShotWhenTheOutputIsLost() {
        for close in [false, true] {
            withSlowOutput { output, session in
                session.play(tone("shot", seconds: 0.5))
                pass(0.1)
                if close { session.close() } else { session.setUserPaused(true) }
                loseOutput(session)
                session.setUserPaused(false)
                output.isRendering = true
                pass(0.2)
                XCTAssertEqual(playing(session), [])
                XCTAssertEqual(session.activeVoices, 0)
            }
        }
    }

    func testWithoutADeviceSoundsAreSilentAndLoopsStayWanted() {
        let live = LoomAudioEngine(offline: false, driver: LoomAudioMixer(offline: false))
        let session = LoomAudioSession(engine: live)
        XCTAssertFalse(session.play(tone()))
        XCTAssertFalse(live.isRunning)
        session.close()
    }
}
