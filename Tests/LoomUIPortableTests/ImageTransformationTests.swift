import Foundation
import LoomCore
import LoomGeometry
import XCTest
@testable import LoomUI

final class ImageTransformationTests: XCTestCase {
    private let red = LoomTheme.rgb(0xFF0000)
    private let blue = LoomTheme.rgb(0x0000FF)

    private func arguments(_ corners: LoomImageOptions = LoomImageOptions(), mode: TransformImageResizeMode = .none, color: TransformImageEmptyColor? = nil,
                           mirror: Bool = false) -> TransformImageArguments {
        let size = CGSize(width: 10, height: 10)
        return TransformImageArguments(corners: corners, imageSize: size, boundingSize: size, resizeMode: mode, emptyColor: color, scale: 2, mirror: mirror)
    }

    private func halves(_ side: CGFloat = 20) throws -> LoomPixelImage {
        var drawing = LoomPictureDrawing(size: CGSize(width: side, height: side), space: LoomRasterSpace.sRGB)
        drawing.fill(drawing.bounds, red)
        drawing.fill(CGRect(x: side / 2, y: 0, width: side / 2, height: side), blue)
        return try XCTUnwrap(drawing.image())
    }

    private func pixel(_ image: LoomPixelImage?, _ x: Int, _ y: Int) throws -> [UInt8] {
        let image = try XCTUnwrap(image)
        var drawing = LoomPictureDrawing(size: image.pixelSize, space: LoomRasterSpace.sRGB), pixel: [UInt8] = []
        drawing.draw(image, in: drawing.bounds, quality: .none)
        _ = drawing.image { pixels, _, _, bytesPerRow in pixel = Array(pixels[(y * bytesPerRow + x * 4)...].prefix(4)) }
        return pixel
    }

    func testATransformationDrawsItsArguments() throws {
        let photo = try halves(), done = expectation(description: "drawn")
        let transformation = ImageDataTransformation(data: ImageRenderData(Data([1]), nil, false)) { arguments, data in
            XCTAssertEqual(data.thumbnailData, Data([1]))
            var drawing = LoomPictureDrawing(size: arguments.drawingSize, scale: arguments.scale, space: LoomRasterSpace.sRGB)
            drawing.isHighQuality = false
            if arguments.mirror { drawing.mirror(horizontally: true) }
            drawing.draw(photo, in: arguments.drawingRect, quality: .none)
            return drawing.render()
        }
        var result: TransformImageResult?
        let request = transformation.render(arguments(mirror: true)) {
            result = $0
            done.fulfill()
        }
        wait(for: [done], timeout: 5)
        request.cancel()
        XCTAssertEqual(result?.highQuality, false)
        XCTAssertEqual(result?.image?.pixelSize, CGSize(width: 20, height: 20))
        XCTAssertEqual(try pixel(result?.image, 2, 10), [255, 0, 0, 255])
        XCTAssertEqual(try pixel(result?.image, 17, 10), [0, 0, 255, 255])
    }

    func testACancelledTransformationNeverDraws() {
        let drawn = expectation(description: "drawn")
        drawn.isInverted = true
        var start: (() -> Void)?
        let transformation = ImageDataTransformation(prepare: { _, _, draw in start = draw }, execute: { _, _ in
            drawn.fulfill()
            return nil
        })
        transformation.render(arguments()) { _ in XCTFail("completed") }.cancel()
        start?()
        wait(for: [drawn], timeout: 0.2)
    }

