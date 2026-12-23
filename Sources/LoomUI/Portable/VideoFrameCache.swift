struct LoomVideoFrameCache<Image> {
    private struct Frame {
        weak var owner: AnyObject?
        let buffer: AnyObject
        let image: Image
        var drawn: Image?
    }

    private var previous: [ObjectIdentifier: Frame] = [:]
    private var current: [ObjectIdentifier: Frame] = [:]

    mutating func beginFrame() {
        swap(&previous, &current)
        current.removeAll(keepingCapacity: true)
    }

    mutating func frame(for owner: AnyObject, buffer: AnyObject, image: () -> Image?) -> (image: Image, drawn: Image?)? {
        let id = ObjectIdentifier(owner)
        var frame = current[id] ?? previous[id]
        if frame?.owner !== owner { frame = nil }
        if frame?.buffer !== buffer, let made = image() {
            frame = Frame(owner: owner, buffer: buffer, image: made, drawn: frame?.drawn)
        }
        guard let frame else { return nil }
        current[id] = frame
        return (frame.image, frame.drawn)
    }

    mutating func drew(_ image: Image, for owner: AnyObject) {
        current[ObjectIdentifier(owner)]?.drawn = image
    }
}
