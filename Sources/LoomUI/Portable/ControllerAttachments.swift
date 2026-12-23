import Foundation

public protocol LoomControllerAttachmentKey {
    associatedtype Value: AnyObject
}

final class LoomControllerAttachments {
    private let lock = NSLock()
    private var values: [ObjectIdentifier: AnyObject] = [:]

    subscript<Key: LoomControllerAttachmentKey>(key: Key.Type) -> Key.Value? {
        get { lock.withLock { values[ObjectIdentifier(key)] } as? Key.Value }
        set {
            let previous = lock.withLock { () -> AnyObject? in
                let previous = values[ObjectIdentifier(key)]
                values[ObjectIdentifier(key)] = newValue
                return previous
            }
            withExtendedLifetime(previous) {}
        }
    }
}
