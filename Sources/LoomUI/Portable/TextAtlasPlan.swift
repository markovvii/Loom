import CLoomBridge
import Foundation
import LoomCore

struct LoomTextAtlasPlan<Run: LoomClusteredRun> {
    struct Cluster {
        let run: Run
        let glyphs: Range<Int>
        let line: Int
        let clip: CGRect
        let shift: CGPoint
    }

    private(set) var clusters: [Cluster] = []
    private(set) var glyphs: [LoomTextMorphLetter] = []
    private(set) var cells: [LoomTextMorphCell] = []
    private(set) var width = 0
    private(set) var height = 0

    init?(lines: [NSRange], origins: [CGPoint], text: NSString, range: NSRange?, at: CGPoint, scale: CGFloat, smooth: Bool, limit: Int, side: Int,
          runs: (Int) -> [Run], style: (Run) -> Int, bounds: (Run, Range<Int>) -> CGRect) {
        func misses(_ characters: NSRange) -> Bool {
            guard let range, characters.length > 0 else { return false }
            return NSMaxRange(characters) <= range.location || characters.location >= NSMaxRange(range)
        }
        let pad = smooth ? 3 : 2
        var found: [(run: Run, glyphs: Range<Int>, line: Int, location: Int, style: Int, ink: CGPoint, pixels: InkPixelBox)] = []
        for (line, characters) in lines.enumerated() where !misses(characters) {
            let origin = origins[line]
            for run in runs(line) where !misses(run.characterRange) {
                let runStyle = style(run)
                for cluster in LoomGlyphGroups(run.stringIndices, in: text) {
                    if let range, !NSLocationInRange(cluster.location, range) { continue }
                    let r = bounds(run, cluster.glyphs)
                    guard !r.isNull, r.width > 0, r.height > 0, r.width.isFinite, r.height.isFinite else { continue }
                    let pixels = InkPixelBox(x: InkPixelSpan(from: (at.x + origin.x + r.minX) * scale, to: (at.x + origin.x + r.maxX) * scale, pad: pad),
                                             y: InkPixelSpan(from: (at.y + origin.y - r.maxY) * scale, to: (at.y + origin.y - r.minY) * scale, pad: pad))
                    found.append((run, cluster.glyphs, line, cluster.location, runStyle, CGPoint(x: at.x + origin.x + r.minX, y: at.y + origin.y - r.maxY), pixels))
                    if found.count > limit { return nil }
                }
            }
        }
        guard !found.isEmpty else { return }
        let packing = GlyphPacking(count: found.count, limit: side) { (found[$0].pixels.x.length, found[$0].pixels.y.length) }
        width = packing.width
        height = packing.height
        guard width > 0, height > 0, width <= side, height <= side else { return nil }
        clusters.reserveCapacity(found.count)
        glyphs.reserveCapacity(found.count)
        cells.reserveCapacity(found.count)
        for (cluster, cell) in zip(found, packing.cells) {
            let pixels = cluster.pixels
            clusters.append(Cluster(run: cluster.run, glyphs: cluster.glyphs, line: cluster.line,
                                    clip: CGRect(x: cell.x, y: cell.y, width: pixels.x.length, height: pixels.y.length),
                                    shift: CGPoint(x: cell.x - pixels.x.start, y: cell.y - pixels.y.start)))
            let frame = pixels.frame(scale: scale), part = pixels.cell(at: cell, width: width, height: height)
            glyphs.append(LoomTextMorphLetter(unit: cluster.location, line: cluster.line, x: cluster.ink.x, y: cluster.ink.y,
                                             width: frame.width, height: frame.height, style: Int64(cluster.style)))
            cells.append(LoomTextMorphCell(x: frame.minX, y: frame.minY, width: frame.width, height: frame.height,
                                           part_x: part.minX, part_y: part.minY, part_width: part.width, part_height: part.height))
        }
    }
}
