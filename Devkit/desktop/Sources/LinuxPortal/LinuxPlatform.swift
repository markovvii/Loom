import CLoomHost
import Foundation
import HostInput
import PlatformLinux
import PlatformServices

public final class LinuxPlatform: PlatformServicing {
    private static var idle: LinuxIdleTime?
    private let base: PlatformServicing
    private let host: HostApplication
    private let linux: LinuxApplication
    public let filePanels: PlatformFilePanels
    public let notifications: PlatformNotifications
    public let workspace: PlatformWorkspace
    public let screens: PlatformScreens
    public let filePreviews: PlatformFilePreviews?
    public let input: PlatformInput
    public let mediaControls: PlatformMediaControls
    private let fallbackSearchIndex: PlatformSearchIndex
    private let searchLock = NSLock()
    private var search: GnomeSearchProvider?
    public var searchIndex: PlatformSearchIndex { searchLock.withLock { search ?? fallbackSearchIndex } }
    public let location: PlatformLocation
    public let network: PlatformNetwork
    public var application: PlatformApplication { linux }
    public let capturePermissions: PlatformCapturePermissions
    private let devices = LinuxCaptureDevices()
    private let camera: HostCamera
    public var captureDevices: PlatformCaptureDevices { devices }
    public let accessibility: PlatformAccessibility
    public let sounds: PlatformSounds
    public let secrets: PlatformSecrets
    public let processUsage: PlatformProcessUsage = LinuxProcessUsage()
    public let memoryPressure: PlatformMemoryPressure
    public let power: PlatformPower = LinuxPower(bus: HostPowerBus.shared)
    public let pasteboard: PlatformPasteboard
    public let cursor: PlatformCursor
    public var haptics: PlatformHaptics { base.haptics }
    public var sharing: PlatformSharing { base.sharing }
    public var glass: PlatformGlassFactory { base.glass }
    public var mapSnapshots: PlatformMapSnapshots { base.mapSnapshots }
    public var userVerification: PlatformUserVerification { base.userVerification }
    public var fonts: PlatformFonts { base.fonts }
    public var formulaFonts: PlatformFormulaFonts { base.formulaFonts }
    public var compositor: PlatformCompositor { base.compositor }
    public var geocoder: PlatformGeocoder { base.geocoder }
    public var biometricsAvailable: Bool { base.biometricsAvailable }
    public var passkeys: PlatformPasskeys { base.passkeys }

    init(portal: (PortalBus & PortalWorkspaceBus & PortalLocationBus & PortalInhibitBus & PortalCameraBus & PortalAppearanceBus & PortalMemoryBus & PortalNetworkBus)?, notifications: DesktopNotificationBus?, monitors: LinuxDisplaySource?, idle: LinuxIdleTime, media: HostMediaBus? = nil, status: StatusNotifierBus? = nil, launcher: LinuxLauncherBadge? = nil, sounds: HostSounds? = nil, secrets: SecretServiceBus? = nil, keyboard: HostKeyboard? = nil, previewer: LinuxPreviewerBus? = nil, clipboard: DesktopClipboardBus? = nil, control: HostWindowControl = HostWindowControl()) {
        base = Platform.current
        cursor = HostCursor(over: base.cursor)
        pasteboard = clipboard.map { DesktopPasteboard(bus: $0, encodePNG: HostClipboardBus.png, schedule: HostMainQueue.async) } ?? base.pasteboard
        workspace = portal.map { [base] in PortalWorkspace(bus: $0, base: base.workspace, processShell: HostPrograms(), deliver: HostMainQueue.async) } ?? base.workspace
        filePreviews = previewer.map { [workspace] in LinuxFilePreviews(bus: $0, workspace: workspace, deliver: HostMainQueue.async) } ?? base.filePreviews
        filePanels = portal.map { PortalFilePanels(bus: $0) } ?? base.filePanels
        location = portal.map { PortalLocation(bus: $0) } ?? base.location
        network = portal.map { PortalNetwork(bus: $0) } ?? base.network
        capturePermissions = portal.map { PortalCapturePermissions(bus: $0) } ?? base.capturePermissions
        camera = HostCamera(portal: portal != nil)
        self.notifications = notifications.map { DesktopNotificationCenter(bus: $0) } ?? base.notifications
        screens = monitors.map { LinuxScreens(source: $0) } ?? base.screens
        input = HostInput(base: base.input, idle: { idle.current }, languages: keyboard?.languages ?? { nil })
        mediaControls = media?.makeControls() ?? base.mediaControls
        fallbackSearchIndex = (base as? LinuxPlatform)?.fallbackSearchIndex ?? base.searchIndex
        memoryPressure = HostMemoryPressure(LinuxMemoryPressure(bus: portal))
        let appearance = portal.map { PortalAppearance(bus: $0) }
        accessibility = appearance.map { LinuxAccessibility(source: PortalAccessibilitySource(appearance: $0), deliver: { $0() }) } ?? base.accessibility
        self.sounds = sounds.map { LinuxFeedback(cursorHost: $0, soundHost: $0) } ?? base.sounds
        self.secrets = secrets.map { SecretServiceSecrets(bus: $0) } ?? base.secrets
        host = HostApplication(base: base.application, status: status, appearance: appearance, control: control)
        linux = LinuxApplication(host: host, launcher: launcher, displayAwake: portal.map { PortalDisplayAwake(bus: $0) })
    }

