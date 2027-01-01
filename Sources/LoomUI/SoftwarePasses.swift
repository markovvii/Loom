import LoomGeometry
import Foundation
import LoomCore

extension LoomSoftwarePasses {
    static let queue = DispatchQueue(label: "loom.shader.software", qos: .userInitiated)

    static func apply(_ passes: [LoomShaderPass], to image: CGImage, size: CGSize, scale: CGFloat) -> CGImage? {
        let factor = downscaleFactor(largestRadius: LoomSoftwarePassPolicy.largestRadius(passes), width: image.width, height: image.height, scale: scale)
        let target = LoomSoftwarePassPolicy.downscaleTarget(width: image.width, height: image.height, factor: factor)
        let width = target?.width ?? image.width, height = target?.height ?? image.height
        guard LoomSoftwarePassPolicy.acceptsPixels(width: width, height: height, maxPixels: maxPixels) else { return nil }
        let readable = target == nil && LoomSoftwarePassPolicy.isReadableRGBA32(
            bitsPerComponent: image.bitsPerComponent, bitsPerPixel: image.bitsPerPixel, bytesPerRow: image.bytesPerRow, width: width,
            isPremultipliedLast: image.alphaInfo == .premultipliedLast, isDefaultByteOrder: image.bitmapInfo.intersection(.byteOrderMask).isEmpty)
        let source: CGImage
        if readable {
            source = image
        } else {
            guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: LoomRasterSpace.sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            if target != nil { ctx.interpolationQuality = .high }
            ctx.setBlendMode(.copy)
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            guard let drawn = ctx.makeImage() else { return nil }
            source = drawn
        }
        guard let data = source.dataProvider?.data as Data?,
              let result = blurred(data, width: width, height: height, stride: source.bytesPerRow, passes: passes, size: size, scale: scale) else { return nil }
        return LoomBitmap.image(result, width: width, height: height, bytesPerRow: width * 4, space: LoomRasterSpace.sRGB,
                                bits: 8, format: CGImageAlphaInfo.premultipliedLast.rawValue)
    }
}
