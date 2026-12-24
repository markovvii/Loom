#if LOOM_PORTABLE && !canImport(CoreText)
import Foundation
import LoomCore
import LoomGeometry

public protocol LoomDrawingContext: AnyObject {
    var boundingBoxOfClipPath: CGRect { get }
    func saveGState()
    func restoreGState()
    func translateBy(x: CGFloat, y: CGFloat)
    func scaleBy(x: CGFloat, y: CGFloat)
    func concatenate(_ transform: CGAffineTransform)
    func clip(to rect: CGRect)
    func setFillColor(_ color: LoomColor)
    func fill(_ rect: CGRect)
}

public enum LoomLabelAlignment: Int {
    case left, right, center, justified, natural

    var text: LoomTextAlignment {
        switch self {
        case .left, .justified: return .leading
        case .right: return .trailing
        case .center: return .center
        case .natural: return .natural
        }
    }
}

public enum LoomLabelLineBreak: Int {
    case byWordWrapping, byCharWrapping, byClipping, byTruncatingHead, byTruncatingTail, byTruncatingMiddle
}

public final class LoomCoreTextBackend {
    static let alignmentKey = NSAttributedString.Key("LoomAlignment")
    static let spacerKey = NSAttributedString.Key("CTRunDelegate")

    public struct Label: Equatable {
        private let storage: NSAttributedString

        public static let empty = Label(input: NSAttributedString(string: ""))

        public init(_ text: String, font: LoomFont, color: LoomColor? = nil, alignment: LoomLabelAlignment? = nil, lineBreak: LoomLabelLineBreak? = nil, kern: CGFloat? = nil) {
            var span = Span(text, font: font, color: color)
            span.alignment = alignment
            span.kern = kern
            self.init(spans: [span], color: nil)
        }

        public init(input: NSAttributedString) { storage = NSAttributedString(attributedString: input) }

        public init(spans: [Span]) { self.init(spans: spans, color: .black) }

        public init(spans: [Span], color: LoomColor?) {
            let result = NSMutableAttributedString(string: "")
            for span in spans where !span.text.isEmpty { result.append(NSAttributedString(string: span.text, attributes: span.fields(fallback: color))) }
            storage = result
        }

        public static func markdown(_ text: String, font: LoomFont, boldFont: LoomFont, color: LoomColor, linkColor: LoomColor) -> Self {
            let parsed = LoomMarkdown.parse(text)
            let result = NSMutableAttributedString(string: parsed.string, attributes: [.font: font, .foregroundColor: color])
            for range in parsed.bold where NSMaxRange(range) <= result.length { result.addAttribute(.font, value: boldFont, range: range) }
            for link in parsed.links where NSMaxRange(link.range) <= result.length {
                result.addAttribute(.link, value: link.target, range: link.range)
                result.addAttribute(.foregroundColor, value: linkColor, range: link.range)
            }
            return Self(input: result)
        }

        public var string: String { storage.string }
        public var length: Int { storage.length }
        public var bridged: NSAttributedString { storage }
        public var firstFont: LoomFont? { length == 0 ? nil : LoomFont.attribute(storage.attribute(.font, at: 0, effectiveRange: nil)) }
        public var firstColor: LoomColor? { foreground(at: 0) }
        public var size: CGSize { stacked(width: .greatestFiniteMagnitude)?.size ?? .zero }
        public var typesetter: LoomClusterBreaker { cluster.breaker() }
        public var line: LoomShapedLine { typesetter.rest(at: 0) }

        public func foreground(at index: Int) -> LoomColor? {
            index >= 0 && index < length ? storage.attribute(.foregroundColor, at: index, effectiveRange: nil) as? LoomColor : nil
        }

        public func replacingForeground(_ color: LoomColor) -> Self {
            let result = NSMutableAttributedString(attributedString: storage)
            result.addAttribute(.foregroundColor, value: color, range: NSRange(location: 0, length: result.length))
            return Self(input: result)
        }

