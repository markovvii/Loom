import Foundation
import LoomWireBytes
import XCTest
@testable import LoomGLTF

final class GLTFWebPTests: XCTestCase {
    private struct Sample {
        let name: String
        let width: Int
        let height: Int
        let checksum: UInt32
        let webp: String
    }

    private let samples = [
        Sample(name: "segmentsAndPartitions", width: 62, height: 29, checksum: 0x26B8AB9A, webp: "UklGRogAAABXRUJQVlA4IHwAAADyAwCdASo+AB0AP5FK5HIjkdHO+jt5BPYAYVmvgA2/oTlj8OMjcu/oABwAABUAAAIAAAIAAAIAAAIAAAIAAP7Vt7bfvDmSSLnfP/yjSM2plNJ+gY3yU2k48ACp+q1IrhainDXKEV1BucOUONYgAAAAAAAAAAAAAAAAAAAA"),
        Sample(name: "strongFilter", width: 48, height: 32, checksum: 0x90FA0CA6, webp: "UklGRkIAAABXRUJQVlA4IDYAAAAQAwCdASowACAAPxF+rmI0rCW0pWKUIglnAMXIDwhVwAAA/uHDf+4P1B/EGNqDU/YZ2zxmUAA="),
        Sample(name: "simpleFilter", width: 35, height: 27, checksum: 0x0AF2D9CB, webp: "UklGRtQAAABXRUJQVlA4IMgAAADyBACdASojABsAPpE6lUeloyIhMBVdVLASCWgAnTKDzbYSgArAhGK9lAuKmWerXNAA/SEah0N3M/Lkx2ORce+vzs3b0a22mVR/62z5fVT+Ra0vwEBFgvlmhhrxnzC2abDdtAawnqagJMe3RLuxfNeI7TspgGw112YA4GvWkyGnNAXoyYRUWHyf2ejy8p2F+d4IP2mDIXWDlA4isk0au0jPl2SbaSVhuMbsn+Qng5MTyXRdBw7wASvETyW65V/x8fYi7L4RXA1EAA=="),
        Sample(name: "sharpFilter", width: 41, height: 23, checksum: 0x6D557FF2, webp: "UklGRtAAAABXRUJQVlA4IMQAAACwBgCdASopABcAPpE8mUkloyIhKrgMAL4SCWgAnTKEfxFK+AAJtvRejLDK8v9ZdjgmVr8GUwInzZNEVGvFWAD9IPY33cZF5y1eFJ1tWD9b6oNP3n/oVv5Fs1NmgMvVLpUM3cXqNCaCRL8iuvnSLnT9gKAgjvRHmnhKVUYB1n7Ste1QQCKCY0h2CdC9jFb5h1fDGQtcQuXKg1Z6bgFiToFusbWfftYuDlszDaYLRo70eCWQ8B5seNjuIS+mqc21hirJeAAA"),
        Sample(name: "horizontalAlpha", width: 5, height: 12, checksum: 0xCDE5EFBE, webp: "UklGRlwAAABXRUJQVlA4WAoAAAAQAAAABAAACwAAQUxQSAsAAAAFDzAzERGiHhH9DwBWUDggKgAAAJIBAJ0BKgUADAAYuH4nsAJ0ugADmAD+575Pj/4hziC2o2v+LYkkHgAAAA=="),
        Sample(name: "verticalAlpha", width: 7, height: 5, checksum: 0x50F35C11, webp: "UklGRowAAABXRUJQVlA4WAoAAAAQAAAABgAABAAAQUxQSBMAAAAJFyAQSPIX22OqiAiNwYjofwgAAFZQOCBSAAAAUAIAnQEqBwAFAADAEiWwAnS6AfgAAzIaz3IAAP7zdzE7jXR3+357+csr/zP8Yv+/eMZ//DX/s3+Rp/wbanvvf/kVdR1ictv8+jW1/+Kd5r0AAA=="),
        Sample(name: "gradientAlpha", width: 2, height: 27, checksum: 0xB070713C, webp: "UklGRpIAAABXRUJQVlA4WAoAAAAQAAAAAQAAGgAAQUxQSCcAAAANYBoAQBos2V16BckSXAORQ2yL1vfTLoiIBL98o7ZuL58Ize4Ub5EAVlA4IEQAAADSAQCdASoCABsAE9hCI5wCdMoR3AG9UAD+2O7/5+Z/un+B+dPAgQLv+/8Ei/VP+bNr/Uejvuv/Nm1/qbz1QOcedGAAAA=="),
        Sample(name: "plainAlpha", width: 1, height: 1, checksum: 0x2144DF1C, webp: "UklGRkwAAABXRUJQVlA4WAoAAAAQAAAAAAAAAAAAQUxQSAIAAAAAAFZQOCAkAAAAcAEAnQEqAQABAAkArCWgAnQBQAAA/uLgtcXNkDDw7ubr0rAA"),
        Sample(name: "allBlockModes", width: 33, height: 31, checksum: 0xABA5F3FD, webp: "UklGRjIBAABXRUJQVlA4ICYBAABQCACdASohAB8APpE+mUkloyIhKqgAsBIJbACnTUE/D+O0QDxgYIB+wHvAfgBlgBCXnbqoQ/fuJ+zxfVLaIaVdufquHPxgSibe9gAA/v72XY6L42qVl1Y/zX6kT4Ff6EnHgMjoMMgyTtgZP6jT+8mMkWZORWODf3/+o6KNzfzzpHVB1W6jnarR4a5agUspngGZ6z2N7z8ymEzbfVbfeQEp4DH+qv0zvP175sL7wb/69EOb8fuDf9yX5/26N2kgObfOtf7OKg9cYsmVgV7S/xz3TtMHx8NXOI9sT50SDHvH67plLhpqE1xtTYEkj2FX7Ge+s48Pxxd6YNa7z1GzCniDvcrV2vByewTBAW3dfNiAIq1FsujmIoIMr6uA44D+GTUuFMeAAAA="),
        Sample(name: "palette", width: 19, height: 41, checksum: 0xAF8EC961, webp: "UklGRkgAAABXRUJQVlA4TDsAAAAvEgAKABcgEG1q/kZ3OZdAINHIZX+iBQQCiT9LNLMsMP/Bjw4Ms5G0EiuxPiM5rHf/iP5PQF5U3XkABQA="),
        Sample(name: "largePalette", width: 27, height: 19, checksum: 0x37B83BE9, webp: "UklGRowAAABXRUJQVlA4TH8AAAAvGoAEEJ9hGIAazl4hxXCvBMa4FMgCTHB6oxrUqFLJwEDaNp7mrgoqbv+t3IKQIIVUPYJD8rWhXW1o9/K5uHeUIZQhlOHPUWAbAGCZGLVt2///2C2i//FBTLlUddN2/TBO87Ju+3Fe9/N+/yVAhAlFMyzHC6IkK6qmG6ZlO64HAA=="),
        Sample(name: "predictor", width: 9, height: 36, checksum: 0xB6724945, webp: "UklGRkQAAABXRUJQVlA4TDgAAAAvCMAIELkyRPQ/dhHR/wCRIAgnzf7/YTYbSNsm2+7/lgUCSTT7bkyQbYt7j30P8g0hfAa/9Ab3AA=="),
        Sample(name: "subtractGreen", width: 10, height: 28, checksum: 0x5560DE4E, webp: "UklGRngAAABXRUJQVlA4TGsAAAAvCcAGAM10IaL/AQZtG0k6q/xB7z2RjgGCtm2z7eF96FbQtg3DH3H/FmrbtmEMcEt94/pYXVtd2cvKnpd35niOMUYpJYEEEnDAAQcUUEAfd96eBBhggAEFGECAX6cuwH9O5duz7vF+KMCAAAA="),
        Sample(name: "manyTransforms", width: 48, height: 32, checksum: 0x6405DF3E, webp: "UklGRo4BAABXRUJQVlA4TIEBAAAvL8AHALmM6H/sIqL/AYiNJCmS4pnBfyOZ+b9mtkdqCxy4beNIWkzJtvz53jzraYctApIUBxZo27aNimzyVj3x9ovjOCcnx3Y2DCMtEgB4d3MzmXT6KkKIskuea6LS6Azm/tw8fLCFQCL7wcC5Q2BLAvYa6OsCrRjnMjA2Bd8Q5L8RnDsFNhMwDMx1gSaKcQN9Q/DsE6RlH+A4vlOwzQRhGJibAk2IIjfQ1gX3HkFYInsFx+eCfZsgLhi4NwV1Esa5EHVN8N8tWBZIZC/gLxTwcr9SXOiV8sSlMs1KZZqtFNkDFgrgUplmpTLN7lErAlwq06xU5tkdSkUkXCrTrFQ2sztslGlWKtOsVLazGy4URnqlEOVSKWa32CoMe6UQulSqf3iHjWLDXimELpXpHy4UO9srRUWXSv0P7zEpDvZXik69VBb/8IHbu3tCe3fPaO/uDe3dfaC9u2+0d/fL7d3toL27PbR3d4j27k7Q3t0pt3d3jvbuLtHe3RXau7tGd3cyAA==")
    ]

