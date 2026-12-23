import Foundation
@testable import LoomCore
import XCTest

final class TextMorphStepsTests: XCTestCase {
    private func text(_ string: String, x: CGFloat = 0, width: CGFloat = 10, style: Int = 0) -> LoomTextMorph.Text {
        var text = LoomTextMorph.Text(string)
        for letter in LoomTextMorph.letters(of: string) {
            text.add(letter, line: 0, frame: CGRect(x: x + CGFloat(letter.units.lowerBound) * width, y: 0, width: width, height: 20), baseline: 15, style: style)
        }
        return text
    }

    private func morph(_ old: LoomTextMorph.Text, _ new: LoomTextMorph.Text, shift: CGPoint = .zero, curve: LoomCurve? = nil, interrupting running: LoomTextMorph? = nil, at time: Double = 0) throws -> LoomTextMorph {
        try XCTUnwrap(LoomTextMorph(from: old, to: new, sameInk: true, shift: shift, curve: curve, interrupting: running, at: time))
    }

    func testLettersSkipSpacesAndCountBytesAndUnits() {
        let letters = LoomTextMorph.letters(of: "a é👍🏽б")
        XCTAssertEqual(letters.map(\.bytes), [0..<1, 2..<4, 4..<12, 12..<14])
        XCTAssertEqual(letters.map(\.units), [0..<1, 2..<3, 3..<7, 7..<8])
        XCTAssertTrue(LoomTextMorph.letters(of: " \n").isEmpty)
    }

    func testKeptLettersStayVisibleWhileOnlyTheNewOnesFadeIn() throws {
        let morph = try morph(text("Follow"), text("Following"), shift: CGPoint(x: 12, y: 0))
        let start = morph.steps(at: 0)
        XCTAssertEqual(start.map(\.letter), [0, 1, 2, 3, 4, 5])
        XCTAssertTrue(start.allSatisfy { $0.isNew && $0.pose == LoomTextMorph.Pose(x: 12) })
        let middle = morph.steps(at: 0.15)
        XCTAssertEqual(middle.map(\.letter), Array(0..<9))
        XCTAssertTrue(middle.prefix(6).allSatisfy { $0.pose.opacity == 1 && $0.pose.x > 0 && $0.pose.x < 12 })
        XCTAssertTrue(middle.suffix(3).allSatisfy { $0.pose.opacity > 0 && $0.pose.opacity < 1 && $0.pose.y > 0 && $0.pose.scale < 1 })
        XCTAssertTrue(morph.isRunning(at: 0.31))
        XCTAssertFalse(morph.isRunning(at: 0.33))
        XCTAssertTrue(morph.steps(at: 0.33).allSatisfy { $0.isNew && $0.pose == .rest })
    }

    func testRemovedLettersLeaveFromTheirOldPlace() throws {
        let morph = try morph(text("Following"), text("Follow"), shift: CGPoint(x: -6, y: 4))
        let leaving = morph.steps(at: 0).filter { !$0.isNew }
        XCTAssertEqual(leaving.map(\.letter), [6, 7, 8])
        XCTAssertTrue(leaving.allSatisfy { $0.pose == LoomTextMorph.Pose(x: -6, y: 4) })
        XCTAssertTrue(morph.steps(at: 0.06).filter { !$0.isNew }.allSatisfy { $0.pose.y < 4 && $0.pose.scale < 1 && $0.pose.opacity < 1 })
        XCTAssertTrue(morph.steps(at: 0.12).allSatisfy(\.isNew))
    }

    func testALetterOfAnotherStyleCrossfadesOnItsWay() throws {
        let steps = try morph(text("a"), text("a", x: 20, style: 1)).steps(at: 0.05)
        XCTAssertEqual(steps.map(\.isNew), [false, true])
        XCTAssertEqual(steps[0].pose.opacity + steps[1].pose.opacity, 1, accuracy: 1e-9)
        XCTAssertEqual(steps[0].pose.x - 20, steps[1].pose.x, accuracy: 1e-9)
    }

    func testDelayedLinesAndRestyledLettersKeepTheirOwnTimingAndOrder() throws {
        func lines(_ string: String, style: Int) -> LoomTextMorph.Text {
            var value = LoomTextMorph.Text(string)
            for (index, letter) in LoomTextMorph.letters(of: string).enumerated() {
                let line = index / 2
                let frame = CGRect(x: index % 2 * 10, y: line * 20, width: 10, height: 20)
                value.add(letter, line: line, frame: frame, baseline: frame.maxY - 5, style: style)
            }
            return value
        }
        let curve = LoomCurve(kind: .bezier(0.22, 1, 0.36, 1), duration: 0.32 * 0.35, delay: 0.05)
        let change = try morph(lines("ab cd ef", style: 0), lines("xy cd uv", style: 1), curve: curve)
        let restyled = try morph(text("cd"), text("cd", style: 1), curve: curve)
        let steps = change.steps(at: 0.125)
        XCTAssertEqual(steps.map(\.letter), [4, 5, 2, 3, 2, 3, 0, 1])
        XCTAssertEqual(steps.map(\.isNew), [false, false, false, false, true, true, true, true])
        XCTAssertEqual(steps.dropFirst(2).prefix(4).map(\.pose), restyled.steps(at: 0.125).map(\.pose))
        XCTAssertEqual(change.steps(at: 0.18).map(\.letter), [2, 3, 0, 1, 4, 5])
    }

    func testAnInterruptedMorphGoesOnFromTheShownLetters() throws {
        let first = try morph(text("Follow"), text("Following"), shift: CGPoint(x: 12, y: 0))
        let shown = first.steps(at: 0.12)
        let next = try morph(text("Following"), text("Follows"), interrupting: first, at: 0.12).steps(at: 0.12)
        XCTAssertEqual(next.filter(\.isNew).map(\.pose), shown.prefix(6).map(\.pose))
        XCTAssertEqual(next.filter { !$0.isNew }.map(\.pose), shown.suffix(3).map(\.pose))
        let settled = try morph(text("Following"), text("Follows"), interrupting: first, at: 1).steps(at: 1)
        XCTAssertTrue(settled.allSatisfy { $0.pose == .rest })
    }

    func testTheAnimationOfTheViewMovesTheLetters() throws {
        let curve = LoomCurve(kind: .timing("linear"), duration: 0.4, delay: 0.1)
        let morph = try morph(text("ab"), text("ab c"), shift: CGPoint(x: 10, y: 0), curve: curve)
        XCTAssertEqual(morph.steps(at: 0.1)[0].pose.x, 10)
        XCTAssertEqual(morph.steps(at: 0.3)[0].pose.x, 5, accuracy: 1e-9)
        XCTAssertTrue(morph.isRunning(at: 0.49))
        XCTAssertFalse(morph.isRunning(at: 0.51))
    }

    func testEmptyAndVeryLongTextsDoNotMorph() {
        func starts(_ old: String, _ new: String) -> Bool { LoomTextMorph(from: text(old), to: text(new), sameInk: true, shift: .zero, curve: nil, at: 0) != nil }
        XCTAssertFalse(starts("", "a"))
        XCTAssertFalse(starts("a", " "))
        XCTAssertTrue(starts(String(repeating: "a", count: 300), String(repeating: "a", count: 300)))
        XCTAssertFalse(starts(String(repeating: "a", count: 300), String(repeating: "a", count: 301)))
    }
}
