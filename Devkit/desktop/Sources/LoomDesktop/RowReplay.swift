import CLoomHost
import Foundation
import LoomCore

final class RowRecording {
    struct Picture {
        let id: UInt32
        let stamp: UInt32
        let hosted: (name: String, size: CGSize)?
    }

    struct Setting: Equatable {
        let place: Affine
        let alpha: Double
        let pressFactor: Double
        let fade: Double
        let scale: Double
        let palette: Int
        let foreground: ColorRef?
        let reducesMotion: Bool
    }

    static let longest = 120
    let element: Element
    var turn = 0
    var fits = true
    var reach: CGRect?
    var animated: [Element] = []
    var changes: [ShownContent] = []

    var setting: Setting?
    var origin = CGPoint.zero
    var number: UInt32 = 0
    var record = LoomStretch()
    var age = 0
    var pictures: [Picture] = []
    var blocks: [TextBlock] = []
    var wait = 1
    var resumes = 0

    init(_ element: Element) { self.element = element }
}

extension Painter {
    func startRows() {
        if rowsShown < rows.count { rows = rows.filter { $0.value.turn == turn - 1 } }
        rowsShown = 0
        opened.removeAll(keepingCapacity: true)
        lively.removeAll(keepingCapacity: true)
        for var element in [hoverColored, hoverContent, selection?.element] {
            while let e = element {
                lively.insert(ObjectIdentifier(e))
                element = e.parent
            }
        }
    }

    func isRow(_ e: Element) -> Bool {
        guard e.hasChildren else { return false }
        var parent = e.parent
        while let x = parent, x.kind.isTransparent {
            if x.kind == .forEach { return true }
            parent = x.parent
        }
        return !opened.isEmpty && parent.map { opened.contains(ObjectIdentifier($0)) } ?? false
    }

    func row(_ e: Element) -> RowRecording {
        let id = ObjectIdentifier(e)
        if let known = rows[id], known.element === e, !e.isRevised {
            show(known)
            return known
        }
        let made = RowRecording(e)
        made.reach = .null
        survey(e, made, at: .zero)
        rows[id] = made
        show(made)
        return made
    }

    private func show(_ row: RowRecording) {
        guard row.turn != turn else { return }
        row.turn = turn
        rowsShown += 1
    }

    func setting(of e: Element, on c: Canvas) -> RowRecording.Setting? {
        guard c.clips.isEmpty, c.blend == nil, c.frame == nil, c.mixing == nil, lively.isEmpty || !lively.contains(ObjectIdentifier(e)) else { return nil }
        let ancestry = ancestry(of: e)
        guard !ancestry.isHovered else { return nil }
        return RowRecording.Setting(place: Affine(a: c.t.a, d: c.t.d), alpha: c.alpha, pressFactor: c.pressFactor, fade: c.fade, scale: c.scale, palette: type.generation, foreground: ancestry.foreground, reducesMotion: reducesMotion)
    }

    private func ancestry(of e: Element) -> (isHovered: Bool, foreground: ColorRef?) {
        guard let parent = e.parent else { return (false, nil) }
        let id = ObjectIdentifier(parent)
        if let ancestry, ancestry.parent == id, ancestry.turn == turn { return (ancestry.isHovered, ancestry.foreground) }
        let isHovered = hoverContent != nil && below(hoverContent, parent), foreground = parent.effectiveForeground
        ancestry = (id, turn, isHovered, foreground)
        return (isHovered, foreground)
    }

    func stands(_ row: RowRecording) -> Bool { row.animated.allSatisfy(stands) }

    func isAway(_ row: RowRecording, on c: Canvas, _ visible: Area) -> Bool {
        guard let reach = row.reach else { return false }
        let area = c.t.area(reach.offsetBy(dx: row.element.frame.minX, dy: row.element.frame.minY))
        guard !area.touches(visible, within: 60) else { return false }
        let isFar = !area.touches(visible, within: 400)
        return row.animated.allSatisfy { stands($0) || isFar && cycles($0) }
    }