    private func bytes(_ sample: Sample) throws -> [UInt8] { [UInt8](try XCTUnwrap(Data(base64Encoded: sample.webp))) }

    func testReadsTheSamePixelsAsLibwebp() throws {
        for sample in samples {
            let image = try XCTUnwrap(GLTFWebP.rgba(bytes(sample), maxSourcePixels: sample.width * sample.height), sample.name)
            try image.checkTextureSizes(bytes(sample), named: sample.name)
            XCTAssertEqual([image.width, image.height], [sample.width, sample.height], sample.name)
            XCTAssertEqual(LoomInflater.crc32(image.pixels[...]), sample.checksum, sample.name)
        }
    }

    func testRejectsImagesOverThePixelLimitAndCutFiles() throws {
        for sample in samples {
            let webp = try bytes(sample)
            XCTAssertNil(GLTFWebP.rgba(webp, maxSourcePixels: sample.width * sample.height - 1), sample.name)
            XCTAssertNil(GLTFWebP.rgba(webp, maxSourcePixels: sample.width * sample.height - 1, maxDimension: 1), sample.name)
            for length in webp.indices { XCTAssertNil(GLTFWebP.rgba(Array(webp.prefix(length)), maxSourcePixels: 4096), "\(sample.name) \(length)") }
        }
    }

