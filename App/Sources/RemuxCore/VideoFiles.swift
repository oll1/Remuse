import Foundation

public enum VideoFiles {
    /// The file itself, or all videos in a folder: MKVs to convert and finished MP4s to update, with all subfolders
    public static func find(_ url: URL) -> [URL] {
        let url = url.standardizedFileURL, fm = FileManager.default
        var isFolder: ObjCBool = false
        fm.fileExists(atPath: url.path, isDirectory: &isFolder)
        // Missing files are added as well, so the queue shows what is wrong
        guard isFolder.boolValue else { return ["mkv", "m2ts", "mp4", "m4v", "mov"].contains(url.pathExtension.lowercased()) ? [url] : [] }
        let all = fm.enumerator(at: url, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles, .skipsPackageDescendants])
        return (all?.allObjects as? [URL] ?? []).filter { ["mkv", "mp4", "m4v"].contains($0.pathExtension.lowercased()) }.map(\.standardizedFileURL)
            .sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }
}
