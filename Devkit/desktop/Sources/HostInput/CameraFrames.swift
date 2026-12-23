#if os(Linux) || os(Windows)
import CLoomHost
import Foundation
import PlatformServices

package enum CameraFrames {
    private static let lock = NSLock()
    private static var lastID: UInt32 = 0
    private struct Stream {
        let sample: (PlatformVideoFrame, Int64) -> Void
        let failed: (PlatformCameraFailure) -> Void
    }
    private static var streams: [UInt32: Stream] = [:]

    package static func active(_ id: UInt32) -> Bool { lock.withLock { streams[id] != nil } }

    package static func deliver(_ id: UInt32, _ info: LoomCameraFrame) {
        guard active(id) else { return }
        guard let frame = unpack(info, read: copyPixels) else {
            finish(id, 3)
            return
        }
        let stream = lock.withLock { streams[id] }
        stream?.sample(frame, info.time)
    }

    private static func remove(_ id: UInt32) -> Stream? {
        lock.withLock { streams.removeValue(forKey: id) }
    }

    package static func finish(_ id: UInt32, _ result: UInt32) {
        guard let stream = remove(id) else { return }
        switch result {
        case 1: stream.failed(.permissionDenied)
        case 2: stream.failed(.deviceRemoved)
        default: stream.failed(.unavailable)
        }
    }

    package static func observe(sample: @escaping (PlatformVideoFrame, Int64) -> Void, failed: @escaping (PlatformCameraFailure) -> Void,
                               begin: (UInt32) -> Void) -> PlatformObservation {
        let id = lock.withLock {
            repeat { lastID &+= 1 } while streams[lastID] != nil
            streams[lastID] = Stream(sample: sample, failed: failed)
            return lastID
        }
        begin(id)
        return PlatformBlockObservation { _ = remove(id) }
    }

    package static func start(sample: @escaping (PlatformVideoFrame, Int64) -> Void, failed: @escaping (PlatformCameraFailure) -> Void,
                             run: @escaping (UInt32) -> UInt32) -> PlatformObservation {
        observe(sample: sample, failed: failed) { id in
            DispatchQueue.global(qos: .userInitiated).async { finish(id, run(id)) }
        }
    }

    private static func copyPixels(_ count: Int) -> [UInt8]? {
        var pixels = [UInt8](repeating: 0, count: count)
        return loom_camera_copy(&pixels, count) ? pixels : nil
    }

    static func unpack(_ info: LoomCameraFrame, read: (Int) -> [UInt8]?) -> PlatformVideoFrame? {
        guard let width = Int(exactly: info.width), let height = Int(exactly: info.height),
              width.isMultiple(of: 2), height.isMultiple(of: 2), info.time >= 0,
              info.rotation.isMultiple(of: 90), let turn = PlatformVideoFrame.Turn(rawValue: info.rotation / 90) else { return nil }
        #if os(Windows)
        guard info.time <= Int64.max / 100 else { return nil }
        #endif
        let count = PlatformVideoFrame.bytes(width: width, height: height)
        guard count > 0, let pixels = read(count), pixels.count == count else { return nil }
        let look = PlatformVideoFrame.Look(matrix: info.bt601 ? .bt601 : .bt709, isFullRange: info.full, turn: turn)
        #if os(Windows)
        return PlatformVideoFrame(width: width, height: height, look: look, nv12: pixels, stride: width)
        #else
        return PlatformVideoFrame(width: width, height: height, look: look, planes: pixels)
        #endif
    }
}
#endif
