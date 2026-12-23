import Foundation

public final class LoomLayoutSession {
    public let runtime: LoomRuntime
    public let engine: LayoutEngine
    public var keptElements: [Element] = []
    let headers: LoomHeaderPins
    public private(set) var rowGeneration = 0
    public var onAnimatedUpdate: ((LoomAnimatedUpdate) -> Void)?
    public var flushed: ((_ result: UpdateResult, _ animation: Double) -> Void)?
    public var structuralAnimation: Double
    private var asked: LoomCurve?
    private let visibleRowsOnly: Bool
    private lazy var appearances = runtime.document.hasAppearanceHandlers ? LoomAppearanceTracker() : nil
    private var layoutScale: CGFloat?
    private var placedRows: [PlacedRow] = []

    public init(document: Document, state: [String: Value] = [:], measurer: TextMeasurer,
                environment: LoomEnvironment? = nil, libraries: LoomLibraries? = nil,
                trust: LoomTrust = .untrusted, visibleRowsOnly: Bool = false,
                imageSizes: ((String) -> CGSize?)? = nil) {
        self.visibleRowsOnly = visibleRowsOnly
        structuralAnimation = document.meta["structuralAnimation"]?.asFiniteDouble ?? 0
        headers = LoomHeaderPins(document)
        runtime = LoomRuntime(document: document, environment: environment, initialState: state,
                              lazy: visibleRowsOnly, libraries: libraries ?? .standard, trust: trust,
                              spanTextLayout: measurer as? LoomSpanTextLayout, imageSizes: imageSizes)
        engine = LayoutEngine(measurer: measurer)
    }

    public func runAppearanceHandlers() -> Bool {
        appearances?.update(runtime, engine: engine) ?? false
    }

    public func size(maxWidth: CGFloat) -> CGSize {
        prepareLayout()
        _ = update()
        while visibleRowsOnly, realizeFirstRows() { _ = update() }
        return engine.rootSize(runtime.root, in: CGSize(width: LoomChildDocumentPolicy.measurementWidth(maxWidth), height: .infinity))
    }

    private func realizeFirstRows() -> Bool {
        var changed = false
        for rows in runtime.lazyForEaches where rows.rowCount > 0 && rows.estimatedRowHeight == 0 && rows.realizedSpan == nil && !rows.isConcealed {
            if engine.holdsHiddenPages, rows.hiddenPage != nil { continue }
            if runtime.realize(rows, row: 0) != nil { changed = true }
        }
        return changed
    }

    private func prepareLayout() {
        if let layoutScale, layoutScale != engine.scale {
            runtime.root.invalidateSubtreeLayout()
        }
        layoutScale = engine.scale
    }

    public func layout(in viewport: CGSize) -> Element {
        prepareLayout()
        asked = nil
        let result = update()
        let visible = visibleRowsByScroll()
        if result.needsLayout, asked != nil || structuralAnimation > 0 { (engine.leftPlaces, engine.rowsResized) = ([], false) }
        let before = engine.leftPlaces == nil ? [] : placedRows
        engine.layout(runtime.root, in: viewport)
        let rowsChanged = engine.rowsResized || result.changesChildren
        let anchors = stableAnchors(among: visible, in: viewport).filter { restore($0, in: viewport, keepsNewOffset: true) }
        if visibleRowsOnly {
            settleVisibleRows(in: viewport, holding: anchors)
            recordPlacedRows(in: viewport)
        }
        announce(result, rowsChanged: rowsChanged, since: before)
        return runtime.root
    }

    private func announce(_ result: UpdateResult, rowsChanged: Bool, since before: [PlacedRow]) {
        let places = engine.leftPlaces ?? [], offsets = engine.leftOffsets
        (engine.leftPlaces, engine.leftOffsets) = (nil, [])
        guard asked != nil || !places.isEmpty else { return }
        let grows = places.contains { $0.element.kind == .textField && $0.element.frame.height != $0.frame.height }
        let change = LoomUpdateChange(result, isForced: false, rowsChanged: rowsChanged, fieldsChanged: grows, holdsStill: false, requested: asked?.duration, structuralDuration: structuralAnimation)
        guard change.duration > 0 else { return }
        onAnimatedUpdate?(LoomAnimatedUpdate(curve: LoomUpdateChange.curve(asked, duration: change.duration), onlyMoves: asked == nil, places: places, scrolls: scrolls(leaving: offsets, since: before)))
    }

