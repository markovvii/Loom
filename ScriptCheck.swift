import Dispatch
#if os(Windows)
import ucrt
#elseif canImport(Darwin)
import Darwin
#else
import Glibc
#endif

private typealias Script = LoomSpellingScript

private let tags = [
    "en_US", "en-GB", "ru_RU", "de-DE", "fr_CA", "zh-Hans-CN", "ja-JP", "ar_SA",
    "en", "pt-BR", "es_MX", "en_US", "uk-UA", "fr_FR", "he-IL", "ko_KR",
    "it-IT", "de_AT", "pl_PL", "hi-IN", "en-AU", "nl_NL", "sr-Latn-RS", "el_GR",
    "en-US", "tr_TR", "zh_Hant_TW", "sv-SE", "fa_IR", "sr_Cyrl_RS", "ru-RU", "es_ES"
]
private let languages = [
    "en", "ru", "de", "fr", "it", "es", "zh", "ja", "pt", "ar", "en", "uk", "tr", "pl",
    "he", "hi", "nl", "ko", "sv", "el", "en", "fa", "sr", "ca", "de", "fr", "ru", "en",
    "cs", "hu", "ro", "id"
]
private let paragraph = Array(String(repeating:
    "Open the window. «Открыть окно?» — “Sure!” שלום, עולם. 123 🙂 e\u{301} 한글. مرحبا! ",
    count: 128).utf16)

private func id(_ value: Script?) -> UInt8 {
    switch value {
    case nil: return 0
    case .latin: return 1
    case .greek: return 2
    case .cyrillic: return 3
    case .armenian: return 4
    case .hebrew: return 5
    case .arabic: return 6
    case .devanagari: return 7
    case .bengali: return 8
    case .gurmukhi: return 9
    case .gujarati: return 10
    case .tamil: return 11
    case .telugu: return 12
    case .kannada: return 13
    case .malayalam: return 14
    case .sinhala: return 15
    case .georgian: return 16
    case .hangul: return 17
    }
}

private func fail(_ message: String) -> Never {
    print(message)
    exit(2)
}

@inline(never)
private func typing(_ letters: [UInt16]) -> UInt64 {
    let scripts: [Script?] = [nil] + Array(Set(letters.compactMap { Script($0) }))
    return scripts.reduce(UInt64(0)) { $0 | (1 << id($1)) }
}

