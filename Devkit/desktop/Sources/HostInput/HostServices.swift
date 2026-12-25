import Foundation
import PlatformServices

public protocol HostServices: PlatformServicing {
    var base: PlatformServicing { get }
}

public extension HostServices {
    var haptics: PlatformHaptics { base.haptics }
    var sharing: PlatformSharing { base.sharing }
    var glass: PlatformGlassFactory { base.glass }
    var compositor: PlatformCompositor { base.compositor }
    var mapSnapshots: PlatformMapSnapshots { base.mapSnapshots }
    var geocoder: PlatformGeocoder { base.geocoder }
    var passkeys: PlatformPasskeys { base.passkeys }
    var fonts: PlatformFonts { base.fonts }
    var formulaFonts: PlatformFormulaFonts { base.formulaFonts }
    var textStyles: PlatformTextStyles { base.textStyles }
    var pictures: PlatformPictures { base.pictures }
    var languageRecognition: PlatformLanguageRecognition { base.languageRecognition }
    var qrCodes: PlatformQRCodeReading { base.qrCodes }
    var captureProtection: PlatformCaptureProtection { base.captureProtection }
    var searchIndex: PlatformSearchIndex { base.searchIndex }
    var systemProxy: PlatformSystemProxy { base.systemProxy }
    var store: PlatformStore? { base.store }
    var modelPreview: PlatformModelPreview? { base.modelPreview }
    var codeSigning: PlatformCodeSigning { base.codeSigning }
    var blockCipher: PlatformBlockCipher? { base.blockCipher }
    func pasteboard(named name: String) -> PlatformPasteboard { base.pasteboard(named: name) }
    func isolatedService(_ helper: IsolatedHelper) -> IsolatedService { base.isolatedService(helper) }
    func distanceString(meters: Double) -> String { base.distanceString(meters: meters) }
    func displayClock(display: UInt32?, frame: @escaping (Double) -> Void) -> PlatformDisplayClock? { base.displayClock(display: display, frame: frame) }

    var audio: PlatformAudio { base.audio }
    var speech: PlatformSpeech { base.speech }
    var callSound: PlatformCallSound { base.callSound }
    func makeAACEncoder(_ configuration: PlatformAACEncoderConfiguration) -> PlatformAACEncoder? { base.makeAACEncoder(configuration) }

    var videoMedia: PlatformVideoMedia? { base.videoMedia }
    var mediaEditing: PlatformMediaEditing? { base.mediaEditing }
    var videoMessageMovies: PlatformVideoMessageMovies? { base.videoMessageMovies }
    var sampleBuffers: (any PlatformSampleBuffers)? { base.sampleBuffers }
    func sampleVideoLayer(_ nativeLayer: AnyObject) -> PlatformSampleVideoLayer? { base.sampleVideoLayer(nativeLayer) }
    func makeSampleSynchronizer(videoDisplay: AnyObject?) -> (any PlatformSampleSynchronizer)? { base.makeSampleSynchronizer(videoDisplay: videoDisplay) }
    func makeH264Encoder(_ configuration: PlatformH264EncoderConfiguration) -> PlatformH264Encoder? { base.makeH264Encoder(configuration) }
    func makeVideoFileExport(_ request: PlatformVideoFileExportRequest) -> PlatformVideoFileExport? { base.makeVideoFileExport(request) }
    func makeVideoEditSession(url: URL) -> PlatformVideoEditSession? { base.makeVideoEditSession(url: url) }
    func makeMediaPlayer() -> PlatformMediaPlayer? { base.makeMediaPlayer() }
    func makeLoopingVideoPlayer(url: URL, range: PlatformMediaRange?) -> PlatformLoopingVideoPlayer? { base.makeLoopingVideoPlayer(url: url, range: range) }
    func makeExternalVideoPlayer() -> PlatformExternalVideoPlayer? { base.makeExternalVideoPlayer() }
    func cameraVideoRecorder(queue: DispatchQueue) -> PlatformCameraVideoRecorder? { base.cameraVideoRecorder(queue: queue) }
    func makeStoryCamera() -> PlatformStoryCamera? { base.makeStoryCamera() }
}
