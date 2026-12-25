#if LOOM_PLATFORM_SERVICES
import CLoomHost
import Foundation
import HostInput
#if os(Windows)
import IsolatedProcess
#endif
import PlatformServices
import PlatformWindows

public final class WindowsPlatform: HostServices {
    #if os(Windows)
    private static var idle: WindowsIdleTime?
    #endif
    public let base: PlatformServicing
    private let helpers: PlatformServicing
    private let host: WindowsHostApplication?
    public let notifications: PlatformNotifications
    public let pasteboard: PlatformPasteboard
    public let screens: PlatformScreens
    public let captureProtection: PlatformCaptureProtection
    public let workspace: PlatformWorkspace
    public let filePanels: PlatformFilePanels
    public let filePreviews: PlatformFilePreviews?
    public let sharing: PlatformSharing
    public let mediaControls: PlatformMediaControls
    public let input: PlatformInput
    public let network: PlatformNetwork
    public let power: PlatformPower
    public let memoryPressure: PlatformMemoryPressure
    public let application: PlatformApplication
    public let sounds: PlatformSounds
    public let speech: PlatformSpeech
    public let processUsage: PlatformProcessUsage
    public let accessibility: PlatformAccessibility
    public let secrets: PlatformSecrets
    public let cursor: PlatformCursor
    public let capturePermissions: PlatformCapturePermissions
    #if os(Windows)
    private let devices: WindowsCaptureDevices
    public static var makeCameraLayer: () -> PlatformVideoSurface = { HiddenPreview() }
    public var captureDevices: PlatformCaptureDevices { devices }

    public func makeCameraSession(uniqueID: String) -> PlatformCameraSession? {
        devices.makeCameraSession(uniqueID: uniqueID, permissions: capturePermissions, host: HostCapture())
    }

    public func makeStoryCamera() -> PlatformStoryCamera? {
        let layer = Self.makeCameraLayer()
        return PortableStoryCamera(previewLayer: layer, surface: layer, devices: devices, permissions: capturePermissions, makeSession: makeCameraSession,
                                   makePhoto: { [base] in CameraStill($0)?.jpeg(base) })
    }

    public func cameraVideoRecorder(queue: DispatchQueue) -> PlatformCameraVideoRecorder? {
        PortableCameraRecorder(queue: queue, makeWriter: HostMovieWriter.init)
    }

    public var videoMessageMovies: PlatformVideoMessageMovies? {
        PortableVideoMessageMovies(makeLayer: Self.makeCameraLayer, devices: devices, permissions: capturePermissions, makeSession: makeCameraSession,
                                   makeWriter: HostMovieWriter.init, join: HostMovieJoin.start)
    }

    public func makeMediaPlayer() -> PlatformMediaPlayer? { PortableMediaPlayer(surface: Self.makeCameraLayer()) { HostFilm($0, $1, $2, $3) } }
    public func makeLoopingVideoPlayer(url: URL, range: PlatformMediaRange?) -> PlatformLoopingVideoPlayer? {
        PortableLoopingVideoPlayer(url: url, range: range, surface: Self.makeCameraLayer()) { HostFilm($0, $1, $2, $3) }
    }

    public func makeVideoEncoder(_ configuration: PlatformVideoEncoderConfiguration) -> PlatformVideoEncoder? { HostVideoEncoder(configuration) }
    public func makeVideoEditSession(url: URL) -> PlatformVideoEditSession? { HostVideoEditSession(url) }
    public func makeVideoFileExport(_ request: PlatformVideoFileExportRequest) -> PlatformVideoFileExport? { HostVideoFileExport(request) }

    public func makeAACEncoder(_ configuration: PlatformAACEncoderConfiguration) -> PlatformAACEncoder? {
        WindowsAACEncoder(configuration: configuration, open: HostAACSession.init)
    }

    public func makeH264Encoder(_ configuration: PlatformH264EncoderConfiguration) -> PlatformH264Encoder? {
        WindowsH264Encoder(configuration: configuration, open: HostH264Session.init)
    }
    #endif
    public let location: PlatformLocation
    public let userVerification: PlatformUserVerification
    public let webViews: PlatformWebViews?
    #if os(Windows)
    public var biometricsAvailable: Bool { userVerification.biometry.isAvailable }
    #else
    public var biometricsAvailable: Bool { base.biometricsAvailable }
    #endif
    public let passkeys: PlatformPasskeys

