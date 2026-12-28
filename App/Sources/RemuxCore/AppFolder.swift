import Foundation

/// Folder for the app's own data
public enum AppFolder {
    public static var url: URL { URL.applicationSupportDirectory.appendingPathComponent("Remuse") }
}
