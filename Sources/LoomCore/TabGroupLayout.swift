import Foundation
import LoomGeometry

extension LoomSegmentsTransition {
    public var duration: TimeInterval {
        switch self {
        case .immediate: return 0
        case let .spring(duration), let .easeOut(duration): return duration
        }
    }
}

public struct LoomTabGroupLayout {
    public static let innerInset: CGFloat = 4

    public let itemFrames: [CGRect]
    public let rightToLeft: Bool
    private let leadingFrames: [CGRect]
    private let size: CGSize
    private let scale: CGFloat

    public init(size: CGSize, count: Int, scale: CGFloat, rightToLeft: Bool = false, overlap: CGFloat = 0) {
        let scale = max(1, scale)
        let inner = max(0, size.width - Self.innerInset * 2 - overlap)
        let frames = (0 ..< max(0, count)).map { index in
            let left = floorToScreenPixels(scale, Self.innerInset + inner * CGFloat(index) / CGFloat(count))
            let right = floorToScreenPixels(scale, Self.innerInset + inner * CGFloat(index + 1) / CGFloat(count) + overlap)
            return CGRect(x: left, y: Self.innerInset, width: right - left, height: max(0, size.height - Self.innerInset * 2))
        }
        leadingFrames = frames
        self.size = size
        self.scale = scale
        self.rightToLeft = rightToLeft
        itemFrames = rightToLeft ? frames.map { CGRect(x: size.width - $0.maxX, y: $0.minY, width: $0.width, height: $0.height) } : frames
    }

    public var forward: CGFloat { rightToLeft ? -1 : 1 }

    public func index(at point: CGPoint) -> Int? {
        itemFrames.indices.min(by: { abs(itemFrames[$0].midX - point.x) < abs(itemFrames[$1].midX - point.x) })
    }

    public func position(at x: CGFloat) -> CGFloat {
        let x = rightToLeft ? size.width - x : x
        for index in 0 ..< max(0, leadingFrames.count - 1) where x < leadingFrames[index + 1].midX {
            let distance = leadingFrames[index + 1].midX - leadingFrames[index].midX
            return CGFloat(index) + min(1, max(0, (x - leadingFrames[index].midX) / max(1, distance)))
        }
        return CGFloat(max(0, leadingFrames.count - 1))
    }

    public func overshoot(at x: CGFloat) -> CGFloat {
        guard let first = itemFrames.min(by: { $0.midX < $1.midX }), let last = itemFrames.max(by: { $0.midX < $1.midX }) else { return 0 }
        if x < first.midX { return max(x, min(first.midX, first.width / 2)) - first.midX }
        return x > last.midX ? min(x, max(last.midX, size.width - last.width / 2)) - last.midX : 0
    }

    public func selectionFrame(at position: CGFloat, lifted: Bool, nativeLens: Bool) -> CGRect {
        guard !itemFrames.isEmpty else { return .zero }
        let position = min(CGFloat(itemFrames.count - 1), max(0, position))
        let lower = Int(position.rounded(.down))
        let upper = min(lower + 1, itemFrames.count - 1)
        let progress = position - CGFloat(lower)
        let first = itemFrames[lower]
        let second = itemFrames[upper]
        let frame = CGRect(x: first.minX + (second.minX - first.minX) * progress, y: first.minY, width: first.width + (second.width - first.width) * progress, height: first.height)
        return lifted ? Self.lifted(frame, nativeLens: nativeLens) : frame
    }

    public func selectionFrame(over item: CGRect, at index: Int, offset: CGFloat) -> CGRect {
        let width = itemFrames.indices.contains(index) ? itemFrames[index].width : item.width
        return CGRect(x: item.midX + offset - width / 2, y: item.minY, width: width, height: item.height)
    }

    public func restingCenter(of slot: Int, width: CGFloat) -> CGFloat {
        floorToScreenPixels(scale, itemFrames[slot].midX - width / 2) + width / 2
    }

    public func keepsReorder(at point: CGPoint) -> Bool {
        CGRect(origin: .zero, size: size).insetBy(dx: -16, dy: -20).contains(point)
    }

    public static func lifted(_ frame: CGRect, nativeLens: Bool) -> CGRect {
        frame.insetBy(dx: nativeLens ? -10 : -8, dy: -8)
    }

    public static func stretched(_ frame: CGRect, by press: LoomGlassStretch) -> CGRect {
        frame.offsetBy(dx: press.tx / max(0.001, press.scaleX) / 3, dy: press.ty / max(0.001, press.scaleY) / 3)
    }
}

public struct LoomTabGroupGesture {
    public static let holdDuration: TimeInterval = 0.25
    public static let dragDistance: CGFloat = 3
    public static let reorderSlack: CGFloat = 4

    public struct Drag: Equatable {
        public let started: Bool
        public let changed: Bool
    }

    public let start: CGPoint
    public let center: CGFloat
    public let sourceIndex: Int
    public let pressedAt: TimeInterval
    public let heldPosition: CGFloat?
    public private(set) var reordersTabs = false
    public private(set) var position: CGFloat
    public private(set) var overshoot: CGFloat = 0
    public private(set) var destination: Int
    public private(set) var isDragging = false

    public init(start: CGPoint, center: CGFloat, sourceIndex: Int, pressedAt: TimeInterval, heldPosition: CGFloat?) {
        self.start = start
        self.center = center
        self.sourceIndex = sourceIndex
        self.pressedAt = pressedAt
        self.heldPosition = heldPosition
        position = CGFloat(sourceIndex)
        destination = sourceIndex
    }

    public mutating func drag(to point: CGPoint, timestamp: TimeInterval, layout: LoomTabGroupLayout, canReorder: Bool) -> Drag? {
        let delta = point.x - start.x
        guard isDragging || abs(delta) >= Self.dragDistance else { return nil }
        let started = !isDragging
        if started { reordersTabs = canReorder && timestamp > pressedAt + Self.holdDuration }
        let x = center + delta
        let next = layout.position(at: x)
        if reordersTabs {
            let direction: CGFloat = next >= CGFloat(destination) ? 1 : -1
            let target = Int(layout.position(at: x - direction * layout.forward * Self.reorderSlack).rounded())
            if CGFloat(target - destination) * direction > 0 { destination = target }
        }
        let changed = position != next
        position = next
        overshoot = layout.overshoot(at: x)
        isDragging = true
        return Drag(started: started, changed: changed)
    }

    public func nearestIndex(count: Int) -> Int {
        guard count > 0 else { return 0 }
        let rounded = position.rounded()
        guard rounded.isFinite else { return rounded > 0 ? count - 1 : 0 }
        return Int(max(0, min(CGFloat(count - 1), rounded)))
    }

    public func slot(of index: Int) -> Int {
        guard reordersTabs, isDragging, index != sourceIndex else { return index }
        if sourceIndex < index && index <= destination { return index - 1 }
        if destination <= index && index < sourceIndex { return index + 1 }
        return index
    }

    public func followedPosition(of index: Int) -> CGFloat? {
        guard index == sourceIndex else { return nil }
        return reordersTabs && isDragging ? position : heldPosition
    }

    public func indexAfterReorder(of index: Int, count: Int) -> Int {
        var order = Array(0 ..< count)
        order.insert(order.remove(at: sourceIndex), at: destination)
        return order.firstIndex(of: index) ?? index
    }
}
