import Foundation
import LoomCore

extension LoomImagePipeline {
    static func raster(_ image: CGImage) -> CGImage? {
        guard let space = image.colorSpace, space.model == .rgb, image.bitsPerComponent == 8, let bitmap = LoomBitmap(width: image.width, height: image.height, space: space) else { return nil }
        bitmap.context.setBlendMode(.copy)
        bitmap.context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return bitmap.makeImage()
    }
}

extension LoomImageTransform {
    public static func undoOrientation(rawValue: UInt32, of image: CGImage) -> CGImage? {
        let t = inverseOrientationTransform(rawValue: rawValue, width: Double(image.width), height: Double(image.height))
        let transform = CGAffineTransform(
            a: CGFloat(t.a), b: CGFloat(t.b),
            c: CGFloat(t.c), d: CGFloat(t.d),
            tx: CGFloat(t.tx), ty: CGFloat(t.ty)
        )
        let source = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let bounds = source.applying(transform)
        let space = LoomRasterSpace.canonical(image.colorSpace)
        let floating = image.colorSpace?.model == .rgb && image.bitmapInfo.contains(.floatComponents)
        guard let context = CGContext(data: nil, width: Int(bounds.width), height: Int(bounds.height),
                                      bitsPerComponent: floating ? image.bitsPerComponent : 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: floating ? image.bitmapInfo.rawValue : LoomBitmap.bgra) else { return nil }
        context.translateBy(x: -bounds.minX, y: -bounds.minY)
        context.concatenate(transform)
        context.draw(image, in: source)
        return context.makeImage()
    }

    public static func mappingPixels(_ image: CGImage, _ body: (inout [UInt8], Int, Int, Int) -> Void) -> CGImage {
        let width = image.width, height = image.height
        let space = LoomRasterSpace.canonical(image.colorSpace)
        guard let drawn = LoomBitmap.draw(width: width, height: height, space: space, { $0.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height)) }),
              let data = drawn.dataProvider?.data else { return image }
        var pixels = [UInt8](data as Data)
        body(&pixels, width, height, drawn.bytesPerRow)
        return LoomBitmap.image(pixels, width: width, height: height, bytesPerRow: drawn.bytesPerRow, space: space) ?? image
    }

    public static func copied(_ image: CGImage, flippingRows: Bool = false) -> CGImage? {
        guard let data = image.dataProvider?.data as Data?, let space = image.colorSpace else { return nil }
        let row = image.bytesPerRow, height = image.height
        guard LoomImageTransformOptionsPlan.hasValidPixelBuffer(bytesPerRow: row, dataCount: data.count, height: height) else { return nil }
        var bytes = Data(capacity: row * height)
        for y in 0 ..< height {
            let start = data.startIndex + LoomImageTransformOptionsPlan.copiedRowIndex(y: y, height: height, flippingRows: flippingRows) * row
            bytes.append(data[start ..< start + row])
        }
        guard let provider = CGDataProvider(data: bytes as CFData) else { return nil }
        return CGImage(width: image.width, height: height, bitsPerComponent: image.bitsPerComponent, bitsPerPixel: image.bitsPerPixel,
                       bytesPerRow: row, space: space, bitmapInfo: image.bitmapInfo, provider: provider, decode: nil,
                       shouldInterpolate: image.shouldInterpolate, intent: image.renderingIntent)
    }

    public static func tinted(_ image: CGImage, color: CGColor, space: CGColorSpace) -> CGImage {
        ImageLayer.tinted(image, color, space: space) ?? image
    }

    public static func apply(_ image: CGImage, size: CGSize, scale: CGFloat, options: LoomImageOptions) -> CGImage? {
        guard scale > 0, let (pw, ph) = LoomRuntimeLimits.bitmap(width: size.width, height: size.height, scale: scale, rounding: .toNearestOrAwayFromZero),
              let bitmap = LoomBitmap(width: pw, height: ph, space: LoomRasterSpace.sRGB) else { return nil }
        let ctx = bitmap.context
        ctx.scaleBy(x: scale, y: scale)
        ctx.interpolationQuality = .medium
        let bounds = CGRect(origin: .zero, size: size)
        let rect = drawRect(CGSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale), in: bounds, mode: options.contentMode)
        ctx.setBlendMode(.copy)
        ctx.draw(image, in: rect)
        let output = options.blur > 0 ? blur(bitmap, radius: options.blur * scale) : bitmap
        guard options.hasCorners else { return output.makeImage() }
        return addCorners(output.context, scale: scale, options: options)
    }

    public static func drawSlice(_ img: CGImage, in ctx: CGContext, bounds: CGRect, insets: NSEdgeInsets, scale: CGFloat) {
        let size = CGSize(width: CGFloat(img.width) / scale, height: CGFloat(img.height) / scale)
        forEachSlice(size, in: bounds, insets: insets) { clip, image in
            ctx.saveGState()
            ctx.clip(to: clip)
            ctx.draw(img, in: image)
            ctx.restoreGState()
        }
    }

    private static func blur(_ bitmap: LoomBitmap, radius: CGFloat) -> LoomBitmap {
        guard let kernel = LoomImageBlur.kernelSize(radius: Double(radius)),
              let output = LoomBitmap(width: bitmap.width, height: bitmap.height, space: LoomRasterSpace.sRGB) else { return bitmap }
        guard let snapshot = bitmap.makeImage() else { return bitmap }
        let destRect = CGRect(x: 0, y: 0, width: snapshot.width, height: snapshot.height)
        output.context.setBlendMode(.copy)
        if let data = snapshot.dataProvider?.data as Data? {
            var pixels = [UInt8](data)
            LoomImageBlur.boxBlurARGB8888(&pixels, width: snapshot.width, height: snapshot.height, bytesPerRow: snapshot.bytesPerRow, kernel: kernel, passes: 3)
            if let blurred = LoomBitmap.image(pixels, width: snapshot.width, height: snapshot.height, bytesPerRow: snapshot.bytesPerRow, space: LoomRasterSpace.sRGB) {
                output.context.draw(blurred, in: destRect)
                return output
            }
        }
        output.context.draw(snapshot, in: destRect)
        return output
    }

    private static let masks = LoomImageCornerMasks()

    private static func mask(_ corner: LoomImageCorner, radius: Int) -> LoomImageCornerMask? {
        masks.mask(corner, radius: radius) { disc in
            guard let (side, _) = LoomRuntimeLimits.bitmap(width: CGFloat(radius), height: CGFloat(radius), scale: 1),
                  let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: LoomRasterSpace.sRGB, bitmapInfo: LoomBitmap.bgra) else { return nil }
            ctx.setBlendMode(.copy)
            ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
            ctx.fillEllipse(in: disc)
            guard let image = ctx.makeImage(), let data = image.dataProvider?.data else { return nil }
            return LoomImageCornerMask(bytes: Array(data as Data), side: side, rowBytes: image.bytesPerRow)
        }
    }

    private static func addCorners(_ image: CGContext, scale: CGFloat, options: LoomImageOptions) -> CGImage? {
        let width = image.width, height = image.height, rowBytes = image.bytesPerRow
        guard let source = image.data else { return nil }
        var pixels = withExtendedLifetime(image) { Data(bytes: source, count: rowBytes * height) }
        LoomImageCorners.round(&pixels, width: width, height: height, rowBytes: rowBytes, options: options, scale: scale) { mask($0, radius: $1) }
        guard let provider = CGDataProvider(data: pixels as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: rowBytes,
                       space: LoomRasterSpace.sRGB, bitmapInfo: CGBitmapInfo(rawValue: LoomBitmap.bgra), provider: provider, decode: nil,
                       shouldInterpolate: true, intent: .defaultIntent)
    }
}

