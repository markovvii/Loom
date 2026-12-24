import Foundation
import LoomCore

final class TextRoll {
    struct Digit {
        let steps: Int
        let left: Double
        let advance: Double
        let height: Double
        let rise: Double
        let span: Int
    }

    private struct Glyph: Hashable {
        let span: Int
        let value: Int
    }

    private var link: ElementLink
    private var playback = TextRollPlayback()
    private var shown: (block: TextBlock, text: String)?
    private var measured: (block: TextBlock, turns: Int)?
    private var glyphs: [Glyph: TextBlock] = [:]
    private(set) var digits: [Digit] = []
    private(set) var still: [(bytes: Range<Int>, units: Range<Int>)] = []

    init(_ e: Element) { link = e.link }

    func stop() {
        playback.stop()
        (shown, measured, glyphs, digits, still) = (nil, nil, [:], [], [])
    }

    func phase(_ spec: TextRollSpec, _ placed: Typesetter.Placed, _ e: Element, _ type: Typesetter, at now: Double, media: Double, on clock: (Double) -> Double) -> TextRollPlayback.Phase {
        let block = placed.block
        if link !== e.link { (link, playback, shown) = (e.link, TextRollPlayback(), nil) }
        if shown?.block !== block {
            let text = placed.text
            if let shown, shown.text != text || shown.block.size != block.size { playback.stop() }
            shown = (block, text)
        }
        let phase = playback.phase(spec, at: now, media: media, on: clock)
        guard phase != .text else { return .text }
        if measured?.block !== block || measured?.turns != spec.turns {
            measured = (block, spec.turns)
            measure(placed, turns: spec.turns, type)
        }
        return digits.isEmpty ? .text : phase
    }

    func glyph(_ value: Int, of digit: Digit, in content: Typesetter.Content, _ type: Typesetter) -> TextBlock {
        let key = Glyph(span: digit.span, value: value)
        if let known = glyphs[key] {
            type.keep(known)
            return known
        }
        var span = content.spans[digit.span]
        (span.text, span.gap) = ("\(value)", 0)
        if span.legacyStrike { (span.legacyStrike, span.flags) = (false, span.flags & ~4) }
        let made = type.block(Typesetter.Key(spans: [span], width: .infinity, limit: 1, lineHeight: content.lineHeight, secret: content.secret))
        glyphs[key] = made
        return made
    }

    private func measure(_ placed: Typesetter.Placed, turns: Int, _ type: Typesetter) {
        (glyphs, digits, still) = ([:], [], [])
        let block = placed.block, content = placed.content
        guard block.lines == 1, !block.truncated else { return }
        var end = 0
        let spans = content.spans.map { span in
            let start = end
            end += span.text.utf8.count
            return start..<end
        }
        let text = placed.text, pictures = zip(content.spans, spans).filter { $0.0.attachment != nil }.map(\.1)
        let found = TextRollModel.digits(in: text, outside: pictures)
        guard !found.isEmpty, found.count <= TextRollModel.maxDigits else { return }
        var span = 0, byte = 0, unit = 0
        for (digit, steps) in zip(found, TextRollModel.digitSteps(digits: found.map(\.value), turns: turns)) {
            while spans[span].upperBound <= digit.byte { span += 1 }
            let metrics = type.shaper.metrics(content.spans[span].face), extent = block.extent(0, digit.byte..<digit.byte + 1)
            digits.append(Digit(steps: steps, left: extent.left, advance: extent.right - extent.left, height: metrics.ascent + metrics.descent,
                                rise: Double(metrics.font.capHeight) / 2, span: span))
            if byte < digit.byte { still.append((byte..<digit.byte, unit..<digit.unit)) }
            (byte, unit) = (digit.byte + 1, digit.unit + 1)
        }
        if byte < end { still.append((byte..<end, unit..<text.utf16.count)) }
    }
}

extension Painter {
    func rolls(_ placed: Typesetter.Placed, _ e: Element, _ look: Look, _ c: Canvas) -> Bool {
        let spec = TextRollSpec(e.style.roll), lag = animations.lag
        guard let spec, e.style.glyphRange.isNull else {
            look.roll?.stop()
            return false
        }
        let roll = look.roll ?? TextRoll(e)
        look.roll = roll
        let phase = roll.phase(spec, placed, e, type, at: animations.clock(e, at: time), media: media - lag) { animations.clock(e, at: $0 - mediaOffset + lag) }
        var progress = 0.0
        switch phase {
        case .text: return false
        case .pending: break
        case .waiting: if !animations.stands(e) { again(max(1.0 / 120, spec.at + spec.delay - media + lag)) }
        case let .rolling(shown):
            progress = shown
            if !animations.stands(e) { again(1.0 / 60) }
        }
        spoil()
        draw(placed, e, c, roll: (roll, progress))
        return true
    }

    func draw(_ roll: TextRoll, at progress: Double, of placed: Typesetter.Placed, _ c: Canvas) {
        let content = placed.content, block = placed.block
        for part in roll.still { c.textPiece(type.piece(part.bytes, units: part.units, of: block), of: placed) }
        let line = Double(placed.origin.x) + block.lead(0, width: placed.width, align: placed.align), baseline = Double(placed.origin.y) + block.baselines[0]
        for digit in roll.digits {
            let center = CGPoint(x: line + digit.left + digit.advance / 2, y: baseline - digit.rise), position = progress * Double(digit.steps)
            for step in (Int(position.rounded(.down))...Int(position.rounded(.up))).clamped(to: 0...digit.steps) {
                let pose = TextRollModel.morph(Double(step) - position, height: digit.height)
                guard pose.opacity > 0 else { continue }
                let glyph = roll.glyph(step % 10, of: digit, in: content, type), width = glyph.widths.first ?? 0
                drawText(glyph, c.posed(LoomContentPose(offset: pose.offsetY, scale: pose.scale, opacity: Double(pose.opacity)), around: center),
                         x: Double(center.x) - width / 2, y: baseline - (glyph.baselines.first ?? 0), width: width, align: .start, tint: content.tint)
            }
        }
        for strike in block.strikes { c.fill(strike.rect.offsetBy(dx: line, dy: Double(placed.origin.y)), content.tint ?? strike.ink) }
    }
}