        public func layout(width: CGFloat, lineLimit: Int? = nil, alignment: LoomTextAlignment = .leading, truncation: LoomLineTruncation = .end) -> LoomHostTextLayout? {
            host(stacked(width: width, lineLimit: lineLimit, alignment: alignment, truncation: truncation))
        }

        public func singleLine(maxWidth: CGFloat) -> LoomHostTextLayout? {
            host(stacked(width: maxWidth, alignment: .center, mode: .singleLine))
        }

        public func hostLayout(
            lines: [LoomShapedLine], origins: [CGPoint], size: CGSize, lineHeight: CGFloat, paletteIdentity: Int,
            fills: [(rect: CGRect, color: LoomColor)] = [], spoilers: [(range: NSRange, rect: CGRect)] = [],
            spoilerColor: LoomColor? = nil, emojis: [(range: NSRange, id: String, rect: CGRect)] = [],
            lineFills: [[(rect: CGRect, color: LoomColor)]] = [], onSpoilerReveal: (() -> Void)? = nil
        ) -> LoomHostTextLayout? {
            LoomHostTextLayout(lines: lines, origins: origins, size: size, lineHeight: lineHeight, string: string,
                               paletteIdentity: paletteIdentity, supported: lines.count == origins.count, fills: fills, spoilers: spoilers,
                               spoilerColor: spoilerColor, emojis: emojis, lineFills: lineFills, onSpoilerReveal: onSpoilerReveal)
        }

        var cluster: LoomClusterText {
            var runs: [LoomClusterText.Run] = []
            let source = string as NSString
            var font = firstFont ?? .systemFont(ofSize: 12)
            storage.enumerateAttributes(in: NSRange(location: 0, length: length)) { fields, range, _ in
                font = LoomFont.attribute(fields[.font]) ?? font
                var style = LoomClusterStyle(font: font, color: fields[.foregroundColor] as? LoomColor, kern: Self.number(fields[.kern]),
                                             strikethrough: Self.number(fields[.strikethroughStyle]) != 0, underline: Self.number(fields[.underlineStyle]) != 0)
                style.attachment = (fields[LoomCoreTextBackend.spacerKey] as? Spacer)?.width
                runs.append(.init(source.substring(with: range), style: style))
            }
            return LoomClusterText(runs, shaper: LoomTextShapers.current)
        }

        func stacked(width: CGFloat, lineLimit: Int? = nil, alignment: LoomTextAlignment = .leading, truncation: LoomLineTruncation = .end, mode: LoomTextLineMode = .standard) -> LoomStackedLines? {
            LoomStackedLines(cluster, maxWidth: width, alignment: alignment, lineLimit: lineLimit, truncation: truncation, mode: mode)
        }

        private func host(_ stacked: LoomStackedLines?) -> LoomHostTextLayout? {
            stacked.flatMap {
                LoomHostTextLayout(lines: $0.lines, origins: $0.origins, size: $0.size, lineHeight: $0.lineHeight, string: string, paletteIdentity: 0, supported: true)
            }
        }

        private static func number(_ value: Any?) -> CGFloat {
            switch value {
            case let value as CGFloat: return value
            case let value as Double: return CGFloat(value)
            case let value as Int: return CGFloat(value)
            case let value as NSNumber: return CGFloat(value.doubleValue)
            default: return 0
            }
        }
    }

    public final class LabelLayout {
        public let label: Label
        public let lineLimit: Int
        public let truncation: LoomLineTruncation
        public let width: CGFloat
        public let alignment: LoomTextAlignment
        public let lines: [LoomShapedLine]
        public let origins: [CGPoint]
        public let size: CGSize
        public let lineHeight: CGFloat

        public init(_ label: Label, lineLimit: Int = 1, truncation: LoomLineTruncation = .end, width: CGFloat = .greatestFiniteMagnitude, alignment: LoomTextAlignment = .leading) {
            self.label = label
            self.lineLimit = lineLimit
            self.truncation = truncation
            self.width = width
            self.alignment = alignment
            let shaped = label.stacked(width: width, lineLimit: lineLimit, alignment: alignment, truncation: truncation)
            lines = shaped?.lines ?? []
            origins = shaped?.origins ?? []
            size = shaped?.size ?? .zero
            lineHeight = shaped?.lineHeight ?? 0
        }

