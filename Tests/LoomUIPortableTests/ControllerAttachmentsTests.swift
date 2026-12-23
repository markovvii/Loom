import XCTest
@testable import LoomUI

final class ControllerAttachmentsTests: XCTestCase {
    private final class Token {
        let onDeinit: () -> Void
        init(_ onDeinit: @escaping () -> Void = {}) { self.onDeinit = onDeinit }
        deinit { onDeinit() }
    }

    private enum First: LoomControllerAttachmentKey { typealias Value = Token }
    private enum Second: LoomControllerAttachmentKey { typealias Value = Token }

    func testKeysAreIndependentAndClear() {
        let attachments = LoomControllerAttachments(), token = Token()
        attachments[First.self] = token
        XCTAssertTrue(attachments[First.self] === token)
        XCTAssertNil(attachments[Second.self])
        attachments[First.self] = nil
        XCTAssertNil(attachments[First.self])
    }

    func testAReplacedValueCanUseTheAttachmentsWhileItGoesAway() {
        let attachments = LoomControllerAttachments()
        var seen: Token?
        attachments[First.self] = Token { [weak attachments] in seen = attachments?[Second.self] }
        let second = Token()
        attachments[Second.self] = second
        attachments[First.self] = nil
        XCTAssertTrue(seen === second)
    }
}
