import Foundation

public struct LoomTabStops {
    public static let interval: CGFloat = 28
    public static let count = 12

    private let isRightToLeft: Bool
    private var word: (start: CGFloat, stop: CGFloat, width: CGFloat)?
    public private(set) var x: CGFloat = 0

    public init(isRightToLeft: Bool) { self.isRightToLeft = isRightToLeft }

    public static func next(after x: CGFloat) -> CGFloat {
        max(x, min((x / interval).rounded(.down) + 1, CGFloat(count)) * interval)
    }

    public static func advance(at x: CGFloat, before word: CGFloat, isRightToLeft: Bool) -> CGFloat {
        let space = next(after: x) - x
        return isRightToLeft && word <= space ? space - word : space
    }

    public mutating func add(_ advance: CGFloat, isTab: Bool) {
        if isTab {
            let stop = Self.next(after: x) + advance
            word = (x + advance, stop, 0)
            x = stop
        } else if isRightToLeft, let last = word {
            let width = last.width + advance
            word?.width = width
            x = width <= last.stop - last.start ? last.stop : last.stop + width
        } else {
            x += advance
        }
    }
}
