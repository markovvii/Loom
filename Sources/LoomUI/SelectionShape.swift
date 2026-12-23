import LoomCore
import LoomGeometry
import Foundation

public enum LoomSelectionShape {
    public static func radius(lineHeight: CGFloat) -> CGFloat {
        LoomSelectionShapeModel.radius(lineHeight: lineHeight)
    }

    public static func groups(_ rects: [CGRect], minWidth: CGFloat = 2) -> [[CGRect]] {
        LoomSelectionShapeModel.groups(rects, minWidth: minWidth)
    }

    static func outline(_ group: [CGRect]) -> [CGPoint] {
        LoomSelectionShapeModel.outline(group)
    }

    public static func path(_ rects: [CGRect], radius: CGFloat) -> CGPath {
        let path = CGMutablePath()
        for group in groups(rects) {
            append(outline(group), outerRadius: radius, innerRadius: radius, to: path)
        }
        return path
    }

    public static func lineRects(_ lines: [(frame: CGRect, flush: CGFloat)], width: CGFloat, join: CGFloat,
                                 padding: (side: CGFloat, top: CGFloat, bottom: CGFloat) = (0, 0, 0)) -> [CGRect] {
        LoomSelectionShapeModel.lineRects(lines, width: width, join: join, padding: padding)
    }

    public static func blockImage(_ rects: [CGRect], color: CGColor, scale: CGFloat, space: CGColorSpace,
                                  outerRadius: CGFloat, innerRadius: CGFloat, flipped: Bool) -> (origin: CGPoint, image: CGImage)? {
        let frame = rects.reduce(CGRect.null) { $0.union($1) }
        guard !frame.isEmpty else { return nil }
        return LoomRaster.image(in: frame, scale: scale, flipped: flipped, space: space) {
            fillBlock(rects, color: color, outerRadius: outerRadius, innerRadius: innerRadius, in: $0)
        }.map { (frame.origin, $0) }
    }

    public static func fillBlock(_ rects: [CGRect], color: CGColor, outerRadius: CGFloat, innerRadius: CGFloat, in context: CGContext) {
        guard !rects.isEmpty, outerRadius.isFinite, innerRadius.isFinite else { return }
        context.saveGState()
        context.clip(to: rects.reduce(CGRect.null) { $0.union($1) })
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        context.setBlendMode(.copy)
        context.setFillColor(color)
        for rect in rects { context.fill(rect) }
        let clear = CGColor(gray: 0, alpha: 0)
        for corner in LoomBlockCorner.all(rects, outerRadius: outerRadius, innerRadius: innerRadius) {
            if corner.isInner {
                context.setFillColor(color)
                context.fill(corner.square)
                context.setFillColor(clear)
            } else {
                context.clear(corner.square)
                context.setFillColor(color)
            }
            context.fillEllipse(in: CGRect(origin: corner.center, size: .zero).insetBy(dx: -corner.radius, dy: -corner.radius))
        }
        context.endTransparencyLayer()
        context.restoreGState()
    }

    public static func connectedPath(_ rects: [CGRect], inset: CGFloat = 0, outerRadius: CGFloat, innerRadius: CGFloat) -> CGPath {
        let path = CGMutablePath()
        guard inset.isFinite, outerRadius.isFinite, innerRadius.isFinite else { return path }
        for block in rects.split(whereSeparator: { $0.isEmpty }) {
            let lines = block.map { $0.insetBy(dx: -inset, dy: -inset) }.filter { !$0.isEmpty }
            for group in groups(lines, minWidth: 0) {
                append(outline(group), outerRadius: outerRadius, innerRadius: innerRadius, to: path)
            }
        }
        return path
    }

    public static func connectedImage(_ rects: [CGRect], color: CGColor, scale: CGFloat, inset: CGFloat = 0,
                                      outerRadius: CGFloat, innerRadius: CGFloat, strokeWidth: CGFloat = 0,
                                      flipped: Bool = true) -> (origin: CGPoint, image: CGImage)? {
        guard strokeWidth.isFinite, strokeWidth >= 0 else { return nil }
        let path = connectedPath(rects, inset: inset, outerRadius: outerRadius, innerRadius: innerRadius)
        guard !path.isEmpty else { return nil }
        let frame = path.boundingBoxOfPath.insetBy(dx: -strokeWidth / 2, dy: -strokeWidth / 2)
        let image = LoomRaster.image(in: frame, scale: scale, flipped: flipped) { context in
            context.addPath(path)
            if strokeWidth > 0 {
                context.setLineJoin(.round)
                context.setLineWidth(strokeWidth)
                context.setStrokeColor(color)
                context.strokePath()
            } else {
                context.setFillColor(color)
                context.fillPath()
            }
        }
        return image.map { (frame.origin, $0) }
    }

    static func append(_ points: [CGPoint], outerRadius: CGFloat, innerRadius: CGFloat, to path: CGMutablePath) {
        for segment in LoomSelectionShapeModel.segments(points, outerRadius: outerRadius, innerRadius: innerRadius) {
            switch segment {
            case let .move(point): path.move(to: point)
            case let .line(point): path.addLine(to: point)
            case let .arc(corner, next, radius): path.addArc(tangent1End: corner, tangent2End: next, radius: radius)
            case .close: path.closeSubpath()
            }
        }
    }

    public static func svg(_ path: CGPath, offset: CGPoint = .zero) -> String {
        var out = ""
        func f(_ v: CGFloat) -> String {
            let r = (v * 100).rounded() / 100
            return r == r.rounded() ? String(Int(r)) : String(format: "%.2f", Double(r))
        }
        func p(_ pt: CGPoint) -> String { f(pt.x + offset.x) + " " + f(pt.y + offset.y) }
        path.applyWithBlock { element in
            let e = element.pointee
            switch e.type {
            case .moveToPoint: out += "M" + p(e.points[0]) + " "
            case .addLineToPoint: out += "L" + p(e.points[0]) + " "
            case .addQuadCurveToPoint: out += "Q" + p(e.points[0]) + " " + p(e.points[1]) + " "
            case .addCurveToPoint: out += "C" + p(e.points[0]) + " " + p(e.points[1]) + " " + p(e.points[2]) + " "
            case .closeSubpath: out += "Z "
            @unknown default: break
            }
        }
        return out.trimmingCharacters(in: .whitespaces)
    }
}
