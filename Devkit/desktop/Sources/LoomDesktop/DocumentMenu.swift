#if LOOM_PORTABLE
import CLoomHost
import Foundation
import LoomCompiler
import LoomCore
import LoomNavigation
import LoomRenderer
import LoomUI

final class DocumentMenu {
    struct Row {
        let title: String
        let isEnabled, isHeader, isChecked: Bool
    }

    private static let chrome = Result { try LoomCompiler.compile(source) }
    private static let source = #"""
    meta background = "clear"
    state items = []
    state selected = -1
    state hovered = -1
    state scrolls = false
    state least = 0
    state room = 400

    component Entry(row, i) {
        HStack(spacing: 0) {
            Text(row.title).font(size: 13).color(row.quiet ? "secondary" : "text").lineLimit(row.lines).frame(maxWidth: room)
            Spacer()
            if row.checked {
                Path("M0 4.5L3 8L9 0.5").border(.accent, width: 1.5).lineCap("round").frame(width: 9, height: 8.5).opacity(row.enabled ? 1 : 0.4).margin(leading: 14)
            }
        }.padding(h: 9, v: 4).frame(minHeight: 26).fillWidth().background(!row.quiet && (i == selected || i == hovered) ? "text@0.1" : "clear").cornerRadius(7).margin(h: 5, v: 1)
    }
    component Rows() {
        VStack(spacing: 0) {
            for row, i in items key i {
                if row.heading {
                    Entry(row: row, i: i).id("menu.\(i)")
                } else {
                    Entry(row: row, i: i).disabled(!row.enabled).pressOpacity(1).onTap { emit("menuPick", i) }
                        .accessibility(row.name, role: "menuItem", selected: row.checked ? true : nil).id("menu.\(i)")
                }
            }
        }.padding(v: 5).frame(minWidth: least).fillWidth()
    }

