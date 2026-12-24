#if os(Windows) && LOOM_PLATFORM_SERVICES
import CLoomHost
import Foundation
import PlatformServices
import PlatformWindows

private func image(_ picture: LoomShellPicture) -> PlatformImage? {
    let count = Int(picture.width) * Int(picture.height) * 4
    var bytes = [UInt8](repeating: 0, count: count)
    guard count > 0, loom_copy_picture(&bytes, count) else { return nil }
    return PlatformImage(width: Int(picture.width), height: Int(picture.height), pixels: PlatformPixels(premultipliedRGBA: Data(bytes)))
}

final class HostFileIcons: WindowsFileIconShell {
    private let system = WindowsWorkspace.systemFileIcons()

    func isLocalDirectory(at path: String) -> Bool? { system?.isLocalDirectory(at: path) }

    func systemIconIndex(for item: WindowsIconItem) -> Int32? { system?.systemIconIndex(for: item) }

    func association(forExtension ext: String) -> WindowsIconAssociation? { system?.association(forExtension: ext) }

    func defaultIcon(forProgID id: String) -> String? { system?.defaultIcon(forProgID: id) }

    func expandEnvironmentStrings(_ path: String) -> String? { system?.expandEnvironmentStrings(path) }

    func rasters(for source: WindowsIconSource, list: WindowsIconList) -> [PlatformImage] {
        guard case let .systemIndex(index) = source, list.rawValue > 32 else { return system?.rasters(for: source, list: list) ?? [] }
        return image(loom_file_icon_picture(index, UInt32(list.rawValue))).map { [$0] } ?? []
    }
}

final class HostFileThumbnails: WindowsThumbnailShell {
    private static let replies = HostReplies<PlatformImage?>()

    func fileState(at path: String) -> WindowsFileState? {
        let state = loom_file_state(path)
        return state.known ? WindowsFileState(attributes: state.attributes, lastWriteTime: state.written, size: state.size) : nil
    }

    func thumbnail(_ request: WindowsThumbnailRequest, reply: @escaping (PlatformImage?) -> Void) -> PlatformObservation {
        let id = Self.replies.add(reply)
        let started = loom_thumbnail_start(id, request.path, request.pixels, request.flags) { id, picture in
            HostFileThumbnails.replies.remove(id)?(image(picture))
        }
        if !started { Self.replies.answer(id, nil) }
        return PlatformBlockObservation {
            if Self.replies.remove(id) != nil { loom_thumbnail_cancel(id) }
        }
    }
}
#endif
