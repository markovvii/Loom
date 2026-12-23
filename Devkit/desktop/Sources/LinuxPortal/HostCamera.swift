import CLoomHost
import HostInput
import PlatformLinux
import PlatformServices

final class HostCamera: LinuxCameraHost {
    private let portal: Bool

    init(portal: Bool) { self.portal = portal }

    func openPipeWireCamera(uniqueID: String, videoNode: UInt32?, receive: @escaping (PlatformCameraEvent) -> Void) -> LinuxCameraConnection {
        guard portal, loom_camera_pipewire() else { return .useV4L2 }
        guard let node = videoNode else { return .failed(.deviceRemoved) }
        return .connected(open(node: node, direct: false, receive: receive))
    }

    func openV4L2Camera(node: UInt32, receive: @escaping (PlatformCameraEvent) -> Void) -> PlatformObservation? {
        open(node: node, direct: true, receive: receive)
    }

    private func open(node: UInt32, direct: Bool, receive: @escaping (PlatformCameraEvent) -> Void) -> PlatformObservation {
        CameraFrames.start(sample: { receive(.frame($0, timestampNanoseconds: $1)) }, failed: { receive(.failed($0)) }) { id in
            loom_camera_run(id, node, direct, { CameraFrames.active($0) }, { CameraFrames.deliver($0, $1) })
        }
    }
}
