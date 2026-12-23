import Foundation
import LoomCore
import LoomGeometry

public final class LoomImagePipeline: LoomImageSource {
    public typealias Deliver = (_ image: LoomPixelImage?, _ final: Bool) -> Void
    public typealias Loader = (_ name: String, _ size: CGSize, _ scale: CGFloat, _ deliver: @escaping Deliver) -> (() -> Void)?
    public typealias BakingLoader = (_ name: String, _ size: CGSize, _ scale: CGFloat, _ options: LoomImageOptions, _ deliver: @escaping Deliver) -> (() -> Void)?

    static let cache = LoomImageCache<LoomImageKey>(byteLimit: 64 << 20, countLimit: 4096)
    static let partial = LoomImageCache<LoomImageKey>(byteLimit: 16 << 20, countLimit: 1024)
    private static let work: OperationQueue = {
        let q = OperationQueue()
        q.name = "loom.images"
        q.maxConcurrentOperationCount = 2
        q.qualityOfService = .userInitiated
        return q
    }()
    private static let deliveries = LoomImageDeliveries(commit: { LoomFrameCommit.deliver($0) })
    private static let actions = LoomActionBatch(commit: { LoomFrameCommit.deliver($0) })

    private let requests = LoomImageLoads(stores: .init(ready: LoomImagePipeline.cache, partial: LoomImagePipeline.partial),
                                          queue: LoomImagePipeline.work, deliveries: LoomImagePipeline.deliveries)

    public var loads: Int { requests.started }
    public var inlineMediaFactory: ((_ id: String, _ size: CGSize, _ tint: LoomColor) -> LoomInlineMedia?)?
    public var activeLoads: Int { requests.active }

    public init() {
        #if !LOOM_PORTABLE
        LoomCaches.watchMemoryPressure()
        #endif
    }

    public static func background(_ block: @escaping () -> Void) {
        work.addOperation(block)
    }

    public static func onMain(_ action: @escaping () -> Void) { actions.add(action) }

    public func register(_ prefix: String, loader: @escaping Loader) {
        requests.register(.init(prefix: prefix, start: { key, deliver in loader(key.name, key.size, key.scale, deliver) },
                                render: { image, key in LoomImageTransform.apply(image, size: key.size, scale: key.scale, options: key.options) }))
    }

    public func register(_ prefix: String, baking loader: @escaping BakingLoader) {
        requests.register(.init(prefix: prefix, start: { key, deliver in loader(key.name, key.size, key.scale, key.options, deliver) },
                                render: { image, _ in LoomImagePipeline.raster(image) ?? image }))
    }

    public func handles(_ name: String) -> Bool { requests.handles(name) }

    public func appliesTransforms(_ name: String) -> Bool { handles(name) }

    public func inlineMedia(_ id: String, size: CGSize, tint: LoomColor) -> LoomInlineMedia? {
        inlineMediaFactory?(id, size, tint)
    }

    public func imageSize(_ name: String, scale: CGFloat) -> CGSize? { nil }

    public func loadImage(_ name: String, size: CGSize, scale: CGFloat, update: @escaping (LoomPixelImage?, Bool) -> Void) -> LoomImageRequest? {
        loadImage(name, size: size, scale: scale, options: LoomImageOptions(), update: update)
    }

    public static func key(_ name: String, size: CGSize, scale: CGFloat, options: LoomImageOptions) -> String {
        LoomImageTransformOptionsPlan.cacheKey(name: name, size: size, scale: scale, optionsKey: options.key)
    }

    public static var cachedBytes: Int { cache.bytes + partial.bytes }

    public static func purge() {
        cache.removeAll()
        partial.removeAll()
    }

    public func loadImage(_ name: String, size: CGSize, scale: CGFloat, options: LoomImageOptions, update: @escaping (LoomPixelImage?, Bool) -> Void) -> LoomImageRequest? {
        requests.load(LoomImageKey(name: name, size: size, scale: scale, options: options), update: update)
    }
}

public enum TransformImageResizeMode: Hashable {
    case fill(LoomColor)
    case blurBackground
    case none
    case fillTransparent
    case imageColor(LoomColor)
}

public enum TransformImageEmptyColor: Equatable, Hashable {
    case color(LoomColor)
    case fill(LoomColor)
    case gradient(colors: [LoomColor], intensity: CGFloat, rotation: Int32?)
}

