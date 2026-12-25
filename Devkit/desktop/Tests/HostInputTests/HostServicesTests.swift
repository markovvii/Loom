import Foundation
import HostInput
import PlatformServices
import XCTest

private protocol ProgramServices: HostServices {}

private extension ProgramServices {
    var workspace: PlatformWorkspace { base.workspace }
    var accessibility: PlatformAccessibility { base.accessibility }
    var pasteboard: PlatformPasteboard { base.pasteboard }
    var screens: PlatformScreens { base.screens }
    var cursor: PlatformCursor { base.cursor }
    var sounds: PlatformSounds { base.sounds }
    var notifications: PlatformNotifications { base.notifications }
    var filePanels: PlatformFilePanels { base.filePanels }
    var mediaControls: PlatformMediaControls { base.mediaControls }
    var capturePermissions: PlatformCapturePermissions { base.capturePermissions }
    var location: PlatformLocation { base.location }
    var userVerification: PlatformUserVerification { base.userVerification }
    var application: PlatformApplication { base.application }
    var input: PlatformInput { base.input }
}

final class HostServicesTests: XCTestCase {
    private final class Program: ProgramServices {
        let base: PlatformServicing
        init(over base: PlatformServicing) { self.base = base }
    }

    private final class Films: ProgramServices, PlatformMediaDecoding {
        let base = Platform.headless()
        var mediaEditing: PlatformMediaEditing? {
            PortableMediaEditing(decoder: self, pictures: pictures, samples: PlatformMediaSampleMaker(picture: { _, _ in self }, sound: { _, _, _, _ in self }), openMovie: { _, _ in nil })
        }

        func contents(of url: URL) -> PlatformMediaContents? {
            guard let start = PlatformVideoTime(seconds: 0, timescale: 600), let duration = PlatformVideoTime(seconds: 2, timescale: 600),
                  let sound = PlatformMediaContents.Sound(start: start, duration: duration, sampleRate: 48_000, channels: 2) else { return nil }
            return PlatformMediaContents(duration: duration, picture: nil, sounds: [sound], title: url.lastPathComponent)
        }

        func openPictures(of url: URL) -> PlatformMediaPictureReader? { nil }
        func openSound(of url: URL, index: Int) -> PlatformMediaSoundReader? { nil }
    }

    private final class Protection: PlatformCaptureProtection {
        func setProtected(_ enabled: Bool, for target: PlatformCaptureTarget) -> Bool { enabled }
    }

    func testAWindowKeepsTheServicesOfTheProgram() {
        let audio = HeadlessAudio(), speech = HeadlessSpeech(), protection = Protection()
        let window: PlatformServicing = Program(over: Platform.headless(speech: speech, audio: audio, captureProtection: protection))
        XCTAssertTrue(window.audio === audio)
        XCTAssertTrue(window.speech === speech)
        XCTAssertTrue(window.captureProtection.setProtected(true, for: .window(1)))
        XCTAssertNotNil(window.makeAACEncoder(PlatformAACEncoderConfiguration(outputSampleRate: 48_000, outputChannels: 2, bitRate: 128_000)))
    }

    func testTheProgramEditsFilmsInItsWindow() {
        let window: PlatformServicing = Program(over: Films())
        XCTAssertEqual(window.mediaEditing?.inspect(url: URL(fileURLWithPath: "/film.mp4"))?.title, "film.mp4")
        let plain: PlatformServicing = Program(over: Platform.headless())
        XCTAssertNil(plain.mediaEditing)
    }
}
