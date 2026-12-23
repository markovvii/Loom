#if os(Windows) && LOOM_PLATFORM_SERVICES
import CLoomHost
import Foundation
import HostInput
import PlatformServices
import PlatformWindows

private enum Capability {
    private static let replies = HostReplies<Int32?>()

    static func access(_ name: String) -> Int32? { known(loom_capability_access(name)) }

    static func request(_ name: String, _ reply: @escaping (Int32?) -> Void) {
        loom_capability_request(replies.add(reply), name) { Capability.replies.answer($0, Capability.known($1)) }
    }

    private static func known(_ status: Int32) -> Int32? { status < 0 ? nil : status }
}

final class HostCapture: WindowsCaptureHost, WindowsCameraHost {
    func access(to device: PlatformCaptureDevice) -> Int32? { Capability.access(Self.name(device)) }

    func requestAccess(to device: PlatformCaptureDevice, reply: @escaping (Int32?) -> Void) { Capability.request(Self.name(device), reply) }

    func openMediaFoundationCamera(symbolicLink: String, sample: @escaping (PlatformVideoFrame, Int64) -> Void,
                                   failed: @escaping (PlatformCameraFailure) -> Void) -> PlatformObservation? {
        guard !symbolicLink.isEmpty, !symbolicLink.utf8.contains(0) else { return nil }
        return CameraFrames.observe(sample: sample, failed: failed) { id in
            WindowsPlatform.onMain {
                guard CameraFrames.active(id) else { return }
                loom_camera_start(id, symbolicLink, { CameraFrames.active($0) }, { CameraFrames.deliver($0, $1) }, { CameraFrames.finish($0, $1) })
            }
        }
    }

    private static func name(_ device: PlatformCaptureDevice) -> String {
        switch device {
        case .audio: return "microphone"
        case .video: return "webcam"
        }
    }
}

final class HostLocation: WindowsLocationHost {
    private static let accesses = HostReplies<Int32>()
    private static let places = HostReplies<WindowsLocationReply>()

    func requestAccess(reply: @escaping (Int32) -> Void) {
        loom_location_access(Self.accesses.add(reply)) { HostLocation.accesses.answer($0, $1) }
    }

    func capabilityAccess() -> Int32? { Capability.access("location") }

    func requestReading(_ query: WindowsLocationQuery, reply: @escaping (WindowsLocationReply) -> Void) -> PlatformObservation {
        let id = Self.places.add(reply)
        loom_location_find(id, query.desiredAccuracyInMeters, Self.ticks(query.maximumAge), Self.ticks(query.timeout)) {
            HostLocation.places.answer($0, HostLocation.reply($1))
        }
        return PlatformBlockObservation {
            Self.places.remove(id)
            loom_location_cancel(id)
        }
    }

    private static func ticks(_ seconds: TimeInterval) -> Int64 { Int64(seconds * WindowsLocationReading.ticksPerSecond) }

    static func reply(_ place: LoomPlace) -> WindowsLocationReply {
        guard place.failure == 0 else { return .failed(code: place.failure) }
        func known(_ value: Double) -> Double? { value.isNaN ? nil : value }
        return .reading(WindowsLocationReading(latitude: place.latitude, longitude: place.longitude, accuracy: place.accuracy,
                                               altitude: known(place.altitude), altitudeAccuracy: known(place.altitude_accuracy),
                                               heading: known(place.heading), speed: known(place.speed), universalTime: place.time))
    }
}
#endif