private func verify() {
    guard Script.allCases.map({ id($0) }) == Array(UInt8(1)...17) else { fail("Unexpected script order") }
    for start in stride(from: 0, to: 65536, by: 256) {
        let row = (start..<(start + 256)).map { 65 + id(Script(UInt16($0))) }
        print("units\t\(start)\t\(String(decoding: row, as: UTF8.self))")
    }
    var seen = Set<[UInt8]>()
    func check(_ input: String) {
        guard seen.insert(Array(input.utf8)).inserted else { return }
        let hex = input.utf8.map { String($0 >> 4, radix: 16) + String($0 & 15, radix: 16) }.joined()
        print("text\t\(hex)\t\(id(Script(tag: input)))\t\(id(Script(language: input)))")
    }
    for input in tags + languages { check(input) }
    let names = "el ru uk be bg mk sr kk ky tg tt mn ba cv os sah rue ce kv udm hy he iw yi ar fa ur ug ps ckb sd hi mr ne sa bho mai bn as pa gu ta te kn ml si ka ko th lo km my bo ja zh en zz und"
    for name in names.split(separator: " ") {
        let language = String(name)
        for text in [language, language.uppercased(), language.capitalizedFirst, language + "-ZZ",
                     "__" + language + "--_", language + "_Latn", language + "-Cyrl",
                     language + "-Arab", language + "_Mong", language + ".UTF-8"] { check(text) }
    }
    for a in UInt8(97)...122 {
        for b in UInt8(97)...122 { check(String(decoding: [a, b], as: UTF8.self)) }
    }
    for text in [
        "", "-", "_", "--__", " ", " RU ", "ru ", "RU.utf-8", "C", "POSIX", "sr_RS@latin",
        "sr_RS.UTF-8@latin", "zh-Hant-HK", "zh---Hans__CN", "iw-IL", "de-CH-1901",
        "en-US-u-ca-gregory", "en-x-Cyrl", "latn", "latin", "cyrl", "arab", "mong",
        "-ru--latIN-", "ru_Latnfoo", "ru-Cyrl-Cyrl", "ru_LATIN_Cyrl_Latn", "pa-Arab-PK",
        "az_Arab_IR", "mn-Mong-CN", "und-Arab", "th_Latn", "ko_Kore", "ja_Jpan",
        "русский", "中文", "العربية", "עברית", "हिन्दी", "ไทย", "日-ARAB", "🍏_Cyrl",
        "Ko", "KK", "İW", "ıw", "a\u{301}r", "ru-\u{301}Latn", "ru_\u{FE0F}Latn",
        "ru-\u{200D}Latn", "ru\u{2011}latn", "ru\u{0}foo", "zh\u{0}-Latn", "ru\n",
        "ru-ℒatn", String(repeating: "_", count: 1024) + "ko", String(repeating: "a", count: 1025)
    ] { check(text) }
    func priority(_ tokens: [String], _ expected: Script?, _ prefix: [String] = []) {
        if tokens.isEmpty {
            let input = "el-" + prefix.joined(separator: "_")
            guard Script(tag: input) == expected else { fail("Script precedence failed for \(input)") }
            check(input)
        } else {
            for index in tokens.indices {
                var rest = tokens
                let part = rest.remove(at: index)
                priority(rest, expected, prefix + [part])
            }
        }
    }
    priority(["MOnG"], nil)
    priority(["aRaB", "Mong"], .arabic)
    priority(["cYrl", "Arab", "Mong"], .cyrillic)
    for latin in ["lAtN", "lATin"] { priority([latin, "cYrl", "Arab", "Mong"], .latin) }
    guard Script(tag: "") == nil, Script(language: "") == .latin else { fail("Unexpected empty input") }
    print("paragraph\t\(paragraph.count)\t\(typing(paragraph))")
}

private extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}

@inline(never)
private func tagPass(_ inputs: [String], _ seed: UInt64) -> UInt64 {
    var sum = seed
    for input in inputs { sum = sum &* 31 &+ UInt64(id(Script(tag: input))) }
    return sum
}

@inline(never)
private func languagePass(_ inputs: [String], _ seed: UInt64) -> UInt64 {
    var sum = seed
    for input in inputs { sum = sum &* 31 &+ UInt64(id(Script(language: input))) }
    return sum
}

private func bench(_ scale: Int) {
    func measure(_ name: String, _ passes: Int, _ size: Int, _ work: (UInt64) -> UInt64) {
        var digest: UInt64 = 1
        for _ in 0..<(passes / 8) { digest = work(digest) }
        let start = DispatchTime.now().uptimeNanoseconds
        for _ in 0..<(passes * scale) { digest = work(digest) }
        let elapsed = DispatchTime.now().uptimeNanoseconds - start
        print("\(name)\t\(passes * scale * size)\t\(elapsed)\t\(digest)")
    }
    measure("tag", 4096, tags.count) { tagPass(tags, $0) }
    measure("language", 16384, languages.count) { languagePass(languages, $0) }
    measure("paragraph", 512, 1) { $0 &* 31 &+ typing(paragraph) }
}

@main
struct ScriptCheck {
    static func main() {
        let args = CommandLine.arguments
        if args.count == 2, args[1] == "verify" {
            verify()
        } else if (2...3).contains(args.count), args[1] == "bench",
                  let scale = Int(args.count == 3 ? args[2] : "1"), scale > 0 {
            bench(scale)
        } else {
            fail("Use verify or bench [positive scale]")
        }
    }
}
