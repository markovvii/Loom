#if os(Linux) || os(Windows)
import LoomCore
@_spi(LoomDesktop) import LoomUI

final class DesktopSecretInput: LoomSecretHolder {
    let field = LoomSecretField()
    private weak var screen: Screen?
    private weak var element: Element?
    private let name: String
    private var codeLimit: Int?

    init(screen: Screen, name: String) {
        self.screen = screen
        self.name = name
    }

    private var mounted: Element? {
        guard let element, element.style.secretField == name, screen?.fieldIsVisible(element) == true else { return nil }
        return element
    }

    var secretText: String { screen?.painter.texts[.secret(name)] ?? "" }

    func setSecretText(_ text: String) {
        guard mounted != nil else { return }
        screen?.setText(.secret(name), text)
    }

    func submitSecretText() {
        if let e = mounted { screen?.submit(e, secretText) }
    }

    func refresh(canAttach: Bool) {
        guard let screen else { return }
        if field.isAttached, mounted == nil {
            field.detach(self)
            element = nil
            codeLimit = nil
            screen.setText(.secret(name), "")
        }
        guard let current = mounted ?? (canAttach ? screen.input(name, secretOnly: true) : nil) else { return }
        element = current
        if current.kind == .codeField, codeLimit != Field.limit(current) {
            codeLimit = Field.limit(current)
            screen.setText(.secret(name), secretText)
        }
        guard canAttach, !field.isAttached else { return }
        field.attach(self) { [weak self] in
            guard let e = self?.mounted, !e.style.disabled else { return false }
            return self?.screen?.focus(e, selectAll: false) == true
        }
    }
}
#endif
