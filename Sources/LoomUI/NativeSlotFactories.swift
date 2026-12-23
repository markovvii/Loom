import Foundation

public enum LoomNativeSlots {
    private static var factories: [String: Any] = [:]

    public static func register<Input>(_ id: String, _ factory: @escaping (Input) -> LoomViewSlot?) {
        precondition(Thread.isMainThread)
        factories[id] = factory
    }

    public static func slot<Input>(_ id: String, _ input: Input) -> LoomViewSlot? {
        precondition(Thread.isMainThread)
        return (factories[id] as? (Input) -> LoomViewSlot?)?(input)
    }
}