    private func scrolls(leaving offsets: [(element: Element, offset: CGPoint)], since before: [PlacedRow]) -> [(element: Element, carried: CGPoint, slid: CGPoint)] {
        var known = Set<ObjectIdentifier>()
        return offsets.compactMap { scroll, old in
            let by = CGPoint(x: scroll.scrollOffset.x - old.x, y: scroll.scrollOffset.y - old.y)
            guard known.insert(ObjectIdentifier(scroll)).inserted, by != .zero else { return nil }
            let tops = Dictionary(placedRows.lazy.filter { $0.scroll === scroll }.map { (ObjectIdentifier($0.row), $0.top) }, uniquingKeysWith: { $1 })
            let shown = before.lazy.filter { $0.scroll === scroll && $0.top + $0.height > old.y + 0.5 && $0.top < old.y + scroll.frame.height }
            let least = shown.compactMap { row in tops[ObjectIdentifier(row.row)].map { $0 - row.top } }.min { abs($0) < abs($1) }
            let held = least ?? (scroll.sticksToBottom ? 0 : by.y), slid = by.y - held
            return (scroll, CGPoint(x: by.x, y: held), CGPoint(x: 0, y: abs(slid) < 0.01 ? 0 : slid))
        }
    }

    public func realizeAllRows(containing kinds: Set<NodeKind>) {
        var visited = Set<ObjectIdentifier>()
        while true {
            let pending = runtime.lazyForEaches.filter { visited.insert(ObjectIdentifier($0)).inserted }
            guard !pending.isEmpty else { return }
            for rows in pending where template(rows, contains: kinds) {
                for index in 0..<rows.rowCount { runtime.realize(rows, row: index) }
                rows.orderRealizedRows()
            }
        }
    }

    private func template(_ rows: Element, contains kinds: Set<NodeKind>) -> Bool {
        let nodes = runtime.document.nodes
        var visited = Set<Int32>()
        func contains(_ index: Int32) -> Bool {
            guard visited.insert(index).inserted else { return false }
            let node = nodes[Int(index)]
            return kinds.contains(node.kind) || node.children.contains(where: contains)
        }
        return contains(rows.node)
    }

    @discardableResult
    private func update() -> UpdateResult {
        let result = flush()
        if visibleRowsOnly, realizeRevealedRows() { flush() }
        return result
    }

    @discardableResult
    private func flush() -> UpdateResult {
        let result = runtime.flush()
        if result.animation > asked?.duration ?? 0 { asked = LoomUpdateChange.curve(result.animationCurve, duration: result.animation) }
        flushed?(result, LoomUpdateChange(result, isForced: false, rowsChanged: result.changesChildren, fieldsChanged: false, holdsStill: false, requested: nil, structuralDuration: structuralAnimation).duration)
        return result
    }

    private func realizeRevealedRows() -> Bool {
        var changed = false
        for rows in runtime.lazyForEaches where rows.layoutParentKind == .hlist && !rows.isConcealed {
            var node = rows.layoutParent?.layoutParent
            while let current = node, current.kind != .hscroll { node = current.layoutParent }
            if let id = node?.unrealisedRevealId, runtime.realizeRow(withId: id, in: rows) != nil { changed = true }
        }
        return changed
    }

    private func settleVisibleRows(in viewport: CGSize, holding held: [RowAnchor]) {
        guard !runtime.lazyForEaches.isEmpty else { return }
        let released = releaseDistantRows(in: viewport)
        var changed = released
        while realizeVisibleRows(in: viewport) || changed {
            changed = false
            rowGeneration &+= 1
            update()
            let anchors = rowAnchors(in: viewport, holding: held)
            engine.layout(runtime.root, in: viewport)
            for anchor in anchors { _ = restore(anchor, in: viewport, keepsNewOffset: false) }
        }
        if released { runtime.pruneGeometryTargets() }
        runtime.endInsertions()
        for rows in runtime.lazyForEaches { rows.orderRealizedRows() }
    }

