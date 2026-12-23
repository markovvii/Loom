#if (DEBUG || LOOM_BENCH) && os(macOS)
import AVFoundation
import VideoToolbox

struct GPUIVideoFrame {
    let image: CGImage
    let gravity: LoomGravity
    let drawn: CGImage?
}

final class GPUIVideoFrames {
    static var plays: (CALayer) -> Bool = { layer in
        guard #available(macOS 14.4, *) else { return false }
        guard let video = layer as? AVSampleBufferDisplayLayer else { return false }
        return !video.preventsCapture
    }
    static var displayed: (CALayer) -> (buffer: AnyObject, image: () -> CGImage?, gravity: LoomGravity)? = GPUIVideoFrames.sampleBufferFrame

    private var cache = LoomVideoFrameCache<CGImage>()

    func beginFrame() {
        cache.beginFrame()
    }

    func frame(of layer: CALayer) -> GPUIVideoFrame? {
        guard let current = Self.displayed(layer),
              let frame = cache.frame(for: layer, buffer: current.buffer, image: current.image) else { return nil }
        return GPUIVideoFrame(image: frame.image, gravity: current.gravity, drawn: frame.drawn)
    }

    func drew(_ image: CGImage, of layer: CALayer) {
        cache.drew(image, for: layer)
    }

    private static func sampleBufferFrame(_ layer: CALayer) -> (buffer: AnyObject, image: () -> CGImage?, gravity: LoomGravity)? {
        guard #available(macOS 14.4, *), let video = layer as? AVSampleBufferDisplayLayer, !video.preventsCapture,
              let buffer = video.sampleBufferRenderer.displayedPixelBuffer() else { return nil }
        let gravity: LoomGravity
        switch video.videoGravity {
        case .resizeAspectFill: gravity = .fill
        case .resize: gravity = .resize
        default: gravity = .aspect
        }
        return (buffer, { image(of: buffer) }, gravity)
    }

    private static func image(of buffer: CVPixelBuffer) -> CGImage? {
        var image: CGImage?
        guard VTCreateCGImageFromCVPixelBuffer(buffer, options: nil, imageOut: &image) == noErr else { return nil }
        return image
    }
}
#endif