    func testRejectsAContainerLongerThanTheFile() throws {
        var webp = try bytes(samples[1])
        webp[4] += 2
        XCTAssertNil(GLTFWebP.rgba(webp, maxSourcePixels: 4096))
        XCTAssertNotNil(GLTFWebP.rgba(webp + [0, 0], maxSourcePixels: 4096))
    }

    func testReadsADistanceSymbolOutsideTheAlphabetAsLibwebp() throws {
        let webp = [UInt8](try XCTUnwrap(Data(base64Encoded: "UklGRiIAAABXRUJQVlA4TBYAAAAvAwAAEGhCAQrQ/wMgAwAAAAAAAAAA")))
        XCTAssertEqual(GLTFWebP.rgba(webp, maxSourcePixels: 4)?.pixels, Array([[0, 9, 0, 255], [0, 9, 0, 255], [0, 9, 0, 255], [0, 9, 0, 255]].joined()))
    }

    func testRejectsAnimationsAndACanvasOfAnotherSize() throws {
        let sample = try XCTUnwrap(samples.first { $0.name == "verticalAlpha" })
        var webp = try bytes(sample)
        webp[20] |= 2
        XCTAssertNil(GLTFWebP.rgba(webp, maxSourcePixels: 1024))
        webp[20] &= ~2
        XCTAssertNotNil(GLTFWebP.rgba(webp, maxSourcePixels: 1024))
        webp[24] += 1
        XCTAssertNil(GLTFWebP.rgba(webp, maxSourcePixels: 1024))
    }

    func testTheAlphaHintDoesNotChangePixels() throws {
        let sample = try XCTUnwrap(samples.first { $0.name == "predictor" })
        var webp = try bytes(sample)
        webp[24] ^= 0x10
        XCTAssertEqual(LoomInflater.crc32(try XCTUnwrap(GLTFWebP.rgba(webp, maxSourcePixels: 1024)).pixels[...]), sample.checksum)
    }