    private func realizeVisibleRows(in viewport: CGSize) -> Bool {
        var changed = false
        for rows in runtime.lazyForEaches where rows.rowCount > 0 && !rows.isConcealed && !isHeld(rows) {
            let window = RowWindow(rows, in: viewport)
            let offsets = window == nil ? [CGFloat](repeating: 0, count: rows.rowCount) : rows.rowOffsets
            let limit = window.map { $0.top + $0.length * 1.5 } ?? 0
            let needsEstimate = window != nil && rows.estimatedRowHeight == 0 && rows.realizedSpan == nil
            var index = window.map { $0.firstBuiltRow(from: $0.top - $0.length * 0.5) } ?? 0
            while true {
                index = rows.firstUnrealizedLazyRow(from: index, offsets: offsets, limit: limit, forward: true)
                guard index < offsets.count, offsets[index] <= limit, runtime.realize(rows, row: index) != nil else { break }
                changed = true
                if needsEstimate { break }
                index += 1
            }
            if let header = headers.headerIndex(of: rows), !rows.isLazyRowRealized(header), runtime.realize(rows, row: header) != nil { changed = true }
        }
        return changed
    }

    private func isHeld(_ rows: Element) -> Bool { engine.holdsHiddenPages && rows.lazyState.isRegisteredLazyList && rows.hiddenPage != nil }

    private func releaseDistantRows(in viewport: CGSize) -> Bool {
        var kept: Set<ObjectIdentifier>?
        var changed = false
        for rows in runtime.lazyForEaches where !rows.isConcealed && !isHeld(rows) {
            guard let window = RowWindow(rows, in: viewport), let span = rows.realizedSpan else { continue }
            let first = window.firstBuiltRow(from: window.top - window.length * 1.5)
            let end = max(first, rows.rowOffsets.upperBound(of: window.top + window.length * 2.5))
            guard span.lowerBound < first || span.upperBound >= end else { continue }
            let header = headers.headerIndex(of: rows)
            for row in rows.children {
                guard let index = row.locals.last?.asInt, index < first || index >= end, index != header else { continue }
                if kept == nil {
                    var built = Set<ObjectIdentifier>()
                    for element in keptElements {
                        var node: Element? = element
                        while let current = node, built.insert(ObjectIdentifier(current)).inserted { node = current.parent }
                    }
                    kept = built
                }
                guard !(kept?.contains(ObjectIdentifier(row)) ?? false), !row.holdsScrolledContent else { continue }
                runtime.unrealize(rows, row: index)
                changed = true
            }
        }
        return changed
    }

    private struct PlacedRow {
        let rows: Element
        let scroll: Element
        let row: Element
        let position: CGFloat
        let translation: CGFloat
        let height: CGFloat
        let isSticky: Bool

        var top: CGFloat { position + translation }
    }

    private struct VisibleRows {
        let scroll: Element
        let offset: CGFloat
        var rows: [PlacedRow]
        var needsSorting = false

        mutating func append(_ row: PlacedRow, top: CGFloat) {
            if !needsSorting, let previous = rows.last, top < previous.position + previous.translation {
                needsSorting = true
            }
            rows.append(row)
        }
    }

    private struct RowAnchor {
        let rows: Element
        let scroll: Element
        let element: Element?
        let row: Int
        let distance: CGFloat
        let position: CGFloat
        let offset: CGFloat
        var mirroredWidth: CGFloat = 0
    }

    private static let anchorCandidateLimit = 160

    private func recordPlacedRows(in viewport: CGSize) {
        placedRows.removeAll { !isHeld($0.rows) }
        for rows in runtime.lazyForEaches where !rows.isConcealed && !rows.isHorizontalOrNested && !isHeld(rows) {
            guard let window = RowWindow(rows, in: viewport), window.length.isFinite, let scroll = window.scroll else { continue }
            let offsets = rows.rowOffsets, heights = rows.rowHeightList, sticks = headers.mayStick(rows)
            let columns = rows.isLazy ? rows.gridGeometry?.columns : nil
            var sections = GridSectionCursor(columns == nil ? [] : rows.sectionRows ?? [])
            for row in rows.children {
                guard let index = row.locals.last?.asInt, offsets.indices.contains(index), heights.indices.contains(index) else { continue }
                if let columns, sections.column(index, columns: columns) != 0 { continue }
                placedRows.append(PlacedRow(rows: rows, scroll: scroll, row: row, position: window.position(of: index),
                                            translation: window.translation, height: heights[index], isSticky: sticks && rows.isStickyRow(index)))
            }
        }
    }

