#if LOOM_PLATFORM_SERVICES
import CLoomHost
import Foundation
import PlatformServices
import PlatformWindows
#if os(Windows)
import WinSDK
#endif

struct HostWindowControl {
    var observe: (@escaping (UInt64) -> Void, @escaping () -> Void) -> Void = { changed, ending in
        #if os(Windows)
        (WindowsHostApplication.changed, WindowsHostApplication.ending) = (changed, ending)
        loom_window_observe({ WindowsHostApplication.changed?($0) }, { WindowsHostApplication.ending?() })
        #endif
    }
    var watch: (UInt64) -> WindowsWindowWatch? = { handle in
        #if os(Windows)
        return HWND(bitPattern: UInt(handle)).flatMap { WindowsWindowWatch(window: $0) }
        #else
        return nil
        #endif
    }
    var refresh: (UInt64) -> Void = { handle in
        #if os(Windows)
        SendMessageW(HWND(bitPattern: UInt(handle)), UINT(WM_DWMCOMPOSITIONCHANGED), 0, 0)
        #endif
    }
    var activate: (UInt64) -> Bool = { handle in
        #if os(Windows)
        if let window = HWND(bitPattern: UInt(handle)), !IsWindowEnabled(window) {
            if IsIconic(window) { ShowWindow(window, SW_RESTORE) }
            return SetForegroundWindow(GetLastActivePopup(window))
        }
        #endif
        loom_host_activate()
        return true
    }
    var hide: () -> Void = loom_host_hide
    var quit: () -> Void = {
        loom_host_quit()
        loom_host_signal()
    }
}

final class WindowsHostApplication: WindowsWindowWatchHost {
    fileprivate static var changed: ((UInt64) -> Void)?
    fileprivate static var ending: (() -> Void)?

    private final class Window: WindowsParentWindow {
        let windowHandle: UInt64
        let watch: WindowsWindowWatch

        init(handle: UInt64, watch: WindowsWindowWatch) {
            windowHandle = handle
            self.watch = watch
        }

        func observeClose(_ handler: @escaping () -> Void) -> PlatformObservation {
            let observation = watch.observe([.close]) { _ in handler() }
            return PlatformBlockObservation { Thread.isMainThread ? observation.cancel() : DispatchQueue.main.async(execute: observation.cancel) }
        }
    }

    private let base: PlatformApplication
    private let make: () -> PlatformStatusItem?
    private let appearance: WindowsAppearanceCenter?
    private let taskbar: Taskbar?
    private let control: HostWindowControl
    private var loop: (() -> Void)?
    private var window: Window?
    private var following: PlatformObservation?
    private weak var application: WindowsApplication?
    private var isHiding = false

    init(base: PlatformApplication, makeStatusItem: (() -> PlatformStatusItem?)?, appearance: WindowsAppearanceCenter?, taskbar: Taskbar?,
         control: HostWindowControl = HostWindowControl()) {
        self.base = base
        self.appearance = appearance
        self.taskbar = taskbar
        self.control = control
        make = makeStatusItem ?? base.makeStatusItem
        taskbar?.badge.update(base.dockBadgeLabel)
    }

    func run(_ application: WindowsApplication, _ loop: @escaping () -> Bool) -> Bool {
        var finished = false
        self.loop = { finished = loop() }
        application.run()
        self.loop = nil
        return finished
    }

    func run(_ application: WindowsApplication) {
        self.application = application
        control.observe({ [weak self] in self?.show($0) }, { [weak self] in self?.application?.sessionWillEnd() })
        loop?()
        self.application = nil
        following = nil
        window = nil
    }

    private func show(_ handle: UInt64) {
        if window?.windowHandle == handle { return control.refresh(handle) }
        guard application != nil, let watch = control.watch(handle) else { return }
        window = Window(handle: handle, watch: watch)
        following = watch.observe(PlatformWindowEvent.allCases) { [weak self] in self?.follow($0) }
        follow(watch.state.isVisible ? .occlusion : .focus)
    }

    private func follow(_ event: PlatformWindowEvent) {
        guard event != .close, let state = window?.watch.state else {
            window = nil
            return
        }
        if event == .minimization, !state.isMinimized { isHiding = false }
        application?.update(active: state.isKey, hidden: isHiding && state.isMinimized)
        if event == .occlusion { application?.occlusionChanged() }
        loom_host_signal()
    }

    func activate(force: Bool) -> Bool {
        if window?.watch.state.isMinimized != true { isHiding = false }
        return control.activate(window?.windowHandle ?? 0) && window != nil
    }
    func focus(_ window: AnyObject) {
        if window === self.window { _ = activate(force: true) }
    }
    func hide() {
        isHiding = true
        control.hide()
        follow(.focus)
    }
    func quit() { control.quit() }
    func flashTaskbar(_ flash: WindowsTaskbarFlash) { taskbar?.flash(flash) }

    var windows: [AnyObject] { window.map { [$0] } ?? [] }
    func windowWatch(for window: AnyObject) -> WindowsWindowWatch? { window === self.window ? self.window?.watch : nil }

    func makeStatusItem() -> PlatformStatusItem? { make() }
    var effectiveAppearance: PlatformAppearance { appearance?.effectiveAppearance ?? base.effectiveAppearance }
    var accentColor: PlatformDeviceRGBA? { appearance.map(\.accentColor) ?? base.accentColor }
    func observeAppearance(_ handler: @escaping () -> Void) -> PlatformObservation { appearance?.observeAppearance(handler) ?? base.observeAppearance(handler) }

    var badge: String? {
        get { base.dockBadgeLabel }
        set {
            base.dockBadgeLabel = newValue
            taskbar?.badge.update(newValue)
        }
    }
    var icon: PlatformApplicationIcon? {
        get { base.icon }
        set { base.icon = newValue }
    }
    var isRightToLeft: Bool { base.isRightToLeft }
    var deviceModelName: String { base.deviceModelName }
    func dispatchModalEvent(for window: AnyObject) -> Bool { false }
    func sendAction(named name: String, from sender: AnyObject?) -> Bool { base.sendAction(named: name, from: sender) }
    func setActivationPolicy(_ policy: PlatformActivationPolicy) { base.setActivationPolicy(policy) }
    func windowHit(at point: CGPoint) -> PlatformWindowHit? { base.windowHit(at: point) }
    func competingWindow(excluding window: AnyObject?) -> PlatformWindow? { base.competingWindow(excluding: window) }
    func relaunchAfterExit() throws { try base.relaunchAfterExit() }
    func systemColor(_ color: PlatformSystemColor, appearance: PlatformAppearance) -> PlatformColor { base.systemColor(color, appearance: appearance) }
}
#endif