    init(_ owner: ClipboardOwner, notifications: PlatformNotifications? = nil, idle: (() -> TimeInterval)? = nil, tray: TrayOwner? = nil, appearance: WindowsAppearanceCenter? = nil, taskbar: Taskbar? = nil,
         secrets: PlatformSecrets? = nil, webViews: PlatformWebViews? = nil, keyboard: WindowsKeyboardLanguages? = nil, shortcuts: DesktopShortcutMonitor? = nil, assistive: WindowsAssistiveSource? = nil,
         filePreviews: WindowsFilePreviewBus? = nil, links: WindowsLinkHandler? = nil, microphone: WindowsMicrophoneHost? = nil, address: @escaping () -> Data? = { nil },
         base: PlatformServicing = Platform.current, isolatedHelpers: IsolatedBackend? = nil) {
        self.base = base
        helpers = isolatedHelpers.map { Platform.headless(isolatedHelpers: $0) } ?? base
        self.secrets = secrets ?? base.secrets
        self.webViews = webViews ?? base.webViews
        self.notifications = notifications ?? base.notifications
        input = idle.map { [base] in
            HostInput(base: base.input, idle: $0, languages: { keyboard.map { ($0.keyboardLanguages, $0.keyboardLanguage) } },
                      selectionDidChange: keyboard?.keyboardSelectionDidChange, shortcuts: shortcuts)
        } ?? base.input
        let items = tray.map { StatusItems(owner: $0, title: ProcessInfo.processInfo.processName) }
        let appHost = items == nil && appearance == nil && taskbar == nil ? nil
            : WindowsHostApplication(base: base.application, makeStatusItem: items?.make, appearance: appearance, taskbar: taskbar)
        host = appHost
        application = appHost.map { WindowsApplication(host: $0) } ?? base.application
        accessibility = appearance.map {
            let source = assistive ?? HostAssistive(window: { [weak appHost] in appHost?.activeWindowHandle ?? 0 })
            #if os(Windows)
            return WindowsAccessibility(appearance: $0, assistive: source, deliver: Self.onMain)
            #else
            return WindowsAccessibility(appearance: $0, assistive: source)
            #endif
        } ?? base.accessibility
        pasteboard = WindowsPasteboard(Clipboard(owner))
        #if os(Windows)
        devices = WindowsCaptureDevices(microphone: microphone ?? HostMicrophone())
        let shell = WindowsWorkspace(shell: HostShell(), events: WindowsSessionEvents(bus: HostSessionEvents(), deliver: Self.onMain),
                                     base: base.workspace, fileIcons: HostFileIcons(), processShell: HostProcessShell(),
                                     thumbnails: WindowsFileThumbnails(shell: HostFileThumbnails()), deliver: Self.onMain)
        shell.linkHandler = links
        workspace = shell
        screens = WindowsScreens()
        captureProtection = WindowsCaptureProtection(build: ProcessInfo.processInfo.operatingSystemVersion.patchVersion) { loom_shield_window(UInt64($0), $1) }
        filePanels = WindowsFilePanels(driver: HostFileDialogs(), deliver: Self.onMain)
        let previewBus = filePreviews ?? HostFilePreviews(window: { [weak appHost] in appHost?.activeWindowHandle ?? 0 })
        self.filePreviews = WindowsFilePreviews(bus: previewBus, workspace: workspace, deliver: Self.onMain)
        sharing = DesktopSharing(transport: HostShare())
        mediaControls = WindowsMediaControls(host: HostMediaControls())
        network = WindowsNetwork(source: HostNetwork(), address: address)
        power = WindowsPower(source: HostPower())
        memoryPressure = WindowsMemoryPressure(source: HostMemory(), schedule: HostMemory.repeating)
        capturePermissions = WindowsCapturePermissions(host: HostCapture(), deliver: Self.onMain)
        location = WindowsLocation(host: HostLocation(), onMain: Self.onMain)
        processUsage = WindowsProcessUsage(times: HostProcessUsage.times, privateBytes: HostProcessUsage.privateBytes)
        let feedback = WindowsFeedback(cursorHost: HostSounds(), soundHost: HostSounds())
        sounds = feedback
        speech = WindowsSpeech(host: HostSpeech(), onMain: Self.onMain)
        userVerification = WindowsUserVerification(host: HostHello(window: { [weak appHost] in appHost?.activeWindowHandle ?? 0 }), onMain: Self.onMain)
        passkeys = WindowsPasskeys(host: HostPasskeys(window: { [weak appHost] in appHost?.activeWindowHandle ?? 0 }), onMain: Self.onMain)
        cursor = HostCursor(over: feedback)
        #else
        workspace = base.workspace
        screens = base.screens
        captureProtection = base.captureProtection
        filePanels = base.filePanels
        self.filePreviews = filePreviews.map { [workspace] in WindowsFilePreviews(bus: $0, workspace: workspace) } ?? base.filePreviews
        sharing = base.sharing
        mediaControls = base.mediaControls
        network = base.network
        power = base.power
        memoryPressure = base.memoryPressure
        capturePermissions = base.capturePermissions
        location = base.location
        sounds = base.sounds
        speech = base.speech
        userVerification = base.userVerification
        processUsage = base.processUsage
        passkeys = base.passkeys
        cursor = HostCursor(over: base.cursor)
        #endif
    }

