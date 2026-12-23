#if LOOM_PORTABLE
import Foundation
import LoomCore
import LoomGeometry

extension LoomImagePipeline {
    static func raster(_ image: LoomPixelImage) -> LoomPixelImage? { image }
}

public extension LoomImageTransform {
    private static let masks = LoomImageCornerMasks()

    static func apply(_ image: LoomPixelImage, size: CGSize, scale: CGFloat, options: LoomImageOptions) -> LoomPixelImage? {
        guard scale > 0, let (width, height) = LoomRuntimeLimits.bitmap(width: size.width, height: size.height, scale: scale, rounding: .toNearestOrAwayFromZero) else { return nil }
        let natural = CGSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale)
        var drawing = LoomPictureDrawing(size: CGSize(width: CGFloat(width), height: CGFloat(height)))
        drawing.transform = CGAffineTransform(scaleX: scale, y: scale)
        drawing.draw(image, in: drawRect(natural, in: CGRect(origin: .zero, size: size), mode: options.contentMode), quality: .medium, blend: .copy)
        guard let picture = LoomSoftwarePicture(drawing, grid: { LoomPixelGrid($0) }) else { return nil }
        var pixels = picture.pixels
        if options.blur > 0, let kernel = LoomImageBlur.kernelSize(radius: Double(options.blur * scale)) {
            LoomImageBlur.boxBlurARGB8888(&pixels, width: width, height: height, bytesPerRow: picture.bytesPerRow, kernel: kernel, passes: 3)
        }
        if options.hasCorners {
            var data = Data(pixels)
            LoomImageCorners.round(&data, width: width, height: height, rowBytes: picture.bytesPerRow, options: options, scale: scale) { mask($0, radius: $1) }
            pixels = [UInt8](data)
        }
        return LoomPixelGrid(width: width, height: height, bytesPerRow: picture.bytesPerRow, pixels: pixels).image
    }

    private static func mask(_ corner: LoomImageCorner, radius: Int) -> LoomImageCornerMask? {
        masks.mask(corner, radius: radius) { disc in
            var drawing = LoomPictureDrawing(size: CGSize(width: CGFloat(radius), height: CGFloat(radius)))
            drawing.fillEllipse(disc)
            return LoomSoftwarePicture(drawing, grid: { LoomPixelGrid($0) }).map { LoomImageCornerMask(bytes: $0.pixels, side: radius, rowBytes: $0.bytesPerRow) }
        }
    }
}
#endif
