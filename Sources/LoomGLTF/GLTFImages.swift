import Foundation
import LoomModelPayload

enum GLTFImages {
    static func sniff(_ data: Data) -> Bool {
        guard data.count >= 12 else { return false }
        let b = [UInt8](data.prefix(12))
        if b[0] == 0x89 && b[1] == 0x50 && b[2] == 0x4E && b[3] == 0x47 { return true }
        if b[0] == 0xFF && b[1] == 0xD8 && b[2] == 0xFF { return true }
        if b[0] == 0x52 && b[1] == 0x49 && b[2] == 0x46 && b[3] == 0x46 && b[8] == 0x57 && b[9] == 0x45 && b[10] == 0x42 && b[11] == 0x50 { return true }
        return false
    }

    static func rgba(_ data: Data, maxDimension: Int, maxSourcePixels: Int, keepsAlpha: Bool) -> ModelPreviewPayload.Texture? {
        guard maxDimension >= 1, sniff(data) else { return nil }
        return GLTFTextureDecoder.rgba(data, maxDimension: maxDimension, maxSourcePixels: maxSourcePixels, keepsAlpha: keepsAlpha)
    }
}