    public static func run(_ loop: @escaping () -> Bool) -> Bool {
        guard let platform = Platform.current as? WindowsPlatform, let application = platform.application as? WindowsApplication else { return loop() }
        return platform.host?.run(application, loop) ?? loop()
    }

    #if os(Windows)
    private static var drained = false

    public static func drain() {
        drained = false
        DispatchQueue.main.async { drained = true }
        for _ in 0..<16 where !drained { _ = RunLoop.main.run(mode: .default, before: .distantPast) }
        if !drained { loom_host_signal() }
    }

    static func onMain(_ work: @escaping () -> Void) {
        DispatchQueue.main.async(execute: work)
        loom_host_signal()
    }
    #endif

    public func isolatedService(_ helper: IsolatedHelper) -> IsolatedService { helpers.isolatedService(helper) }

    public static func copy(_ text: String) -> Bool {
        let board = Platform.current.pasteboard
        if let native = board as? WindowsPasteboard { return native.copyText(text) }
        return board.copy(text)
    }

    #if os(Windows)
    static func systemIdleTime() -> WindowsIdleTime {
        WindowsIdleTime(lastInput: { UInt32(exactly: loom_idle_last_input()) }, ticks: { loom_idle_ticks() })
    }

    static func secrets(app: String) -> PlatformSecrets? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first.map {
            WindowsSecrets(folder: $0.appendingPathComponent(app).appendingPathComponent("Secrets"), protection: HostDataProtection())
        }
    }

    static func webViews(app: String) -> PlatformWebViews? {
        guard HostWebViews.isAvailable else { return nil }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first.map {
            WindowsWebViews(host: HostWebViews(folder: $0.appendingPathComponent(app).appendingPathComponent("Web")))
        }
    }

    public static var describeUnread: (Int32) -> String = { "\($0) unread" }

    public static func inputReceived() { idle?.inputReceived() }

    public static func install(app: String = "org.telegram.loom.desktop", name: String = "LoomDesktop", program: String? = nil,
                               microphone: WindowsMicrophoneHost? = nil, address: @escaping () -> Data? = { nil }) {
        let idle = systemIdleTime()
        WindowsPlatform.idle = idle
        loom_input_observe { WindowsPlatform.idle?.inputReceived() }
        let notifications = HostToastBus.connect(app: app, name: name).map { WindowsNotificationCenter(bus: $0, deliver: onMain) }
        let platform = WindowsPlatform(NativeOwner(), notifications: notifications, idle: { idle.current }, tray: NativeTray.shared,
                                       appearance: WindowsAppearanceCenter(source: HostAppearance(), deliver: onMain),
                                       taskbar: .host(describeUnread: { describeUnread($0) }), secrets: secrets(app: app), webViews: webViews(app: app),
                                       keyboard: HostKeyboard.connect(), shortcuts: WindowsGlobalShortcuts(host: HostShortcuts(), onMain: onMain),
                                       links: program.map { WindowsLinkHandler(executable: $0, registry: HostRegistry()) }, microphone: microphone, address: address,
                                       base: (Platform.current as? WindowsPlatform)?.base ?? Platform.current, isolatedHelpers: ProcessIsolatedBackend(directory: IsolatedHelper.programs))
        Platform.install(platform)
        (platform.screens as? WindowsScreens)?.follow()
    }
    #endif
}
#endif