public struct TransformImageArguments: Hashable {
    public let corners: LoomImageOptions
    public let imageSize: NSSize
    public let boundingSize: NSSize
    public let resizeMode: TransformImageResizeMode
    public let emptyColor: TransformImageEmptyColor?
    public let scale: CGFloat
    public let mirror: Bool
    public let someObject: Int

    public func hash(into hasher: inout Hasher) {
        hasher.combine(imageSize.width)
        hasher.combine(imageSize.height)
        hasher.combine(boundingSize.height)
        hasher.combine(boundingSize.width)
        hasher.combine(scale)
        hasher.combine(mirror)
        hasher.combine(someObject)
        hasher.combine(emptyColor)
        hasher.combine(resizeMode)
        hasher.combine(corners)
    }

    public var drawingSize: CGSize {
        LoomImageTransformOptionsPlan.drawingSize(boundingSize: boundingSize)
    }

    public var drawingRect: CGRect {
        CGRect(origin: .zero, size: boundingSize)
    }

    public init(corners: LoomImageOptions, imageSize: NSSize, boundingSize: NSSize, resizeMode: TransformImageResizeMode = .none, emptyColor: TransformImageEmptyColor? = nil, scale: CGFloat = System.backingScale, someObject: Int = 0, mirror: Bool = false) {
        self.corners = corners
        self.imageSize = LoomImageTransformOptionsPlan.clampedSize(imageSize, topLeft: corners.topLeft, topRight: corners.topRight)
        self.boundingSize = LoomImageTransformOptionsPlan.clampedSize(boundingSize, topLeft: corners.topLeft, topRight: corners.topRight)
        self.resizeMode = resizeMode
        self.emptyColor = emptyColor
        self.scale = scale
        self.someObject = someObject
        self.mirror = mirror
    }
}

public final class ImageDataTransformation {
    public let data: ImageRenderData
    public let prepare: ((TransformImageArguments, ImageRenderData, @escaping () -> Void) -> Void)?
    public let execute: (TransformImageArguments, ImageRenderData) -> LoomPicture?

    public init(data: ImageRenderData = ImageRenderData(nil, nil, false), prepare: ((TransformImageArguments, ImageRenderData, @escaping () -> Void) -> Void)? = nil, execute: @escaping (TransformImageArguments, ImageRenderData) -> LoomPicture? = { _, _ in nil }) {
        self.data = data
        self.prepare = prepare
        self.execute = execute
    }
}

public final class ImageRenderData {
    public let thumbnailData: Data?
    public let fullSizeData: Data?
    public let fullSizeComplete: Bool
    public let thumbnailIdentity: String?
    public let fullSizeIdentity: String?

    public init(_ thumbnailData: Data?, _ fullSizeData: Data?, _ fullSizeComplete: Bool, thumbnailIdentity: String? = nil, fullSizeIdentity: String? = nil) {
        self.thumbnailData = thumbnailData
        self.fullSizeData = fullSizeData
        self.fullSizeComplete = fullSizeComplete
        self.thumbnailIdentity = thumbnailData == nil ? nil : thumbnailIdentity
        self.fullSizeIdentity = fullSizeData == nil || !fullSizeComplete ? nil : fullSizeIdentity
    }
}

public struct TransformImageResult {
    public let image: LoomPixelImage?
    public let highQuality: Bool

    public init(_ image: LoomPixelImage?, _ highQuality: Bool) {
        self.image = image
        self.highQuality = highQuality
    }
}

public extension LoomImagePipeline {
    static var deliverOnMain: (@escaping () -> Void) -> Void = { DispatchQueue.main.async(execute: $0) }
    static var redrawScope: (() -> Void) -> Void = { $0() }
}

public extension ImageDataTransformation {
    func render(_ arguments: TransformImageArguments, completion: @escaping (TransformImageResult?) -> Void) -> LoomImageRequest {
        let lock = NSLock()
        var cancelled = false
        let draw = {
            LoomImagePipeline.background {
                lock.lock(); let stopped = cancelled; lock.unlock()
                guard !stopped else { return }
                var result: TransformImageResult?
                LoomImagePipeline.redrawScope {
                    guard let picture = self.execute(arguments, self.data) else { return }
                    lock.lock(); let stopped = cancelled; lock.unlock()
                    guard !stopped else { return }
                    result = TransformImageResult(picture.displayImage(content: true), picture.isHighQuality)
                }
                completion(result)
            }
        }
        if let prepare { prepare(arguments, data, draw) } else { draw() }
        return LoomImageRequest {
            lock.lock(); cancelled = true; lock.unlock()
        }
    }
}
