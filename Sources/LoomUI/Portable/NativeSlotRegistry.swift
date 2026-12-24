import Foundation
import LoomCore

public final class LoomNativeSlotRegistry {
    private final class Slot {
        let element: Element
        var control: LoomNativeControl?
        var host: LoomHost?
        var frame = CGRect.zero

        init(_ element: Element) { self.element = element }
    }

    private weak var parent: LoomHost?
    private let factory: LoomNativeControlFactory
    private let attach: (LoomHost, LoomHost) -> Void
    private let onChange: (Element, Value) -> Void
    private var slots: [ObjectIdentifier: Slot] = [:]
    private var owners: [ObjectIdentifier: Slot] = [:]

    public init(host: LoomHost, factory: @escaping LoomNativeControlFactory,
                attach: @escaping (_ parent: LoomHost, _ child: LoomHost) -> Void,
                onChange: @escaping (Element, Value) -> Void) {
        parent = host
        self.factory = factory
        self.attach = attach
        self.onChange = onChange
    }

    deinit {
        for slot in slots.values { slot.host?.removeFromSuperview() }
    }

    @discardableResult
    public func mount(_ element: Element, frame: CGRect, theme: LoomTheme, animated: Bool = false) -> LoomNativeControl? {
        guard let parent else { return nil }
        let id = ObjectIdentifier(element)
        let existing = slots[id]
        let slot = existing ?? Slot(element)
        slot.frame = frame
        if existing == nil {
            slots[id] = slot
            slot.control = factory(element) { [weak self, weak slot] value in
                guard let self, let slot, self.slots[id] === slot else { return }
                self.onChange(slot.element, value)
            }
            if slot.control == nil, slots[id] === slot { slots.removeValue(forKey: id) }
        }
        guard let control = slot.control, synchronizeHost(of: slot, id: id, in: parent) else { return nil }
        control.update(element, theme: theme, animated: existing != nil && animated)
        guard synchronizeHost(of: slot, id: id, in: parent), let host = slot.host else { return nil }
        let requested = slot.frame
        let placement = control.frame(for: requested)
        guard slots[id] === slot, slot.host === host, control.mountHost === host else { return nil }
        guard slot.frame == requested else { return control }
        if let framed = control as? LoomHostFramedControl {
            framed.slotChanged(placement)
        } else if host.frame != placement {
            host.frame = placement
        }
        return slots[id] === slot && slot.host === host && control.mountHost === host ? control : nil
    }

    private func synchronizeHost(of slot: Slot, id: ObjectIdentifier, in parent: LoomHost) -> Bool {
        guard slots[id] === slot, let control = slot.control else { return false }
        if slot.host !== control.mountHost {
            detach(slot)
            guard slots[id] === slot else { return false }
            if slot.host == nil {
                let host = control.mountHost
                let key = ObjectIdentifier(host)
                owners.updateValue(slot, forKey: key)?.host = nil
                slot.host = host
                attach(parent, host)
                if owners[key] == nil { host.removeFromSuperview() }
            }
        }
        return slots[id] === slot && slot.host === control.mountHost
    }

    public func unmount(_ element: Element) {
        if let slot = slots.removeValue(forKey: ObjectIdentifier(element)) { detach(slot) }
    }

    private func detach(_ slot: Slot) {
        guard let host = slot.host else { return }
        slot.host = nil
        owners.removeValue(forKey: ObjectIdentifier(host))
        host.removeFromSuperview()
    }
}