    func replay(_ row: RowRecording, _ setting: RowRecording.Setting, on c: Canvas) -> Bool {
        guard row.setting == setting, row.age < RowRecording.longest, row.number &+ 1 == loom_replay_number() else { return false }
        let origin = c.t.apply(row.element.frame.origin), dx = (origin.x - row.origin.x) * c.scale, dy = (origin.y - row.origin.y) * c.scale
        guard abs(dx - dx.rounded()) < 0.001, abs(dy - dy.rounded()) < 0.001 else { return false }
        for picture in row.pictures {
            if let hosted = picture.hosted {
                let shown = images.host?(hosted.name, hosted.size)
                if let next = shown?.next { expect(next) }
                guard shown?.id ?? 0 == picture.id else { return false }
            }
            guard picture.id == 0 || loom_image_keep(picture.id) == picture.stamp else { return false }
        }
        let record = loom_replay(row.number, row.record.start, row.record.end, Float(dx.rounded() / c.scale), Float(dy.rounded() / c.scale))
        guard record.whole else { return false }
        row.record = record
        row.number = loom_replay_number()
        row.origin = origin
        row.age += 1
        replayed += 1
        row.blocks.forEach(type.keep)
        row.changes.forEach { $0.keep(turn: turn) }
        return true
    }

    func record(_ row: RowRecording, _ setting: RowRecording.Setting, on c: Canvas, _ paint: () -> Void) {
        let before = spoils
        (row.setting, row.age, row.pictures) = (nil, 0, [])
        recording = row
        type.recorded = []
        loom_record_begin()
        paint()
        row.record = loom_record_end()
        recording = nil
        row.blocks = type.recorded ?? []
        type.recorded = nil
        guard row.record.whole, spoils == before else {
            (row.pictures, row.blocks) = ([], [])
            row.wait = min(32, row.wait * 2)
            row.resumes = turn + row.wait
            return
        }
        row.wait = 1
        row.setting = setting
        row.origin = c.t.apply(row.element.frame.origin)
        row.number = loom_replay_number()
    }

    func spoil() { if recording != nil { spoils &+= 1 } }

    func recordPicture(_ id: UInt32, hosted: (name: String, size: CGSize)? = nil) {
        guard let recording else { return }
        let stamp = loom_image_keep(id)
        if stamp == 0 { spoil() }
        recording.pictures.append(RowRecording.Picture(id: id, stamp: stamp, hosted: hosted))
    }

    func recorded(_ id: UInt32) -> UInt32 {
        recordPicture(id)
        return id
    }

    private func survey(_ e: Element, _ row: RowRecording, at origin: CGPoint) {
        e.acceptRevision()
        if e !== row.element, !rows.isEmpty { rows[ObjectIdentifier(e)] = nil }
        let look = look(e)
        if look.skipped {
            if look.cuts { row.fits = false }
            return
        }
        let children = e.children
        if row.fits { row.fits = look.repeats && look.children == nil && Self.repeats(e.kind) && e.renderObject === look && (children.isEmpty || showsPlainly(e)) }
        if let changes = look.changes { row.changes.append(changes) }
        if !animations.leaves(e) { row.animated.append(e) }
        if let reach = row.reach {
            let isBound = look.isPlain && look.children == nil && !e.rightToLeft && !e.kind.isScroll && e.kind != .hscroll && Self.staysNear(look.shadow?.plan) && e.style.replicate == .null
            row.reach = isBound ? e.kind.isTransparent ? reach : reach.union(CGRect(origin: origin, size: e.frame.size)) : nil
        }
        guard row.fits || row.reach != nil else { return }
        for child in children {
            survey(child, row, at: child.kind.isTransparent ? origin : CGPoint(x: origin.x + child.frame.minX, y: origin.y + child.frame.minY))
        }
    }

    private static func staysNear(_ shadow: LoomShadowPlan?) -> Bool {
        guard let shadow else { return true }
        return shadow.radius + max(abs(shadow.offset.width), abs(shadow.offset.height)) <= 40
    }

    private static func repeats(_ kind: NodeKind) -> Bool {
        switch kind {
        case .vstack, .hstack, .zstack, .text, .image, .spacer, .divider, .button, .list, .grid, .conditional, .forEach, .rect, .circle, .group, .wrap, .media, .bind: return true
        default: return false
        }
    }
}