    if scrolls { ScrollView { Rows() }.id("menu.list") } else { Rows() }
    """#

    let presenter: LoomMenuPresenter
    private weak var opener: Screen?
    private weak var level: LoomView?
    private let rows: [LoomMenuEntry]
    private var picked: ((Int?) -> Void)?
    var isShown: Bool { !presenter.isClosed }

    private init(_ options: [Row], from opener: Screen, in host: HostWindow, least: CGFloat, picked: @escaping (Int?) -> Void) throws {
        let chrome = try Self.chrome.get()
        (self.opener, self.picked) = (opener, picked)
        rows = options.enumerated().map { index, option in
            let name = option.title, enabled = option.isEnabled && !option.isHeader
            let shown = !option.isHeader && name.count > 30 ? String(name.prefix(27)) + "..." : name
            let data: [String: Value] = ["title": .string(shown), "name": .string(name), "heading": .bool(option.isHeader), "enabled": .bool(option.isEnabled),
                                         "quiet": .bool(!enabled), "checked": .bool(option.isChecked), "lines": .int(name.contains("\n") ? 2 : 1)]
            var entry = LoomMenuEntry(title: name, enabled: enabled, data: .record(LoomRecord(data)))
            (entry.id, entry.inert) = (.int(index), option.isHeader)
            return entry
        }
        let state: [String: Value] = ["room": .double(Double(max(60, (host.stage?.window.root.bounds.width ?? 0) - 150))), "least": .double(Double(least))]
        presenter = LoomMenuPresenter(entries: rows, style: Self.style(opener.type.palette)) { items in
            do { return try .chrome(chrome, for: opener, state: state.merging(["items": items]) { $1 }) } catch { preconditionFailure("\(error)") }
        }
        presenter.blocksParentInput = true
        presenter.onLevel = { [weak self] view, _ in self?.level = view }
        presenter.onPick = { [weak self] _ in self?.finish(self?.presenter.pickedRow?.entry.id.asInt) }
        presenter.onClose = { [weak self, weak host] in
            guard let self else { return }
            if host?.menu === self { host?.menu = nil }
            finish(nil)
        }
    }

    private static func style(_ palette: Palette) -> LoomMenuPresenter.Style {
        LoomMenuPresenter.Style(backdrop: .blur, dark: palette.isDark, fill: .ink(palette.isDark ? palette.ink(ColorRef(string: "card"), "card").opaque(0.35) : Ink(1, 1, 1, 0.45)), consumeOutsideClick: true, keyboardSubmenus: true)
    }

    func followTheme() {
        guard let opener, opener.type.palette.isDark != presenter.style.dark else { return }
        presenter.wear(Self.style(opener.type.palette))
        level?.screen?.takeTheme(of: opener)
    }

    private func finish(_ row: Int?) {
        let picked = picked
        self.picked = nil
        picked?(row)
    }

    func close() { presenter.close() }

    @discardableResult
    static func show(_ options: [Row], from screen: Screen, over pane: LoomHostView? = nil, covering covered: CGRect, picked: @escaping (Int?) -> Void) -> DocumentMenu? {
        let host = Desktop.window(of: screen)
        guard let stage = host.stage, let view = pane ?? stage.view(of: screen) else {
            Log.note("a menu needs a window")
            return nil
        }
        let menu: DocumentMenu
        do { menu = try DocumentMenu(options, from: screen, in: host, least: covered.width, picked: picked) } catch {
            Log.warn("\(error)")
            return nil
        }
        guard !menu.rows.isEmpty else { return nil }
        host.menu?.close()
        let event = stage.pointerEvent(at: menu.trigger(covering: covered, on: screen), like: (view as? LoomView)?.pressTapEvent)
        stage.screen.makeWay()
        host.menu = menu
        menu.presenter.show(event: event, from: view)
        loom_host_redraw(36)
        return menu
    }

    private func trigger(covering covered: CGRect, on screen: Screen) -> CGPoint {
        if covered.size == .zero { return covered.origin }
        presenter.staysAtTrigger = true
        let row = rows.firstIndex { $0.data.fields?["checked"]?.isTruthy == true } ?? 0
        let view = try? LoomView.chrome(Self.chrome.get(), for: screen, state: ["items": .list(rows.map(\.data)), "least": .double(Double(covered.width))])
        if rows[row].selectable, rows[row].enabled { presenter.firstRow = row }
        _ = view.map { LoomMenuLayout.naturalSize($0) }
        let middle = view.flatMap { view in view.element(id: "menu.\(row)").map { view.rect(of: $0).midY } } ?? 0
        return CGPoint(x: screen.rightToLeft ? covered.maxX + 2 : covered.minX - 2, y: covered.midY - middle)
    }
}

extension LoomColor {
    static func ink(_ ink: Ink) -> LoomColor { .loomSRGB(red: ink.r, green: ink.g, blue: ink.b, alpha: ink.a) }
}

extension LoomView {
    static func hosting(_ screen: Screen) -> LoomView {
        screen.keepsTheme = true
        let usual = makeSurface
        makeSurface = { _ in screen }
        defer { makeSurface = usual }
        let view = LoomView(document: screen.document, context: LoomUIContext(theme: .light, localize: { [weak screen] in screen?.localized($0) ?? $0 }),
                            trust: screen.runtime.trust, startsSources: false, rendersInitially: false, layoutDirection: screen.rightToLeft ? .rightToLeft : .leftToRight)
        view.backgroundToken = "clear"
        return view
    }

    static func chrome(_ document: Document, for content: Screen, state: [String: Value] = [:]) throws -> LoomView {
        let screen = try Screen(document: document, title: content.title, size: .zero, state: state, rightToLeft: content.rightToLeft, images: content.images)
        screen.paintsBackground = false
        screen.takeTheme(of: content)
        let view = hosting(screen)
        view.acceptsFocus = false
        return view
    }

    var screen: Screen? { surface as? Screen }
}
#endif