    private func visibleRowsByScroll() -> [VisibleRows] {
        guard !placedRows.isEmpty else { return [] }
        var visible: [VisibleRows] = []
        var known: [ObjectIdentifier: Int]?
        for placed in placedRows where !placed.scroll.sticksToBottom {
            let offset = placed.scroll.scrollOffset.y, top = placed.position + placed.translation
            guard offset > 0.5 || placed.scroll.anchorsBottom, placed.height > 0.5,
                  top + placed.height > offset + 0.5, top < offset + placed.scroll.frame.height,
                  !placed.isSticky || top >= offset + placed.scroll.contentInsetTop, !isHeld(placed.rows) else { continue }
            if visible.count == 1 && visible[0].scroll === placed.scroll {
                visible[0].append(placed, top: top)
            } else if visible.isEmpty {
                visible.append(VisibleRows(scroll: placed.scroll, offset: offset, rows: [placed]))
            } else {
                if known == nil {
                    var table: [ObjectIdentifier: Int] = [:]
                    table.reserveCapacity(visible.count + 1)
                    for i in visible.indices { table[ObjectIdentifier(visible[i].scroll)] = i }
                    known = table
                }
                let id = ObjectIdentifier(placed.scroll)
                if let index = known?[id] {
                    visible[index].append(placed, top: top)
                } else {
                    known?[id] = visible.count
                    visible.append(VisibleRows(scroll: placed.scroll, offset: offset, rows: [placed]))
                }
            }
        }
        for index in visible.indices {
            if visible[index].needsSorting {
                visible[index].rows.sort { $0.position + $0.translation < $1.position + $1.translation }
            }
            visible[index].rows.removeLast(max(0, visible[index].rows.count - Self.anchorCandidateLimit))
        }
        return visible
    }

    private static func stableRow(among rows: [PlacedRow], at position: (Int) -> CGFloat?) -> Int? {
        if rows.first?.rows.isLazyGrid == true { return rows.indices.first { position($0) != nil } }
        return LoomListAnchor.stablePosition(count: rows.count, at: position)
    }

    private func stableAnchors(among visible: [VisibleRows], in viewport: CGSize) -> [RowAnchor] {
        guard !visible.isEmpty else { return [] }
        if visible.count == 1, let firstRows = visible[0].rows.first?.rows,
           visible[0].rows.allSatisfy({ $0.rows === firstRows }) {
            guard !firstRows.isConcealed, let window = RowWindow(firstRows, in: viewport), window.scroll === visible[0].scroll else { return [] }
            func survivingRow(_ candidate: Int) -> (index: Int, position: CGFloat)? {
                let placed = visible[0].rows[candidate]
                guard let index = firstRows.index(ofRealizedRow: placed.row) else { return nil }
                return (index, window.position(of: index) + placed.translation)
            }
            guard let stable = Self.stableRow(among: visible[0].rows, at: { survivingRow($0)?.position }),
                  let row = survivingRow(stable) else { return [] }
            let placed = visible[0].rows[stable]
            return [RowAnchor(rows: placed.rows, scroll: visible[0].scroll, element: placed.row, row: row.index, distance: 0, position: placed.position, offset: visible[0].offset)]
        }
        var lists = Set<ObjectIdentifier>()
        for group in visible {
            for placed in group.rows { lists.insert(ObjectIdentifier(placed.rows)) }
        }
        var windows: [ObjectIdentifier: RowWindow] = [:]
        for rows in runtime.lazyForEaches where lists.contains(ObjectIdentifier(rows)) && !rows.isConcealed {
            windows[ObjectIdentifier(rows)] = RowWindow(rows, in: viewport)
        }
        return visible.compactMap { visible in
            func survivingRow(_ candidate: Int) -> (index: Int, position: CGFloat)? {
                let placed = visible.rows[candidate]
                guard let window = windows[ObjectIdentifier(placed.rows)], window.scroll === visible.scroll,
                      let index = placed.rows.index(ofRealizedRow: placed.row) else { return nil }
                return (index, window.position(of: index) + placed.translation)
            }
            guard let stable = Self.stableRow(among: visible.rows, at: { survivingRow($0)?.position }),
                  let row = survivingRow(stable) else { return nil }
            let placed = visible.rows[stable]
            return RowAnchor(rows: placed.rows, scroll: visible.scroll, element: placed.row, row: row.index, distance: 0, position: placed.position, offset: visible.offset)
        }
    }

