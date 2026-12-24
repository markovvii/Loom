struct Mark {
    let start: Int
    let end: Int
    var link: String?
    var image: String?
    var height: Double?
    var spoiler = false
    var imageRGBA: UInt32 = 0
    var shown = 1.0
}

extension Mark {
    static func imageFragments(_ marks: [Mark], lines: Int, bounds: (Int) -> Range<Int>,
                               visit: (String, Int, Range<Int>, Int, Mark) -> Void) {
        var line = 0, cached: Range<Int>?
        for mark in marks {
            guard let image = mark.image, mark.shown > 0, mark.start < mark.end else { continue }
            while line < lines {
                let r = cached ?? bounds(line)
                cached = r
                if r.lowerBound >= mark.end { break }
                let a = max(mark.start, r.lowerBound), b = min(mark.end, r.upperBound)
                if a < b {
                    visit(image, line, a..<b, r.upperBound, mark)
                    break
                }
                line += 1
                cached = nil
            }
            if line == lines { return }
        }
    }
}