        public static func reusing(_ previous: LabelLayout?, _ label: Label, lineLimit: Int = 1, truncation: LoomLineTruncation = .end, width: CGFloat = .greatestFiniteMagnitude, alignment: LoomTextAlignment = .leading) -> LabelLayout {
            if let previous, previous.lineLimit == lineLimit, previous.truncation == truncation, previous.width == width, previous.alignment == alignment, previous.label == label {
                return previous
            }
            return LabelLayout(label, lineLimit: lineLimit, truncation: truncation, width: width, alignment: alignment)
        }

        public var numberOfLines: Int { lines.count }

        public var firstLine: (line: LoomShapedLine, frame: CGRect)? {
            guard let line = lines.first, let origin = origins.first else { return nil }
            return (line, CGRect(x: 0, y: origin.y, width: ceil(line.metrics.inkWidth), height: lineHeight))
        }

        public var firstLineWidth: CGFloat { firstLine?.frame.width ?? 0 }

        public func penOffset(_ line: LoomShapedLine, width: CGFloat) -> CGFloat { line.pen(flush: alignment == .center ? 0.5 : 0, width: width) }
    }

    public static func line(_ text: String, font: LoomFont? = nil, ink: LoomColor? = nil, kern: CGFloat? = nil, fromContext: Bool = false) -> LoomShapedLine {
        Label(text, font: font ?? .systemFont(ofSize: 12), color: fromContext ? nil : ink, kern: kern).line
    }

    public static func fittedLine(_ text: String, font: LoomFont, ink: LoomColor? = nil, kern: CGFloat? = nil, width: CGFloat) -> LoomShapedLine {
        let full = Label(text, font: font, color: ink, kern: kern)
        return full.stacked(width: width, mode: .singleLine)?.lines.first ?? full.line
    }
}

extension LoomCoreTextBackend.Label {
    public struct Spacer: Hashable {
        public let width: CGFloat
        public let ascent: CGFloat
        public let descent: CGFloat

        public init(width: CGFloat, ascent: CGFloat, descent: CGFloat) {
            self.width = width
            self.ascent = ascent
            self.descent = descent
        }
    }

    public struct Span {
        public var text: String
        public var font: LoomFont?
        public var color: LoomColor?
        public var background: LoomColor?
        public var underline = false
        public var strikethrough = false
        public var baseline: Double?
        public var link: String?
        public var linkValue: Any?
        public var spacer: Spacer?
        public var alignment: LoomLabelAlignment?
        public var underlineStyle: Int?
        public var strikeStyle: Int?
        public var inkFromContext = false
        public var identity: Int?
        public var kern: CGFloat?

        public init(_ text: String, font: LoomFont?, color: LoomColor? = nil, underline: Bool = false) {
            self.color = color
            self.underline = underline
            self.text = text
            self.font = font
        }

        public func replacingText(_ text: String, font: LoomFont? = nil) -> Self {
            var result = self
            result.text = text
            if let font { result.font = font }
            return result
        }

        fileprivate func fields(fallback: LoomColor?) -> [NSAttributedString.Key: Any] {
            var fields: [NSAttributedString.Key: Any] = [:]
            fields[.font] = font
            fields[.foregroundColor] = inkFromContext ? nil : color ?? fallback
            fields[.init("LoomSpanIdentity")] = identity
            fields[LoomCoreTextBackend.alignmentKey] = alignment
            fields[.underlineStyle] = underline ? 1 : underlineStyle
            fields[.strikethroughStyle] = strikethrough ? 1 : strikeStyle
            fields[.backgroundColor] = background
            fields[.baselineOffset] = baseline
            fields[.link] = linkValue ?? link
            fields[LoomCoreTextBackend.spacerKey] = spacer
            fields[.kern] = kern
            return fields
        }
    }
}
#endif
