import LoomCompiler
import LoomCore
import LoomUI
import XCTest

final class NativeSlotRegistryTests: XCTestCase {
    private final class Measurer: TextMeasurer {
        func measureText(_ element: Element, maxWidth: CGFloat) -> CGSize { .zero }
        func imageSize(_ element: Element) -> CGSize { .zero }
    }

    private final class Host: LoomHost {
        var frame = CGRect.zero
        var bounds: CGRect { CGRect(origin: .zero, size: frame.size) }
        var isHidden = false
        var childHosts: [LoomHost] { children }
        private weak var parent: Host?
        private var children: [Host] = []

        func add(_ child: Host) {
            child.removeFromSuperview()
            child.parent = self
            children.append(child)
        }

        func removeFromSuperview() {
            parent?.children.removeAll { $0 === self }
            parent = nil
        }
    }

    private final class HostedControl: LoomHostedControl {
        var onUpdate: ((HostedControl) -> Void)?
        var onPlacement: (() -> Void)?
        var isDark: Bool?

        override func update(_ element: Element, theme: LoomTheme, animated: Bool) {
            isDark = theme.isDark
            onUpdate?(self)
        }
        override func frame(for rect: CGRect) -> CGRect {
            let callback = onPlacement
            onPlacement = nil
            callback?()
            return rect
        }
    }

    private final class Framed: LoomHostedControl, LoomHostFramedControl {
        var onFrame: (() -> Void)?
        func slotChanged(_ frame: CGRect) { onFrame?() }
    }

