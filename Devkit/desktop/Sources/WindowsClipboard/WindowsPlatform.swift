#if LOOM_PLATFORM_SERVICES
import CLoomHost
import Foundation
import HostInput
#if os(Windows)
import IsolatedProcess
#endif
import PlatformServices
import PlatformWindows

public final class WindowsPlatform: PlatformServicing {
    #if os(Windows)
    private static var idle: WindowsIdleTime?
    #endif
    private let base: PlatformServicing
    private let host: WindowsHostApplication?
    public let notifications: PlatformNotifications
    public let pasteboard: PlatformPasteboard
    public let screens: PlatformScreens
    public let captureProtection: PlatformCaptureProtection
    public let workspace: PlatformWorkspace
    public let filePanels: PlatformFilePanels
    public let sharing: PlatformSharing
    public let mediaControls: PlatformMediaControls
    public let input: PlatformInput
    public let network: PlatformNetwork
    public let power: PlatformPower
    public let memoryPressure: PlatformMemoryPressure
    public let application: PlatformApplication
    public let sounds: PlatformSounds
    public let processUsage: PlatformProcessUsage
    public let accessibility: PlatformAccessibility
    public let secrets: PlatformSecrets
    public let cursor: PlatformCursor
    public var haptics: PlatformHaptics { base.haptics }
    public var glass: PlatformGlassFactory { base.glass }
    public var mapSnapshots: PlatformMapSnapshots { base.mapSnapshots }
    public let capturePermissions: PlatformCapturePermissions
    #if os(Windows)
    private let devices = WindowsCaptureDevices()
    public var captureDevices: PlatformCaptureDevices { devices }

    public func makeCameraSession(uniqueID: String) -> PlatformCameraSession? {
        devices.makeCameraSession(uniqueID: uniqueID, permissions: capturePermissions, host: HostCapture())
    }
    #endif
    public let location: PlatformLocation
    public var userVerification: PlatformUserVerification { base.userVerification }
    public var fonts: PlatformFonts { base.fonts }
    public var formulaFonts: PlatformFormulaFonts { base.formulaFonts }
    public var compositor: PlatformCompositor { base.compositor }
    public var geocoder: PlatformGeocoder { base.geocoder }
    public var biometricsAvailable: Bool { base.biometricsAvailable }
    public var passkeys: PlatformPasskeys { base.passkeys }

    init(_ owner: ClipboardOwner, notifications: PlatformNotifications? = nil, idle: (() -> TimeInterval)? = nil, tray: TrayOwner? = nil, appearance: WindowsAppearanceCenter? = nil, taskbar: Taskbar? = nil,
         secrets: PlatformSecrets? = nil, keyboard: WindowsKeyboardLanguages? = nil) {
        base = Platform.current
        self.secrets = secrets ?? base.secrets
        self.notifications = notifications ?? base.notifications
        input = idle.map { [base] in
            HostInput(base: base.input, idle: $0, languages: { keyboard.map { ($0.keyboardLanguages, $0.keyboardLanguage) } },
                      selectionDidChange: keyboard?.keyboardSelectionDidChange)
        } ?? base.input
        let items = tray.map { StatusItems(owner: $0, title: ProcessInfo.processInfo.processName) }
        host = items == nil && appearance == nil && taskbar == nil ? nil
            : WindowsHostApplication(base: base.application, makeStatusItem: items?.make, appearance: appearance, taskbar: taskbar)
        application = host.map { WindowsApplication(host: $0) } ?? base.application
        accessibility = appearance.map { WindowsAccessibility(appearance: $0, assistive: UnwatchedAssistiveTechnology()) } ?? base.accessibility
        pasteboard = WindowsPasteboard(Clipboard(owner))
        #if os(Windows)
        workspace = WindowsWorkspace(shell: HostShell(), events: WindowsSessionEvents(bus: HostSessionEvents(), deliver: Self.onMain),
                                     base: base.workspace, fileIcons: HostFileIcons(), processShell: HostProcessShell(),
                                     thumbnails: WindowsFileThumbnails(shell: HostFileThumbnails()), deliver: Self.onMain)
        screens = WindowsScreens()
        captureProtection = WindowsCaptureProtection(build: ProcessInfo.processInfo.operatingSystemVersion.patchVersion) { loom_shield_window(UInt64($0), $1) }
        filePanels = WindowsFilePanels(driver: HostFileDialogs(), deliver: Self.onMain)
        sharing = WindowsSharing(transport: HostShare())
        mediaControls = WindowsMediaControls(host: HostMediaControls())
        network = WindowsNetwork(source: HostNetwork())
        power = WindowsPower(source: HostPower())
        memoryPressure = WindowsMemoryPressure(source: HostMemory(), schedule: HostMemory.repeating)
        capturePermissions = WindowsCapturePermissions(host: HostCapture(), deliver: Self.onMain)
        location = WindowsLocation(host: HostLocation(), onMain: Self.onMain)
        processUsage = WindowsProcessUsage(times: HostProcessUsage.times, privateBytes: HostProcessUsage.privateBytes)
        let feedback = WindowsFeedback(cursorHost: HostSounds(), soundHost: HostSounds())
        sounds = feedback
        cursor = HostCursor(over: feedback)
        #else
        workspace = base.workspace
        screens = base.screens
        captureProtection = base.captureProtection
        filePanels = base.filePanels
        sharing = base.sharing
        mediaControls = base.mediaControls
        network = base.network
        power = base.power
        memoryPressure = base.memoryPressure
        capturePermissions = base.capturePermissions
        location = base.location
        sounds = base.sounds
        processUsage = base.processUsage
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

    public func pasteboard(named name: String) -> PlatformPasteboard { base.pasteboard(named: name) }
    public func distanceString(meters: Double) -> String { base.distanceString(meters: meters) }
    public func isolatedService(_ helper: IsolatedHelper) -> IsolatedService { base.isolatedService(helper) }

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

    public static var describeUnread: (Int32) -> String = { "\($0) unread" }

    public static func install(app: String = "org.telegram.loom.desktop", name: String = "LoomDesktop") {
        ProcessIsolatedBackend.install()
        let idle = systemIdleTime()
        WindowsPlatform.idle = idle
        loom_input_observe { WindowsPlatform.idle?.inputReceived() }
        let notifications = HostToastBus.connect(app: app, name: name).map { WindowsNotificationCenter(bus: $0, deliver: onMain) }
        let platform = WindowsPlatform(NativeOwner(), notifications: notifications, idle: { idle.current }, tray: NativeTray.shared,
                                       appearance: WindowsAppearanceCenter(source: HostAppearance(), deliver: onMain),
                                       taskbar: .host(describeUnread: { describeUnread($0) }), secrets: secrets(app: app),
                                       keyboard: HostKeyboard.connect())
        Platform.install(platform)
        (platform.screens as? WindowsScreens)?.follow()
    }
    #endif
}
#endif
