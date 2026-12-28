import Foundation
import RemuxCore
import Security

@MainActor
enum Preferences {
    static let replaceKey = "replaceExisting"
    static var replaceExisting: Bool {
        get { UserDefaults.standard.bool(forKey: replaceKey) }
        set { UserDefaults.standard.set(newValue, forKey: replaceKey) }
    }

    static let checkCopiesKey = "checkCopies"
    static var checkCopies: Bool { UserDefaults.standard.bool(forKey: checkCopiesKey) }

    /// For files added to the queue; each file has its own switch
    static let keepDolbyVisionKey = "keepDolbyVision", keepTrueHDKey = "keepTrueHD"
    static var keepDolbyVision: Bool { UserDefaults.standard.object(forKey: keepDolbyVisionKey) as? Bool ?? true }
    static func applyDefaults(to settings: inout JobSettings) {
        settings.keepsDolbyVision = keepDolbyVision
        settings.keepsTrueHD = UserDefaults.standard.bool(forKey: keepTrueHDKey)
    }

    static let checksForUpdatesKey = "checksForUpdates"
    static var checksForUpdates: Bool { UserDefaults.standard.object(forKey: checksForUpdatesKey) as? Bool ?? true }

    static let removeOriginalKey = "removeOriginal"
    static var removeOriginal: Bool { UserDefaults.standard.bool(forKey: removeOriginalKey) }

    /// On until a folder was chosen, because that is where files are saved by default
    static var saveNextToOriginal: Bool {
        get { UserDefaults.standard.object(forKey: "saveNextToOriginal") as? Bool ?? MediaKind.allCases.allSatisfy { outputFolder(for: $0) == nil } }
        set { UserDefaults.standard.set(newValue, forKey: "saveNextToOriginal") }
    }