    public static func run(_ loop: @escaping () -> Bool) -> Bool {
        guard let platform = Platform.current as? LinuxPlatform else { return loop() }
        return platform.host.run(platform.linux, loop)
    }

    public func makeCameraSession(uniqueID: String) -> PlatformCameraSession? {
        devices.makeCameraSession(uniqueID: uniqueID, permissions: capturePermissions, host: camera)
    }

    public func pasteboard(named name: String) -> PlatformPasteboard { base.pasteboard(named: name) }
    public func isolatedService(_ helper: IsolatedHelper) -> IsolatedService { base.isolatedService(helper) }
    public func distanceString(meters: Double) -> String { base.distanceString(meters: meters) }

    public static func copyThroughPasteboard() -> ((String) -> Bool)? {
        guard let board = Platform.current.pasteboard as? DesktopPasteboard else { return nil }
        return { board.copy($0) }
    }

    static func isWaylandSession(_ environment: [String: String]) -> Bool {
        environment["XDG_SESSION_TYPE"] == "wayland" || environment["WAYLAND_DISPLAY"]?.isEmpty == false
    }

    static func systemIdleTime(environment: [String: String] = ProcessInfo.processInfo.environment) -> LinuxIdleTime {
        LinuxIdleTime(isWaylandSession: isWaylandSession(environment), mutter: { UInt64(exactly: loom_idle_mutter()) }, screenSaver: { UInt32(exactly: loom_idle_screen_saver()) })
    }

    private func reconfigureSearch(_ endpoint: (busName: String, objectPath: String)?) -> Bool {
        var previous: GnomeSearchProvider?
        let changed = searchLock.withLock {
            guard endpoint != nil || search != nil else { return false }
            previous = search
            search = HostSearchBus.install(endpoint)
            return true
        }
        withExtendedLifetime(previous) {}
        return changed
    }

    @discardableResult public static func install(searchProvider: (busName: String, objectPath: String)? = nil) -> Bool {
        if let platform = Platform.current as? LinuxPlatform, platform.reconfigureSearch(searchProvider) { return true }
        let portal = HostPortalBus.connect()
        let notifications = HostNotificationBus.connect()
        let monitors = HostMonitors.connect()
        let media = HostMediaBus.connect()
        let status = HostStatusBus.connect()
        let launcher = HostLauncher.connect()
        let secrets = HostSecretBus.connect()
        let keyboard = HostKeyboard.connect()
        let previewer = HostPreviewer.connect()
        let clipboard = HostClipboardBus.connect()
        let idle = systemIdleTime()
        loom_host_identify(HostLauncher.applicationID())
        LinuxPlatform.idle = idle
        loom_input_observe { LinuxPlatform.idle?.inputReceived() }
        let platform = LinuxPlatform(portal: portal, notifications: notifications, monitors: monitors, idle: idle, media: media, status: status, launcher: launcher, sounds: HostSounds(), secrets: secrets, keyboard: keyboard, previewer: previewer, clipboard: clipboard)
        platform.search = HostSearchBus.install(searchProvider)
        Platform.install(platform)
        return portal != nil || notifications != nil || monitors != nil || media != nil || status != nil || launcher != nil || secrets != nil || keyboard != nil || previewer != nil || clipboard != nil
    }
}
