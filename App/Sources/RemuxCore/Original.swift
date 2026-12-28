import Foundation

/// What happened to the original after converting
public enum Original: Sendable, Equatable {
    case kept
    /// Removing was wanted, but the MP4 is not a bit-identical copy
    case keptNotIdentical
    /// Removed as soon as all of the copy was checked
    case waitsForCheck
    /// The copy did not pass this check, or it could not be made
    case keptUnchecked
    case inTrash, deleted
    case notRemoved(String)

    public var isRemoved: Bool { self == .inTrash || self == .deleted }
    public var text: String? {
        switch self {
        case .kept: nil
        case .keptNotIdentical: "The original was kept, because the MP4 is not bit-identical"
        case .waitsForCheck: "The original will be removed after the full check of the copy"
        case .keptUnchecked: "The original was kept"
        case .inTrash: "The original was moved to the Trash"
        case .deleted: "The original was deleted. Its drive has no Trash"
        case .notRemoved(let reason): "The original could not be removed: \(reason)"
        }
    }

    /// Also with another spelling ("movie.mp4" and "Movie.mp4") or through a link
    public static func isSameFile(_ a: URL, _ b: URL) -> Bool {
        func id(_ url: URL) -> [NSObject]? {
            // Made anew, because URLs remember these values
            let v = try? URL(fileURLWithPath: url.resolvingSymlinksInPath().path).resourceValues(forKeys: [.fileResourceIdentifierKey, .volumeIdentifierKey])
            guard let file = v?.fileResourceIdentifier as? NSObject, let volume = v?.volumeIdentifier as? NSObject else { return nil }
            return [file, volume]
        }
        guard let a = id(a), let b = id(b) else { return false }
        return a == b
    }

    /// Replaced while checking, so that the checks leave nothing in the Trash
    nonisolated(unsafe) static var trash: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }
    /// Network drives usually have no Trash. Only then the file is deleted at once.
    static func remove(_ file: URL, trash: (URL) throws -> Void = trash) -> Original {
        do {
            do { try trash(file); return .inTrash } catch CocoaError.featureUnsupported {
                try FileManager.default.removeItem(at: file)
                return .deleted
            }
        } catch { return .notRemoved(error.localizedDescription) }
    }
}
