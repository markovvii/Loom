import Foundation
import LoomModelPayload

enum GLTFTextureDecoder {
    static func rgba(_ data: Data, maxDimension: Int, maxSourcePixels: Int, keepsAlpha: Bool = true) -> ModelPreviewPayload.Texture? {
        let bytes = [UInt8](data)
        let image = GLTFPNG.rgba(bytes, maxSourcePixels: maxSourcePixels, maxDimension: maxDimension, keepsAlpha: keepsAlpha)
            ?? GLTFJPEG.rgba(bytes, maxSourcePixels: maxSourcePixels, maxDimension: maxDimension)
            ?? GLTFWebP.rgba(bytes, maxSourcePixels: maxSourcePixels, maxDimension: maxDimension, keepsAlpha: keepsAlpha)
        guard let image else { return nil }
        return ModelPreviewPayload.Texture(width: image.width, height: image.height, pixels: Data(image.pixels))
    }
}
