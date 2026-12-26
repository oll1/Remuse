import Foundation

/// Folder for the app's own data
public enum AppFolder {
    public static var url: URL { URL.applicationSupportDirectory.appendingPathComponent("Remuse") }
}

/// The app was called RemuxToMp4 until December 25, 2026. Moves what was saved under that name.
public enum OldName {
    public static let name = "RemuxToMp4"
    static let bundleID = "io.github.oll1.remuxtomp4"

    /// Must run before settings or data are read.
    public static func moveData() {
        moveFolder(from: URL.applicationSupportDirectory.appendingPathComponent(name), to: AppFolder.url)
        copySettings(UserDefaults.standard.persistentDomain(forName: bundleID) ?? [:], to: .standard)
    }

    /// Never replaces a folder that is already there.
    static func moveFolder(from old: URL, to new: URL) {
        let fm = FileManager.default
        guard fm.fileExists(atPath: old.path), !fm.fileExists(atPath: new.path) else { return }
        try? fm.moveItem(at: old, to: new)
    }

    /// Copies only once, so that settings removed later don't come back. Newer settings win.
    static func copySettings(_ old: [String: Any], to settings: UserDefaults) {
        let done = "copiedOldSettings"
        guard !settings.bool(forKey: done) else { return }
        for (key, value) in old where settings.object(forKey: key) == nil { settings.set(value, forKey: key) }
        settings.set(true, forKey: done)
    }
}