public func addAvatarBubblePath(context: CGContext, rect: CGRect) {
    if let path = LoomEffects.vectorPath("M60,30.274903 C60,46.843446 46.568544,60.274904 30,60.274904 C13.431458,60.274904 0,46.843446 0,30.274903 C0,23.634797 2.158635,17.499547 5.810547,12.529785 L6.036133,12.226074 C6.921364,10.896042 7.367402,8.104698 5.548828,5.316895 C3.606939,2.340088 1.186019,0.979668 2.399414,0.470215 C3.148032,0.156204 7.572027,0.000065 10.764648,1.790527 C12.148517,2.56662 13.2296,3.342422 14.09224,4.039734 C14.42622,4.309704 14.892063,4.349773 15.265962,4.138523 C19.618079,1.679604 24.644722,0.274902 30,0.274902 C46.568544,0.274902 60,13.70636 60,30.274903 Z ") {
        let sx = rect.width / 60.0
        let sy = rect.height / 60.0
        var transform = CGAffineTransform(a: sx, b: 0.0, c: 0.0, d: -sy, tx: rect.minX, ty: rect.minY + rect.height)
        if let transformedPath = path.copy(using: &transform) {
            context.addPath(transformedPath)
        }
    }
}

public enum EmptyAvatartType {
    case peer(colors: (top: CGColor, bottom: CGColor), letter: [String], font: LoomFont, cornerRadius: CGFloat?)
    case icon(colors: (top: CGColor, bottom: CGColor), icon: CGImage, iconSize: NSSize, cornerRadius: CGFloat?)
}

public func renderEmptyPhoto(_ dimensions: NSSize, type: EmptyAvatartType, bubble: Bool, scale: CGFloat = System.backingScale) -> CGImage? {
    let scale = max(1, scale)
    let context = CGContext.bitmap(size: dimensions, scale: scale, clear: true)
    let size = context.size
    let bounds = CGRect(origin: .zero, size: size)
    switch type {
    case let .peer(colors, _, _, radius), let .icon(colors, _, _, radius):
        if bubble {
            context.withFlippedContext(vertical: true) { addAvatarBubblePath(context: $0, rect: bounds) }
        } else {
            context.addPath(LoomImageOptions(radius: radius ?? size.height / 2).cornerPath(in: bounds))
        }
        context.clip()
        let stops = [colors.top, colors.bottom] as CFArray
        if let gradient = CGGradient(colorsSpace: deviceColorSpace, colors: stops, locations: [1, 0.2]) {
            context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 0, y: size.height), options: [])
        }
    }
    switch type {
    case let .peer(_, letters, font, _):
        let line = LoomCoreTextBackend.line(letters.prefix(2).joined(), font: font, ink: .white)
        let ink = line.inkBounds
        context.textPosition = CGPoint(x: floorToScreenPixels(scale, bounds.midX - ink.midX), y: floorToScreenPixels(scale, bounds.midY - ink.midY))
        line.draw(in: context)
    case let .icon(_, image, box, _):
        let origin = CGPoint(x: floorToScreenPixels(scale, (dimensions.width - box.width) / 2), y: floorToScreenPixels(scale, (dimensions.height - box.height) / 2))
        context.draw(image, in: CGRect(origin: origin, size: box))
    }
    return context.displayImage(content: true)
}