    static var addsChecksums: Bool {
        get { UserDefaults.standard.object(forKey: "addsChecksums") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "addsChecksums") }
    }

    /// For originals that are converted
    static var addsChecksumsToMKVs: Bool {
        get { UserDefaults.standard.object(forKey: "addsChecksumsToMKVs") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "addsChecksumsToMKVs") }
    }

    static var addsPoster: Bool {
        get { UserDefaults.standard.bool(forKey: "addsPoster") }
        set { UserDefaults.standard.set(newValue, forKey: "addsPoster") }
    }

    static var useSeasonFolders: Bool {
        get { UserDefaults.standard.object(forKey: "useSeasonFolders") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "useSeasonFolders") }
    }

    static func outputFolder(for kind: MediaKind) -> URL? {
        UserDefaults.standard.string(forKey: "outputFolder.\(kind.rawValue)").map { URL(fileURLWithPath: $0) }
    }
    static func setOutputFolder(_ url: URL?, for kind: MediaKind) {
        UserDefaults.standard.set(url?.path, forKey: "outputFolder.\(kind.rawValue)")
    }

    // MARK: Discs

    static let readDiscsKey = "readDiscs"
    static var readDiscs: Bool { UserDefaults.standard.object(forKey: readDiscsKey) as? Bool ?? true }

    static func ripFolder(for kind: MediaKind) -> URL {
        UserDefaults.standard.string(forKey: "ripFolder.\(kind.rawValue)").map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Movies", isDirectory: true)
    }
    static func setRipFolder(_ url: URL, for kind: MediaKind) { UserDefaults.standard.set(url.path, forKey: "ripFolder.\(kind.rawValue)") }

    /// Languages that are ripped besides English, such as "deu"
    static var ripLanguages: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: "ripLanguages") ?? []) }
        set { UserDefaults.standard.set(newValue.sorted(), forKey: "ripLanguages") }
    }

    static var addsDetailsToRips: Bool {
        get { UserDefaults.standard.object(forKey: "addsDetailsToRips") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "addsDetailsToRips") }
    }

    static var addsChecksumsToRips: Bool {
        get { UserDefaults.standard.bool(forKey: "addsChecksumsToRips") }
        set { UserDefaults.standard.set(newValue, forKey: "addsChecksumsToRips") }
    }

    /// Series are converted after ripping, movies stay MKV with Atmos
    static func convertsRips(of kind: MediaKind) -> Bool {
        UserDefaults.standard.object(forKey: "convertRips.\(kind.rawValue)") as? Bool ?? (kind == .tvShow)
    }
    static func setConvertsRips(_ on: Bool, of kind: MediaKind) { UserDefaults.standard.set(on, forKey: "convertRips.\(kind.rawValue)") }

    // MARK: TMDB key, stored in the keychain

    enum KeyStatus: Equatable {
        case found(String), missing, denied, unreadable(String)

        init(_ status: OSStatus, _ data: Data?) {
            switch status {
            case errSecSuccess: self = data.map { .found(String(decoding: $0, as: UTF8.self)) } ?? .unreadable("The entry is empty.")
            case errSecItemNotFound: self = .missing
            case errSecUserCanceled, errSecAuthFailed: self = .denied
            default: self = .unreadable(SecCopyErrorMessageString(status, nil) as String? ?? "Error \(status)")
            }
        }
    }

    /// Kept until the app quits, so that macOS doesn't ask for access again with every title.
    /// A missing key is not remembered, because it can still arrive from another Mac.
    private static var cachedStatus: KeyStatus?
    static var tmdbKeyStatus: KeyStatus { cachedStatus ?? readTMDBKey() }
    static var tmdbKey: String? { if case .found(let key) = tmdbKeyStatus { key } else { nil } }

    /// Reads the keychain again, so macOS can ask for access again.
    @discardableResult
    static func readTMDBKey() -> KeyStatus {
        var found = read(syncedItem)
        // Without a key from another Mac, or in an app that is only signed for this Mac
        if !syncsKey || found == .missing {
            found = readLocalKey()
            // Only removed here when it can be read from the synced keychain
            if syncsKey, case .found(let key) = found, saveSynced(key), read(syncedItem) == found { deleteLocalKey() }
        }
        cachedStatus = found == .missing ? nil : found
        return found
    }

    /// Returns false when the keychain refuses to store the key.
    static func setTMDBKey(_ key: String) -> Bool {
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        cachedStatus = key.isEmpty ? nil : .found(key)
        if key.isEmpty {
            SecItemDelete(syncedItem as CFDictionary)
            deleteLocalKey()
            return true
        }
        if syncsKey {
            guard saveSynced(key) else { return false }
            deleteLocalKey()
            return true
        }
        deleteLocalKey()
        return SecItemAdd(localItem().merging([kSecValueData as String: Data(key.utf8)]) { $1 } as CFDictionary, nil) == errSecSuccess
    }

    /// iCloud Keychain needs an app signed with a provisioning profile, see build.sh.
    static let syncsKey = SecTaskCreateFromSelf(nil).flatMap { SecTaskCopyValueForEntitlement($0, "keychain-access-groups" as CFString, nil) } != nil

    /// Where the key is saved and the names to find it in Keychain Access. Doesn't read the key, so macOS doesn't ask for access.
    static var keyLocation: (keychain: String, entry: String)? {
        func exists(_ item: [String: Any]) -> Bool { SecItemCopyMatching(item as CFDictionary, nil) == errSecSuccess }
        let entry = "\(service) (\(account))"
        if syncsKey, exists(syncedItem) { return ("iCloud Keychain", entry) }
        return exists(localItem()) ? ("Login keychain of this Mac", entry) : nil
    }

    private static func read(_ item: [String: Any]) -> KeyStatus {
        var result: CFTypeRef?
        let status = SecItemCopyMatching(item.merging([kSecReturnData as String: true]) { $1 } as CFDictionary, &result)
        return KeyStatus(status, result as? Data)
    }

    private static func readLocalKey() -> KeyStatus {
        let found = read(localItem())
        guard found == .missing else { return found }
        // Saved before the app was renamed
        let new = [kSecAttrService as String: service, kSecAttrLabel as String: service]
        let status = SecItemUpdate(localItem(OldName.name) as CFDictionary, new as CFDictionary)
        return status == errSecSuccess ? read(localItem()) : KeyStatus(status, nil)
    }

    private static func saveSynced(_ key: String) -> Bool {
        let data: [String: Any] = [kSecValueData as String: Data(key.utf8), kSecAttrLabel as String: service]
        let status = SecItemUpdate(syncedItem as CFDictionary, data as CFDictionary)
        if status == errSecSuccess { return true }
        return status == errSecItemNotFound && SecItemAdd(syncedItem.merging(data) { $1 } as CFDictionary, nil) == errSecSuccess
    }

    private static func deleteLocalKey() {
        for name in [service, OldName.name] { SecItemDelete(localItem(name) as CFDictionary) }
    }

    nonisolated private static let service = "Remuse"
    private static let account = "TMDB API key"
    /// In the login keychain of this Mac
    private static func localItem(_ service: String = service) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }
    /// In iCloud Keychain. It stays on this Mac when that is turned off.
    private static var syncedItem: [String: Any] {
        localItem().merging([kSecAttrSynchronizable as String: true, kSecUseDataProtectionKeychain as String: true]) { $1 }
    }
}