    private func rowAnchors(in viewport: CGSize, holding held: [RowAnchor]) -> [RowAnchor] {
        var anchors: [RowAnchor] = []
        for anchor in held where !anchor.rows.isConcealed {
            guard let element = anchor.element, let index = anchor.rows.index(ofRealizedRow: element),
                  RowWindow(anchor.rows, in: viewport)?.scroll === anchor.scroll else { continue }
            anchors.append(RowAnchor(rows: anchor.rows, scroll: anchor.scroll, element: element, row: index, distance: -.infinity,
                                     position: anchor.position, offset: anchor.offset, mirroredWidth: anchor.mirroredWidth))
        }
        for rows in runtime.lazyForEaches where !rows.isConcealed {
            guard let window = RowWindow(rows, in: viewport), let scroll = window.scroll, !scroll.sticksToBottom,
                  window.horizontal || scroll.anchorsBottom || window.scrollOffset > 0.5 else { continue }
            let row = window.firstBuiltRow(from: window.top)
            let distance = window.top - window.start(of: row)
            guard distance >= 0 else { continue }
            let anchor = RowAnchor(rows: rows, scroll: scroll, element: nil, row: row, distance: distance, position: window.position(of: row), offset: window.scrollOffset, mirroredWidth: window.mirroredWidth)
            if let known = anchors.firstIndex(where: { $0.scroll === scroll }) {
                if distance < anchors[known].distance { anchors[known] = anchor }
            } else {
                anchors.append(anchor)
            }
        }
        return anchors
    }

    private func restore(_ anchor: RowAnchor, in viewport: CGSize, keepsNewOffset: Bool) -> Bool {
        guard !anchor.rows.isConcealed, let window = RowWindow(anchor.rows, in: viewport), window.scroll === anchor.scroll, anchor.row <= anchor.rows.rowCount else { return false }
        if !window.horizontal, anchor.scroll.elasticOffsets, anchor.scroll.scrollOffset.y < 0 || anchor.scroll.scrollOffset.y > anchor.scroll.maxScrollOffset + 0.5 { return false }
        let moved = window.position(of: anchor.row) - anchor.position
        let clamped = window.scrollOffset <= anchor.offset && window.scrollOffset >= anchor.scroll.maxScrollOffset - 0.5
        if keepsNewOffset, window.scrollOffset != anchor.offset, !clamped, !anchor.scroll.sticksToBottom { return false }
        let target = anchor.offset + moved + anchor.mirroredWidth - window.mirroredWidth
        if window.horizontal {
            anchor.scroll.scrollOffset.x = min(max(0, target), max(0, anchor.scroll.contentSize.width - anchor.scroll.frame.width))
        } else {
            anchor.scroll.scrollOffset.y = min(max(0, target), anchor.scroll.maxScrollOffset)
            anchor.scroll.sticksToBottom = anchor.scroll.scrollOffset.y >= anchor.scroll.maxScrollOffset - 0.5
        }
        return true
    }
}

public extension Element {
    var textRuns: LoomParsedSpans {
        let s = style
        if s.markdown.isEmpty {
            switch s.spans {
            case .null: return LoomParsedSpans(plain: s.rawText)
            case let .spans(parsed): return parsed
            default: return LoomParsedSpans(LoomSpans.parse(s.spans))
            }
        }
        if s.spans.isNull && s.markdown == LoomRichMarkdown.mode {
            return LoomParsedSpans(LoomRichMarkdown.parse(s.rawText))
        }
        let spans = s.spans.isNull ? Value.spans(LoomParsedSpans(plain: s.rawText)) : s.spans
        return LoomParsedSpans(LoomSpans.parse(spans, markdown: s.markdown, boldInk: s.markdownInk,
                                               linkWeight: s.markdownLink))
    }
}

struct RowWindow {
    let rows: Element
    let scroll: Element?
    let horizontal: Bool
    let mirroredExtent: CGFloat?
    let origin: CGFloat
    let translation: CGFloat
    let top: CGFloat
    let length: CGFloat