    func testThePipelineBakesModeAndCornersOnceAndCachesTheResult() throws {
        LoomImagePipeline.purge()
        defer { LoomImagePipeline.purge() }
        let photo = try halves(), pipeline = LoomImagePipeline(), loaded = expectation(description: "loaded")
        pipeline.register("photo:") { _, _, _, deliver in
            deliver(photo, true)
            return nil
        }
        XCTAssertTrue(pipeline.appliesTransforms("photo:1"))
        XCTAssertFalse(pipeline.handles("icon"))
        let options = LoomImageOptions(topLeft: 4, bottomRight: 4), size = CGSize(width: 10, height: 5)
        var shown: LoomPixelImage?
        let request = pipeline.loadImage("photo:1", size: size, scale: 2, options: options) { image, _ in
            shown = image
            loaded.fulfill()
        }
        XCTAssertNotNil(request)
        wait(for: [loaded], timeout: 5)
        XCTAssertEqual(shown?.pixelSize, CGSize(width: 20, height: 10))
        XCTAssertEqual(try pixel(shown, 0, 0), [0, 0, 0, 0])
        XCTAssertEqual(try pixel(shown, 19, 0), [255, 0, 0, 255])
        XCTAssertEqual(try pixel(shown, 0, 9), [0, 0, 255, 255])
        XCTAssertEqual(try pixel(shown, 19, 9), [0, 0, 0, 0])
        var cached: LoomPixelImage?
        XCTAssertNil(pipeline.loadImage("photo:1", size: size, scale: 2, options: options) { image, _ in cached = image })
        XCTAssertTrue(cached === shown)
        XCTAssertEqual(pipeline.loads, 1)
    }

    func testABakingLoaderKeepsItsPicture() throws {
        LoomImagePipeline.purge()
        defer { LoomImagePipeline.purge() }
        let photo = try halves(), pipeline = LoomImagePipeline(), loaded = expectation(description: "loaded")
        pipeline.register("baked:", baking: { _, _, _, options, deliver in
            XCTAssertEqual(options.topLeft, 4)
            deliver(photo, true)
            return nil
        })
        var shown: LoomPixelImage?
        let request = pipeline.loadImage("baked:1", size: CGSize(width: 5, height: 5), scale: 2, options: LoomImageOptions(radius: 4)) { image, _ in
            shown = image
            loaded.fulfill()
        }
        XCTAssertNotNil(request)
        wait(for: [loaded], timeout: 5)
        XCTAssertEqual(shown?.pixelSize, photo.pixelSize)
        XCTAssertEqual(try pixel(shown, 0, 0), [0, 0, 255, 255])
        XCTAssertEqual(try pixel(shown, 19, 19), [255, 0, 0, 255])
    }

    func testBlurMixesNeighboursAndLeavesFarPixels() throws {
        let photo = try halves(80), size = CGSize(width: 40, height: 40)
        let sharp = LoomImageTransform.apply(photo, size: size, scale: 2, options: LoomImageOptions())
        let blurred = LoomImageTransform.apply(photo, size: size, scale: 2, options: LoomImageOptions(blur: 3))
        XCTAssertEqual(try pixel(sharp, 38, 40), [0, 0, 255, 255])
        XCTAssertEqual(try pixel(blurred, 2, 40), [0, 0, 255, 255])
        XCTAssertEqual(try pixel(blurred, 77, 40), [255, 0, 0, 255])
        let edge = try pixel(blurred, 38, 40)
        XCTAssertGreaterThan(edge[0], 60)
        XCTAssertGreaterThan(edge[2], 60)
        XCTAssertEqual(edge[3], 255)
    }

    func testSizesOutOfRangeAreRefused() throws {
        let photo = try halves()
        for size in [CGSize.zero, CGSize(width: 1e30, height: 10), CGSize(width: CGFloat.nan, height: 10)] {
            XCTAssertNil(LoomImageTransform.apply(photo, size: size, scale: 2, options: LoomImageOptions()))
        }
        XCTAssertNil(LoomImageTransform.apply(photo, size: CGSize(width: 10, height: 10), scale: 0, options: LoomImageOptions()))
    }

    func testArgumentsComparePortableColors() {
        let variants = [arguments(), arguments(mode: .fill(red)), arguments(mode: .fill(blue)), arguments(mode: .imageColor(red)), arguments(color: .fill(red)),
                        arguments(color: .gradient(colors: [red, blue], intensity: 1, rotation: 45)), arguments(LoomImageOptions(radius: 3)), arguments(mirror: true)]
        XCTAssertEqual(Set(variants + variants).count, variants.count)
        XCTAssertEqual(arguments(LoomImageOptions(radius: 8)).boundingSize, CGSize(width: 16, height: 16))
    }
}