    func testUnmountDuringAttachmentOrPlacementDoesNotLeaveAChild() throws {
        let document = try LoomCompiler.compile(#"""
        state text = ""
        VStack { SearchField(text: $text) }
        """#)
        let runtime = LoomRuntime(document: document)
        let element = try XCTUnwrap(runtime.root.children.first)
        XCTAssertEqual(element.kind, .searchField)
        enum Phase: CaseIterable { case factory, attachment, placement }
        for phase in Phase.allCases {
            let parent = Host(), child = Host(), control = Framed(child)
            weak var active: LoomNativeSlotRegistry?
            var changed: ((Value) -> Void)?
            var changes = 0
            let registry = LoomNativeSlotRegistry(host: parent, factory: { _, callback in
                changed = callback
                if phase == .factory { callback(.null) }
                if phase == .placement { control.onFrame = { callback(.null) } }
                return control
            }, attach: { _, _ in
                if phase == .attachment { changed?(.null) }
                parent.add(child)
            }, onChange: { element, _ in
                changes += 1
                active?.unmount(element)
            })
            active = registry
            XCTAssertNil(registry.mount(element, frame: .zero, theme: .light))
            XCTAssertEqual(changes, 1)
            XCTAssertTrue(parent.childHosts.isEmpty)
        }
    }

    private final class Layer: LoomHostLayer {
        var frame = CGRect.zero
        var bounds = CGRect.zero
        var isHidden = false
        func removeFromSuperlayer() {}
    }

    func testNestedLayoutWinsAndAReusedViewStaysWithItsNewOwner() throws {
        try checkHandoff(removeFirst: true)
        try checkHandoff(removeFirst: false)
    }

    private func checkHandoff(removeFirst: Bool) throws {
        let document = try LoomCompiler.compile(#"""
        VStack {
            Media("a")
            Media("b")
        }
        """#)
        let runtime = LoomRuntime(document: document)
        let first = try XCTUnwrap(runtime.root.children.first)
        let second = try XCTUnwrap(runtime.root.children.last)
        XCTAssertFalse(first === second)
        let parent = Host(), child = Host()
        let original = CGRect(x: 0, y: 1, width: 10, height: 20)
        let latest = CGRect(x: 1, y: 2, width: 30, height: 40)
        weak var active: LoomNativeSlotRegistry?
        var replace: (() -> Void)?
        let registry = LoomNativeSlotRegistry(host: parent, factory: { element, change in
            let control = HostedControl(child)
            if element === first {
                replace = { change(.null) }
            } else if removeFirst {
                control.onUpdate = { control in
                    control.onUpdate = nil
                    change(.null)
                }
            } else {
                control.onPlacement = { change(.null) }
            }
            return control
        }, attach: { _, _ in
            parent.add(child)
            let callback = replace
            replace = nil
            callback?()
        }, onChange: { element, _ in
            if element === first {
                if removeFirst { active?.unmount(first) }
                active?.mount(second, frame: original, theme: .light)
                if !removeFirst { active?.unmount(first) }
            } else {
                active?.mount(second, frame: latest, theme: .light)
            }
        })
        active = registry
        XCTAssertNil(registry.mount(first, frame: original, theme: .light))
        XCTAssertTrue(parent.childHosts.first === child)
        XCTAssertEqual(child.frame, latest)
        registry.unmount(second)
        XCTAssertTrue(parent.childHosts.isEmpty)
    }

    private final class Artwork: LoomLayerProvider {
        let nativeContent: LoomHostLayer = Layer()
        weak var host: LoomHost?
        var source = ""
        func attached(to host: LoomHost?) { self.host = host }
        func update(_ element: Element, size: CGSize, scale: CGFloat, space: LoomColorSpace, theme: LoomTheme) {
            source = element.style.image
            nativeContent.frame.size = size
        }
    }

    func testMediaLayerFactoryUsesTheProviderHandles() throws {
        let document = try LoomCompiler.compile(#"VStack { Media("video") }"#)
        let runtime = LoomRuntime(document: document)
        let element = try XCTUnwrap(runtime.root.children.first)
        let artwork = Artwork(), host = Host()
        let factory: LoomHostedLayerFactory = { $0.kind == .media ? artwork : nil }
        let layer = try XCTUnwrap(factory(element))
        let size = CGSize(width: 48, height: 24)
        let space = try XCTUnwrap(LoomColorSpace(name: LoomColorSpace.sRGB))
        layer.mount(in: host)
        layer.update(element, size: size, scale: 2, space: space, theme: .light)
        XCTAssertTrue(layer.mountLayer === artwork.nativeContent)
        XCTAssertTrue(artwork.host === host)
        XCTAssertEqual(layer.mountLayer.frame.size, size)
        XCTAssertEqual(artwork.source, "video")
        layer.mount(in: nil)
        XCTAssertNil(artwork.host)
    }

    func testDocumentMediaMountsAndReusesItsNativeSlot() throws {
        let document = try LoomCompiler.compile("""
        state width = 32
        state source = "cover"
        VStack {
            Media(source).id("slot").frame(width: width, height: 24).onChange { source = newValue; width = 64 }
        }
        """)
        let measurer = Measurer()
        let session = LoomLayoutSession(document: document, measurer: measurer, trust: .app)
        let viewport = CGSize(width: 128, height: 96)
        let first = try XCTUnwrap(session.layout(in: viewport).children.first)
        XCTAssertEqual(first.kind, .media)
        XCTAssertEqual(first.style.id, "slot")
        XCTAssertEqual(first.frame.size, CGSize(width: 32, height: 24))

        let parent = Host(), child = Host(), theme = LoomTheme.light
        let slot = LoomViewSlot(child)
        var updates: [String] = []
        slot.onUpdate = { updates.append($0.style.image) }
        var creations = 0, attachments = 0
        var changed: ((Value) -> Void)?
        let registry = LoomNativeSlotRegistry(host: parent, factory: { element, callback in
            XCTAssertTrue(element === first)
            creations += 1
            changed = callback
            return slot
        }, attach: { host, view in
            XCTAssertTrue(host === parent)
            XCTAssertTrue(view === child)
            guard let host = host as? Host, let view = view as? Host else { return }
            host.add(view)
            attachments += 1
        }, onChange: { element, value in
            XCTAssertTrue(element === first)
            guard let action = element.style.onChange else { return XCTFail("Missing change handler") }
            session.runtime.perform(action: action, on: element, arguments: [value])
        })

        XCTAssertTrue(registry.mount(first, frame: first.frame, theme: theme) === slot)
        XCTAssertTrue(parent.childHosts.first === child)
        XCTAssertEqual(child.frame, first.frame)
        XCTAssertEqual(updates, ["cover"])

        let callback = try XCTUnwrap(changed)
        callback(.string("preview"))
        let next = try XCTUnwrap(session.layout(in: viewport).children.first)
        XCTAssertTrue(next === first)
        XCTAssertEqual(next.style.image, "preview")
        XCTAssertEqual(next.frame.size, CGSize(width: 64, height: 24))
        XCTAssertTrue(registry.mount(next, frame: next.frame, theme: theme) === slot)
        XCTAssertTrue(parent.childHosts.first === child)
        XCTAssertEqual(parent.childHosts.count, 1)
        XCTAssertEqual(child.frame, next.frame)
        XCTAssertEqual(updates, ["cover", "preview"])
        XCTAssertEqual(creations, 1)
        XCTAssertEqual(attachments, 1)

        registry.unmount(next)
        XCTAssertTrue(parent.childHosts.isEmpty)
        callback(.string("stale"))
        XCTAssertEqual(session.runtime.value(of: "source"), .string("preview"))
    }

    func testReusedControlReceivesTheCurrentContextTheme() throws {
        let runtime = LoomRuntime(document: try LoomCompiler.compile("VStack { Media(\"cover\") }"))
        let element = try XCTUnwrap(runtime.root.children.first)
        let host = Host(), child = Host()
        let control = HostedControl(child)
        let registry = LoomNativeSlotRegistry(host: host, factory: { _, _ in control },
                                              attach: { _, _ in host.add(child) }, onChange: { _, _ in })
        var context = LoomUIContext(theme: .dark, localize: { $0 })
        XCTAssertTrue(registry.mount(element, frame: .zero, theme: context.theme) === control)
        XCTAssertEqual(control.isDark, true)
        context.theme = .light
        XCTAssertTrue(registry.mount(element, frame: .zero, theme: context.theme) === control)
        XCTAssertEqual(control.isDark, false)
        XCTAssertTrue(host.childHosts.first === child)
    }

    func testReplacingTheHostedControlViewMovesTheMountAndPreservesReentrantUnmount() throws {
        let document = try LoomCompiler.compile("VStack { Media(\"cover\") }")
        let runtime = LoomRuntime(document: document)
        let element = try XCTUnwrap(runtime.root.children.first)
        let parent = Host(), original = Host(), external = Host(), duringUpdate = Host(), rejected = Host()
        let control = HostedControl(original), theme = LoomTheme.light
        var callback: ((Value) -> Void)?
        var creations = 0
        weak var activeRegistry: LoomNativeSlotRegistry?
        let registry = LoomNativeSlotRegistry(host: parent, factory: { _, changed in
            creations += 1
            callback = changed
            return control
        }, attach: { host, view in
            guard let host = host as? Host, let view = view as? Host else { return XCTFail("Unexpected host") }
            host.add(view)
        }, onChange: { element, _ in
            activeRegistry?.unmount(element)
        })
        activeRegistry = registry
        let initialFrame = CGRect(x: 1, y: 2, width: 30, height: 24)
        XCTAssertTrue(registry.mount(element, frame: initialFrame, theme: theme) === control)
        XCTAssertTrue(parent.childHosts.first === original)
        XCTAssertEqual(original.frame, initialFrame)

        control.nativeHost = external
        control.onUpdate = { _ in
            XCTAssertEqual(parent.childHosts.count, 1)
            XCTAssertTrue(parent.childHosts.first === external)
        }
        let externalFrame = initialFrame.offsetBy(dx: 5, dy: 6)
        XCTAssertTrue(registry.mount(element, frame: externalFrame, theme: theme) === control)
        XCTAssertEqual(external.frame, externalFrame)
        XCTAssertEqual(original.frame, initialFrame)

        control.onUpdate = { $0.nativeHost = duringUpdate }
        let latestFrame = initialFrame.offsetBy(dx: 10, dy: 12)
        XCTAssertTrue(registry.mount(element, frame: latestFrame, theme: theme) === control)
        XCTAssertEqual(parent.childHosts.count, 1)
        XCTAssertTrue(parent.childHosts.first === duringUpdate)
        XCTAssertEqual(duringUpdate.frame, latestFrame)
        XCTAssertEqual(external.frame, externalFrame)
        XCTAssertEqual(creations, 1)

        let change = try XCTUnwrap(callback)
        control.onUpdate = {
            $0.nativeHost = rejected
            change(.null)
        }
        XCTAssertNil(registry.mount(element, frame: latestFrame, theme: theme))
        XCTAssertTrue(parent.childHosts.isEmpty)
        XCTAssertEqual(rejected.frame, .zero)
    }
}