    init?(_ rows: Element, in viewport: CGSize) {
        guard let list = rows.layoutParent, rows.rowCount > 0, rows.rowOffsets.count == rows.rowCount else { return nil }
        let horizontal = list.kind == .hlist
        let leading = list.style.logicalPadding.leading
        var origin = horizontal ? leading : list.style.padding.top
        var node = list
        var scroll: Element?
        var translation: CGFloat = 0
        var distorted = false
        while true {
            let style = node.style
            origin += horizontal ? node.frame.minX : node.frame.minY
            translation += horizontal ? style.offsetX : style.offsetY
            distorted = distorted || style.rotation != 0 || style.scale != 1 || style.scaleX != 1 || style.scaleY != 1 || style.flipsForRightToLeft
            guard let parent = node.layoutParent else { break }
            if parent.kind == (horizontal ? .hscroll : .scroll) {
                scroll = parent
                break
            }
            node = parent
        }
        let frame = scroll?.frame.size ?? viewport
        let offset = (horizontal ? scroll?.scrollOffset.x : scroll?.scrollOffset.y) ?? 0
        self.rows = rows
        self.scroll = scroll
        self.horizontal = horizontal
        self.origin = origin
        self.translation = translation
        mirroredExtent = horizontal && list.rightToLeft ? list.frame.width - 2 * leading : nil
        length = distorted ? .infinity : horizontal ? frame.width : frame.height
        if distorted { top = 0 } else if let mirroredExtent { top = mirroredExtent - offset + origin + translation - length } else { top = offset - origin - translation }
    }

    var mirroredWidth: CGFloat { mirroredExtent == nil ? 0 : scroll?.frame.width ?? 0 }

    var scrollOffset: CGFloat { (horizontal ? scroll?.scrollOffset.x : scroll?.scrollOffset.y) ?? 0 }

    func firstRow(from position: CGFloat) -> Int {
        let row = max(0, rows.rowOffsets.upperBound(of: position) - 1)
        return rows.isLazyGrid ? rows.gridRowStart(row) : row
    }

    func firstBuiltRow(from position: CGFloat) -> Int { position >= rows.totalHeight && rows.totalHeight > 0 ? rows.rowCount : firstRow(from: position) }

    func start(of row: Int) -> CGFloat { row < rows.rowCount ? rows.rowOffsets[row] : rows.totalHeight }

    func position(of row: Int) -> CGFloat { mirroredExtent.map { origin + $0 - start(of: row) } ?? origin + start(of: row) }
}

extension Element {
    var isConcealed: Bool {
        var node: Element? = self
        while let current = node {
            if current.style.hidden { return true }
            node = current.parent
        }
        return isInactiveAlternative
    }
}

private extension Element {
    func index(ofRealizedRow row: Element) -> Int? {
        guard let index = row.locals.last?.asInt, let rows = lazyRows, rows.indices.contains(index), rows[index] === row else { return nil }
        return index
    }

    var isHorizontalOrNested: Bool {
        guard let list = layoutParent, list.kind != .hlist else { return true }
        var node = list.parent
        while let current = node, current.kind != .scroll {
            if current.isLazy { return true }
            node = current.parent
        }
        return false
    }

    var holdsScrolledContent: Bool {
        var found = false
        forEachDescendant { found = found || $0.kind.isScroll && !$0.restsAtItsStart }
        return found
    }

    private var restsAtItsStart: Bool {
        guard revealed.id == nil else { return false }
        if kind == .hscroll, rightToLeft { return scrollOffset.x >= contentSize.width - frame.width }
        return anchorsBottom ? sticksToBottom : scrollOffset == .zero
    }

    func orderRealizedRows() {
        let count = storedChildren.count
        guard count > 1 else { return }
        var previous = storedChildren[0].locals.last?.asInt ?? 0
        var sorted = true
        var i = 1
        while i < count {
            let current = storedChildren[i].locals.last?.asInt ?? 0
            if previous > current {
                sorted = false
                break
            }
            previous = current
            i += 1
        }
        guard !sorted else { return }
        revise()
        storedChildren = storedChildren.sorted { ($0.locals.last?.asInt ?? 0) < ($1.locals.last?.asInt ?? 0) }
    }
}
