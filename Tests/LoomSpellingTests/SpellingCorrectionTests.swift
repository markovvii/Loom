@testable import LoomSpelling
import XCTest

final class SpellingCorrectionTests: XCTestCase {
    private func finished(_ text: String) -> String? { LoomSpellingWord.finished(in: Array(text.utf16)).map { ($0.startsSentence ? "^" : "") + $0.word.text } }

    func testAWordIsFinishedByTheFirstSpaceAfterIt() {
        XCTAssertEqual(["teh", "teh ", "teh  ", "one teh ", "one teh\n", "One. Teh ", "one (teh), ", "one \"teh.\" ", "said: «teh» "].map(finished),
                       [nil, "^teh", nil, "teh", "teh", "^Teh", "teh", "teh", "teh"])
        XCTAssertEqual(finished("Fine!\u{201D} Teh "), "^Teh")
        XCTAssertEqual(finished("привет мри\u{A0}"), "мри")
    }

    func testCodeAddressesTagsAndJoinedWordsAreNotFinished() {
        for text in ["@teh ", "#teh ", "/teh ", ":teh: ", "`teh` ", "teh_one ", "x=teh ", "wrold.com ", "https://teh.com ", "teh/one ", "well-knwon ", "v2teh ", "TEH ", "teh👍 ", " ", ""] {
            XCTAssertNil(finished(text), text)
        }
        XCTAssertNil(finished(String(repeating: "a", count: 300) + " "))
        XCTAssertEqual(finished(String(repeating: "a", count: 256) + " ")?.count, 257)
    }

    func testOnlyAClearlyMeantWordIsChosen() {
        func choice(_ word: String, _ found: String...) -> String? { SpellingCorrection.choice(for: word, among: found) }
        XCTAssertEqual(choice("teh", "tech", "the", "eh"), "the")
        XCTAssertEqual(choice("Teh", "the"), "The")
        XCTAssertEqual(choice("dont", "don", "don't", "dent"), "don't")
        XCTAssertEqual(choice("paris", "pairs", "Paris"), "Paris")
        XCTAssertEqual(choice("adress", "address", "dress"), "address")
        XCTAssertEqual(choice("untill", "until", "untilled"), "until")
        XCTAssertEqual(choice("seperate", "separate", "desperate"), "separate")
        XCTAssertEqual(choice("превет", "привет", "предмет"), "привет")
        XCTAssertNil(choice("wich", "which", "witch", "wish"))
        XCTAssertNil(choice("lol", "loll", "lo"))
        XCTAssertNil(choice("infact", "in fact", "infect"))
        XCTAssertNil(choice("alot", "a lot", "allot"))
        XCTAssertNil(choice("hte"))
        XCTAssertNil(choice("xello", "hello"))
        XCTAssertNil(choice("tommorow", "tomorrow"))
        XCTAssertNil(choice("hello", "hello"))
    }

    func testTheOrderOfTheSuggestionsDoesNotMatter() {
        let found = ["tech", "the", "eh", "ten", "tea"]
        for shift in found.indices { XCTAssertEqual(SpellingCorrection.choice(for: "teh", among: Array(found[shift...] + found[..<shift])), "the") }
        XCTAssertNil(SpellingCorrection.choice(for: "acress", among: ["access", "across", "actress"]))
    }

    func testNamesAndCapitalsStay() {
        XCTAssertEqual(["teh", "Teh", "TEH", "iPone"].map { SpellingCorrection.mayChange($0, startsSentence: false) }, [true, false, false, false])
        XCTAssertEqual(["teh", "Teh", "TEH", "iPone"].map { SpellingCorrection.mayChange($0, startsSentence: true) }, [true, true, false, false])
    }

    func testTheCheckerAsksItsDictionariesAndItsService() throws {
        final class Service: LoomSpellingService {
            var onNews: ((LoomSpellingNews) -> Void)?
            var asked: [String] = []
            func check(_ word: String, _ script: LoomSpellingScript) {}
            func suggestions(for word: String, _ script: LoomSpellingScript, limit: Int, isWanted: @escaping @Sendable () -> Bool, done: @escaping ([String]) -> Void) {
                asked.append(word)
                done(["world"])
            }
            func learn(_ word: String, _ script: LoomSpellingScript, done: @escaping (Bool) -> Void) { done(true) }
        }
        let english = try SpellingSamples.english(), service = Service()
        let own = LoomSpellingChecker { _, done in done([english]) }, served = LoomSpellingChecker(service: service) { _, done in done([]) }
        let word = try XCTUnwrap(LoomSpellingWord.words(in: "wrold").first), name = try XCTUnwrap(LoomSpellingWord.words(in: "Wrold").first)
        for checker in [own, served] {
            var answers: [String?] = []
            _ = checker.misspellings(among: [word])
            checker.correction(for: word, startsSentence: false) { answers.append($0) }
            checker.correction(for: name, startsSentence: true) { answers.append($0) }
            checker.correction(for: name, startsSentence: false) { answers.append($0) }
            XCTAssertEqual(answers, ["world", "World", nil])
        }
        XCTAssertEqual(service.asked, ["wrold", "Wrold"])
    }
}
