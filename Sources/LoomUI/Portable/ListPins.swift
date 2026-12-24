import Foundation
import LoomCore
@_exported import struct LoomCore.LoomPinRows
@_exported import struct LoomCore.LoomRowPinPlan
@_exported import struct LoomCore.LoomRowPinSpec
@_exported import struct LoomCore.LoomRowPinWindow
@_exported import struct LoomCore.LoomSpanPin

struct LoomScrollPin {
    static let rowLimit = 160

    let scroll: Element
    var offset: CGFloat
    let edge: Bool
    let held: Bool
    let populated: Bool
    let maxBefore: CGFloat
    private(set) var rows: [(row: Element, list: Element, y: CGFloat)] = []

    init(_ scroll: Element, held: Bool) {
        self.scroll = scroll
        self.held = held
        offset = scroll.scrollOffset.y
        edge = !held && (scroll.anchorsBottom ? scroll.sticksToBottom : scroll.scrollOffset.y <= 0.5)
        populated = scroll.contentSize.height - scroll.contentLead > scroll.contentInsetTop + scroll.contentInsetBottom + scroll.style.padding.vertical + 0.5
        maxBefore = scroll.maxScrollOffset
    }

    var takesRows: Bool { !edge && !held }
    var staysAtBottom: Bool { edge && scroll.anchorsBottom && populated }
    var shift: CGFloat { scroll.scrollOffset.y - offset }

    static func hasPlacedRows(_ list: Element) -> Bool {
        list.rowCount > 0 && list.offsetsLaidOut && list.rowOffsets.count == list.rowCount && list.rowHeightList.count == list.rowCount
    }

    mutating func pinRows(of list: Element, top: CGFloat, shownOffset: CGFloat, settled: Element?, limit: Int) {
        guard let built = list.lazyRows else { return }
        let offsets = list.rowOffsets
        let sticky = list.pinnedRow?.row
        if let settled, settled.parent === list, let index = settled.locals.last?.asInt, index >= 0, index < offsets.count,
           built[index] === settled, settled !== sticky {
            rows = [(settled, list, top + offsets[index])]
            return
        }
        let heights = list.rowHeightList
        let visibleTop = shownOffset - top, visibleBottom = visibleTop + scroll.frame.height
        var low = 0, high = offsets.count
        while low < high {
            let middle = (low + high) / 2
            if offsets[middle] < visibleTop { low = middle + 1 } else { high = middle }
        }
        var index = list.gridRowStart(max(0, low - 1))
        while index < offsets.count && offsets[index] < visibleBottom && rows.count < limit {
            let height = heights[index]
            if let row = built[index], row !== sticky, height > 0.5, offsets[index] + height > visibleTop + 0.5,
               !list.isLazyGrid || !list.gridSectionStart(index).header {
                rows.append((row, list, top + offsets[index]))
            }
            index += 1
        }
    }

    mutating func sortRows() {
        if rows.count > 1 { rows.sort { $0.y < $1.y } }
    }

    func survivor(excluding moved: Set<ObjectIdentifier>) -> (index: Int, y: CGFloat)? {
        if rows.count == 1 || rows[0].list.isLazyGrid {
            for index in rows.indices {
                if let y = place(of: rows[index], excluding: moved) { return (index, y) }
            }
            return nil
        }
        let now = rows.map { place(of: $0, excluding: moved) }
        return LoomListAnchor.stablePosition(count: now.count, at: { now[$0] }).flatMap { index in now[index].map { (index, $0) } }
    }

    func target(keeping index: Int, at y: CGFloat) -> CGFloat {
        let overscrolled = scroll.elasticOffsets && (offset < 0 || offset > maxBefore + 0.5)
        let target = offset + (y - rows[index].y)
        return overscrolled ? target : min(max(0, target), scroll.maxScrollOffset)
    }

    private func place(of pin: (row: Element, list: Element, y: CGFloat), excluding moved: Set<ObjectIdentifier>) -> CGFloat? {
        guard !moved.contains(ObjectIdentifier(pin.row)), pin.row.parent === pin.list,
              let index = pin.row.locals.last?.asInt, index >= 0, index < pin.list.rowOffsets.count,
              pin.list.lazyRows?[index] === pin.row, let (scroll, top) = pin.list.verticalListPlace, scroll === self.scroll else { return nil }
        return top + pin.list.rowOffsets[index]
    }
}

struct LoomStripAnchor {
    let scroll: Element
    let rows: Element
    let row: Int
    let offset: CGFloat
    let trailing: CGFloat?

    init?(_ rows: Element) {
        guard let list = rows.layoutParent, rows.rowCount > 0, rows.offsetsValid, rows.rowOffsets.count == rows.rowCount, list.kind == .hlist else { return nil }
        var lead = list.style.logicalPadding.leading
        var node = list
        var found: Element?
        while true {
            lead += node.frame.minX
            guard let parent = node.layoutParent else { break }
            if parent.kind == .hscroll { found = parent; break }
            node = parent
        }
        guard let scroll = found else { return nil }
        var start = scroll.scrollOffset.x - lead
        if list.rightToLeft { start = list.frame.width - 2 * list.style.logicalPadding.leading - start - scroll.frame.width }
        let offsets = rows.rowOffsets
        var low = 0, high = offsets.count
        while low < high {
            let middle = (low + high) / 2
            if offsets[middle] <= start { low = middle + 1 } else { high = middle }
        }
        self.scroll = scroll
        self.rows = rows
        row = max(0, low - 1)
        offset = offsets[row]
        trailing = list.rightToLeft ? scroll.contentSize.width - scroll.scrollOffset.x : nil
    }

    var target: CGFloat? {
        let offsets = rows.rowOffsets
        guard row < offsets.count, offsets[row] != offset else { return nil }
        let shift = offsets[row] - offset
        let x = min(max(0, trailing.map { scroll.contentSize.width - $0 - shift } ?? scroll.scrollOffset.x + shift), max(0, scroll.contentSize.width - scroll.frame.width))
        return x == scroll.scrollOffset.x ? nil : x
    }
}
