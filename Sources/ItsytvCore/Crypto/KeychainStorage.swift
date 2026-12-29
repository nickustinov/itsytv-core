import Foundation
import Security
import os.log

private let log = CoreLog(category: "Keychain")

/// Stores and retrieves HAP credentials in the system Keychain.
public enum KeychainStorage {

    private static let service = "com.itsytv.credentials"
    private static let migrationLock = NSLock()
    private static var migratedAccessibilityIDs: Set<String> = []

    enum LoadResult {
        case loaded(HAPCredentials)
        case notFound
        /// The keychain can't be read yet (a locked iPhone): the pairing is fine, try later.
        case unavailable(OSStatus)
        /// A saved pairing this build can never read – e.g. one saved by a differently
        /// signed build (free download vs Mac App Store) whose access prompt was denied.
        case unreadable(OSStatus)
    }

    /// What a failed read means for the pairing. Only errSecInteractionNotAllowed is
    /// temporary; anything else would block every connect, so the Apple TV pairs again.
    static func failureResult(for status: OSStatus) -> LoadResult {
        status == errSecInteractionNotAllowed ? .unavailable(status) : .unreadable(status)
    }

    public static func save(credentials: HAPCredentials, for deviceID: String) throws {
        let data = try JSONEncoder().encode(credentials)

        // Delete existing entry first
        let deleteQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: deviceID,
        ]
        let deleteStatus = SecItemDelete(deleteQuery as CFDictionary)
        if deleteStatus != errSecSuccess && deleteStatus != errSecItemNotFound {
            log.error("save(\(deviceID)): SecItemDelete of the old pairing failed with OSStatus \(deleteStatus)")
        }

        let addQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: deviceID,
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
        ]

        let status = SecItemAdd(addQuery as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw KeychainError.saveFailed(status)
        }
        markAccessibilityMigrated(deviceID)
    }

    public static func load(for deviceID: String, allowNameFallback: Bool = true) -> HAPCredentials? {
        if case .loaded(let credentials) = loadResult(for: deviceID, allowNameFallback: allowNameFallback) {
            return credentials
        }
        return nil
    }

    static func loadResult(for deviceID: String, allowNameFallback: Bool = true) -> LoadResult {
        switch loadExactResult(for: deviceID) {
        case .loaded(let exact):
            return .loaded(exact)
        case .unavailable(let status):
            return .unavailable(status)
        case .unreadable(let status):
            return .unreadable(status)
        case .notFound:
            break
        }

        guard allowNameFallback else { return .notFound }

        for candidateID in BonjourName.fallbackCandidateIDs(for: deviceID, among: allPairedDeviceIDs()) {
            switch loadExactResult(for: candidateID) {
            case .loaded(let fallback):
                log.info("Loaded credentials for \(deviceID) via Bonjour name fallback \(candidateID)")
                return .loaded(fallback)
            case .unavailable(let status):
                return .unavailable(status)
            case .unreadable, .notFound:
                // Another Apple TV's pairing this build can't read is no match either
                continue
            }
        }
        return .notFound
    }

    private static func loadExactResult(for deviceID: String) -> LoadResult {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: deviceID,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]

        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound {
            return .notFound
        }
        if status != errSecSuccess {
            log.error("load(\(deviceID)): SecItemCopyMatching failed with OSStatus \(status)")
            return failureResult(for: status)
        }
        guard let data = result as? Data else {
            return .notFound
        }

        migrateAccessibilityIfNeeded(for: deviceID)

        do {
            return .loaded(try JSONDecoder().decode(HAPCredentials.self, from: data))
        } catch {
            log.error("Failed to decode credentials for \(deviceID): \(error.localizedDescription)")
            return .notFound
        }
    }

    /// Upgrades older items saved with `kSecAttrAccessibleWhenUnlocked` to
    /// `kSecAttrAccessibleAfterFirstUnlock` so iOS pre-warming and Lock Screen /
    /// Control Center launches don't hit `errSecInteractionNotAllowed` (-25308).
    private static func migrateAccessibilityIfNeeded(for deviceID: String) {
        migrationLock.lock()
        let alreadyMigrated = migratedAccessibilityIDs.contains(deviceID)
        migrationLock.unlock()
        guard !alreadyMigrated else { return }

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: deviceID,
        ]
        let attributes: [String: Any] = [
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
        ]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecSuccess {
            markAccessibilityMigrated(deviceID)
        }
    }

    private static func markAccessibilityMigrated(_ deviceID: String) {
        migrationLock.lock()
        migratedAccessibilityIDs.insert(deviceID)
        migrationLock.unlock()
    }

    public static func delete(for deviceID: String) {
        _ = deleteItem(for: deviceID)
    }

    static func deletePairing(for deviceID: String) throws {
        let status = deleteItem(for: deviceID)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainError.deleteFailed(status)
        }
    }

    private static func deleteItem(for deviceID: String) -> OSStatus {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: deviceID,
        ]
        return SecItemDelete(query as CFDictionary)
    }

    public static func allPairedDeviceIDs() -> [String] {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitAll,
        ]

        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status != errSecSuccess && status != errSecItemNotFound {
            log.error("allPairedDeviceIDs: SecItemCopyMatching failed with OSStatus \(status)")
        }
        guard status == errSecSuccess, let items = result as? [[String: Any]] else {
            return []
        }
        log.debug("allPairedDeviceIDs: found \(items.count) items")

        return items.compactMap { $0[kSecAttrAccount as String] as? String }
    }

    public enum KeychainError: Swift.Error {
        case saveFailed(OSStatus)
        case deleteFailed(OSStatus)
    }
}