    func testTheReservedAlphaBitsAreIgnored() throws {
        let sample = try XCTUnwrap(samples.first { $0.name == "verticalAlpha" })
        var webp = try bytes(sample)
        XCTAssertEqual(Array(webp[30..<34]), Array("ALPH".utf8))
        webp[38] |= 0xC0
        XCTAssertEqual(LoomInflater.crc32(try XCTUnwrap(GLTFWebP.rgba(webp, maxSourcePixels: 1024)).pixels[...]), sample.checksum)
        webp[38] |= 0x20
        XCTAssertNil(GLTFWebP.rgba(webp, maxSourcePixels: 1024))
    }

    private func sparseGroups(_ count: Int, side: Int) -> [UInt8] {
        var bits: [Bool] = []
        func put(_ value: Int, _ width: Int) { bits += (0..<width).map { value >> $0 & 1 == 1 } }
        func single(_ symbol: Int) {
            put(1, 1)
            put(0, 1)
            put(1, 1)
            put(symbol, 8)
        }
        put(0x2F, 8)
        put(side - 1, 14)
        put(side - 1, 14)
        put(0, 5)
        put(1, 1)
        put(11, 4)
        put(1, 1)
        put(7, 3)
        put(0, 1)
        for symbol in [(count - 1) & 255, (count - 1) >> 8, 0, 255, 0] { single(symbol) }
        for _ in 0..<(count * 5) { put(1, 4) }
        put(0, 64)
        let body = stride(from: 0, to: bits.count / 8 * 8, by: 8).map { start in (0..<8).reduce(UInt8(0)) { $0 | (bits[start + $1] ? 1 << UInt8($1) : 0) } }
        func size(_ value: Int) -> [UInt8] { (0..<4).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) } }
        return Array("RIFF".utf8) + size(body.count + 12) + Array("WEBPVP8L".utf8) + size(body.count) + body
    }

    func testReadsAGroupWithALargeNumber() throws {
        for count in [2, 65_536] {
            let image = try XCTUnwrap(GLTFWebP.rgba(sparseGroups(count, side: 1), maxSourcePixels: 1), "\(count)")
            XCTAssertEqual(image.pixels, [0, 0, 0, 0])
        }
    }

    func testDamagedFilesDoNotCrash() throws {
        for sample in samples {
            let webp = try bytes(sample)
            for index in 12..<webp.count {
                for change: UInt8 in [1, 0x10, 0x80, 0xFF] {
                    var damaged = webp
                    damaged[index] ^= change
                    let image = GLTFWebP.rgba(damaged, maxSourcePixels: 4096)
                    XCTAssertEqual(image?.pixels.count, image.map { $0.width * $0.height * 4 }, "\(sample.name) \(index)")
                }
            }
        }
    }

    func testTexturesKeepWebPImages() throws {
        for sample in samples {
            let webp = Data(try bytes(sample))
            let texture = try XCTUnwrap(GLTFTextureDecoder.rgba(webp, maxDimension: 64, maxSourcePixels: 4096), sample.name)
            XCTAssertEqual([texture.width, texture.height], [sample.width, sample.height], sample.name)
            XCTAssertEqual(LoomInflater.crc32([UInt8](texture.pixels)[...]), sample.checksum, sample.name)
        }
    }

    func testTexturesShrinkWebPImages() throws {
        let sample = try XCTUnwrap(samples.first { $0.name == "gradientAlpha" })
        let webp = try bytes(sample)
        let pixels = try XCTUnwrap(GLTFWebP.rgba(webp, maxSourcePixels: 4096)).pixels
        let texture = try XCTUnwrap(GLTFTextureDecoder.rgba(Data(webp), maxDimension: 9, maxSourcePixels: 4096))
        XCTAssertEqual([texture.width, texture.height], [1, 9])
        for (index, value) in texture.pixels.enumerated() {
            let block = stride(from: index / 4 * 24 + index % 4, to: (index / 4 + 1) * 24, by: 4).map { Double(pixels[$0]) }
            XCTAssertEqual(Double(value), block.reduce(0, +) / 6, accuracy: 0.51)
        }
        XCTAssertTrue(stride(from: 3, to: pixels.count, by: 4).contains { (1..<255).contains(pixels[$0]) })
    }
}
