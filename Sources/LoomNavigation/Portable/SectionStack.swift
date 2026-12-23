public struct LoomSectionStack<Item: AnyObject> {
    public private(set) var items: [Item] = []
    public private(set) var selectedIndex = 0

    public init() {}

    public mutating func select(_ index: Int) {
        guard items.indices.contains(index) else { return }
        selectedIndex = index
    }

    public mutating func insert(_ item: Item, at index: Int) {
        if !items.isEmpty && index <= selectedIndex { selectedIndex += 1 }
        items.insert(item, at: index)
    }

    public mutating func remove(at index: Int) -> Item {
        let removed = items.remove(at: index)
        selectedIndex = min(selectedIndex - (index < selectedIndex ? 1 : 0), max(0, items.count - 1))
        return removed
    }

    public mutating func replace(at index: Int, with item: Item) {
        items[index] = item
    }

    public mutating func move(from: Int, to: Int) {
        let selected = items[selectedIndex]
        items.insert(items.remove(at: from), at: to)
        selectedIndex = items.firstIndex { $0 === selected } ?? 0
    }
}
