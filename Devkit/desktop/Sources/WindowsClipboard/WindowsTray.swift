#if LOOM_PLATFORM_SERVICES
import Foundation
import PlatformServices
import PlatformWindows

struct TrayEntry: Equatable {
    static let checked: UInt32 = 1
    static let disabled: UInt32 = 2
    static let separator: UInt32 = 4

    let depth: UInt32
    let command: UInt32
    let flags: UInt32
    let title: String
}

enum TrayNotice: Equatable {
    case activated(UInt32)
    case secondary(UInt32)
    case command(UInt32, UInt32)
    case taskbarCreated
    case shellLost
}

protocol TrayOwner: AnyObject {
    func observe(_ handler: @escaping (TrayNotice) -> Void) -> PlatformObservation?
    func add(id: UInt32, icon: String?, tooltip: String, entries: [TrayEntry]) -> Bool
    func modify(id: UInt32, icon: String?, tooltip: String, entries: [TrayEntry]) -> Bool
    func remove(id: UInt32)
}

final class WindowsTray: WindowsTrayTransport {
    static let maxID: UInt32 = 0xFFFF

    private let owner: TrayOwner
    private let lock = NSLock()
    private var handlers: [Int: (WindowsTrayEvent) -> Void] = [:]
    private var lastHandler = 0
    private var owned = Set<UInt32>()
    private var listening: PlatformObservation?

    var isListening: Bool { lock.withLock { listening != nil } }

    init(owner: TrayOwner) {
        self.owner = owner
    }

    deinit {
        for id in lock.withLock({ owned }) { owner.remove(id: id) }
        listening?.cancel()
    }

    func add(_ item: WindowsTrayIconDescriptor, reply: @escaping (Bool) -> Void) {
        guard item.id <= WindowsTray.maxID, listen() else { return reply(false) }
        lock.withLock { _ = owned.insert(item.id) }
        let accepted = owner.add(id: item.id, icon: item.iconName, tooltip: item.tooltip, entries: WindowsTray.entries(item.menu, commands: item.commands))
        if !accepted { lock.withLock { _ = owned.remove(item.id) } }
        reply(accepted)
    }

    func modify(_ item: WindowsTrayIconDescriptor) {
        guard lock.withLock({ owned.contains(item.id) }) else { return }
        _ = owner.modify(id: item.id, icon: item.iconName, tooltip: item.tooltip, entries: WindowsTray.entries(item.menu, commands: item.commands))
    }

    func remove(id: UInt32) {
        guard lock.withLock({ owned.remove(id) != nil }) else { return }
        owner.remove(id: id)
    }

    func observe(_ handler: @escaping (WindowsTrayEvent) -> Void) -> PlatformObservation {
        let id = lock.withLock {
            lastHandler += 1
            handlers[lastHandler] = handler
            return lastHandler
        }
        return PlatformBlockObservation { [weak self] in self?.lock.withLock { self?.handlers[id] = nil } }
    }

    static func entries(_ menu: [PlatformStatusMenuItem], commands: [WindowsTrayMenuCommand]) -> [TrayEntry] {
        var byItem: [String: UInt32] = [:]
        for command in commands where byItem[command.itemID] == nil { byItem[command.itemID] = command.commandID }
        var entries: [TrayEntry] = []
        func visit(_ items: [PlatformStatusMenuItem], depth: UInt32) {
            for item in items {
                var flags = item.isSeparator ? TrayEntry.separator : 0
                if item.isChecked, !item.isSeparator { flags |= TrayEntry.checked }
                if !item.isEnabled, !item.isSeparator { flags |= TrayEntry.disabled }
                entries.append(TrayEntry(depth: depth, command: item.isSeparator ? 0 : byItem[item.id] ?? 0, flags: flags, title: item.title))
                visit(item.children, depth: depth + 1)
            }
        }
        visit(menu, depth: 0)
        return entries
    }

    private func listen() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if listening != nil { return true }
        listening = owner.observe { [weak self] notice in self?.receive(notice) }
        return listening != nil
    }

    private func receive(_ notice: TrayNotice) {
        let event: WindowsTrayEvent
        switch notice {
        case let .activated(id):
            guard lock.withLock({ owned.contains(id) }) else { return }
            event = .activated
        case let .secondary(id):
            guard lock.withLock({ owned.contains(id) }) else { return }
            event = .secondaryActivated
        case let .command(id, command):
            guard lock.withLock({ owned.contains(id) }) else { return }
            event = .menuCommand(command)
        case .taskbarCreated:
            event = .taskbarCreated
        case .shellLost:
            event = .shellLost
        }
        for handler in lock.withLock({ Array(handlers.values) }) { handler(event) }
    }
}

final class StatusItems {
    private let lock = NSLock()
    private let owner: TrayOwner
    private let title: String
    private var next: UInt32 = 1

    init(owner: TrayOwner, title: String) {
        self.owner = owner
        self.title = title
    }

    func make() -> PlatformStatusItem? {
        let id = lock.withLock { () -> UInt32? in
            guard next <= WindowsTray.maxID else { return nil }
            defer { next += 1 }
            return next
        }
        return id.flatMap { id in
            let transport = WindowsTray(owner: owner)
            let item = WindowsStatusItem(transport: transport, id: id, title: title)
            return transport.isListening ? item : nil
        }
    }
}
#endif
