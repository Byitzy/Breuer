import Foundation
import Security

/// `DeviceVault` on the iOS Keychain and the app container.
///
/// - The 32-byte state key and the backup key live in the Keychain as
///   generic passwords with `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`
///   (never synced, never restored to another phone).
/// - The device state itself is sealed by the crypto core with that key and
///   written to Application Support with complete-until-first-unlock file
///   protection, excluded from backups.
/// - Other people's identity public keys, pinned on first use, are kept as
///   Keychain items too (integrity matters, not secrecy).
/// - Everything is namespaced by the signed-in user id.
///
/// Values are never logged.
struct KeychainDeviceVault: DeviceVault {
    private static let service = "center.breuer.app.e2ee"

    private enum Item: String {
        case deviceId = "device-id"
        case stateKey = "state-key"
        case backupKey = "backup-key"
        case pin = "pin"
    }

    private func account(_ item: Item, _ userId: String) -> String { "\(item.rawValue).\(userId.lowercased())" }

    func deviceId(for userId: String) throws -> String? {
        try read(account(.deviceId, userId)).map { String(decoding: $0, as: UTF8.self) }
    }

    func setDeviceId(_ deviceId: String?, for userId: String) throws {
        try write(deviceId.map { Data($0.utf8) }, account(.deviceId, userId))
    }

    func stateKey(for userId: String, create: Bool) throws -> Data? {
        if let key = try read(account(.stateKey, userId)) { return key }
        guard create else { return nil }
        var key = Data(count: 32)
        let status = key.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 32, $0.baseAddress!) }
        guard status == errSecSuccess else { throw VaultError.keychain(status) }
        try write(key, account(.stateKey, userId))
        return key
    }

    func loadSealedState(for userId: String) throws -> Data? {
        let url = try stateURL(userId)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try Data(contentsOf: url)
    }

    func saveSealedState(_ sealed: Data, for userId: String) throws {
        var url = try stateURL(userId)
        try sealed.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
    }

    func backupKey(for userId: String) throws -> Data? {
        try read(account(.backupKey, userId))
    }

    func setBackupKey(_ key: Data?, for userId: String) throws {
        try write(key, account(.backupKey, userId))
    }

    func wipe(userId: String) throws {
        for item in [Item.deviceId, .stateKey, .backupKey] {
            try write(nil, account(item, userId))
        }
        let url = try stateURL(userId)
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
    }

    func pinnedIdentityKey(of user: String, owner: String) throws -> Data? {
        try read(account(.pin, "\(owner.lowercased()).\(user.lowercased())"))
    }

    func pinIdentityKey(_ key: Data, of user: String, owner: String) throws {
        try write(key, account(.pin, "\(owner.lowercased()).\(user.lowercased())"))
    }

    // MARK: Files

    private func stateURL(_ userId: String) throws -> URL {
        let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                               appropriateFor: nil, create: true)
        let folder = base.appendingPathComponent("DeviceState", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent("\(userId.lowercased()).sealed")
    }

    // MARK: Keychain

    enum VaultError: Error {
        case keychain(OSStatus)
    }

    private func baseQuery(_ account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: account,
        ]
    }

    private func read(_ account: String) throws -> Data? {
        var query = baseQuery(account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        switch status {
        case errSecSuccess: return result as? Data
        case errSecItemNotFound: return nil
        default: throw VaultError.keychain(status)
        }
    }

    private func write(_ value: Data?, _ account: String) throws {
        let query = baseQuery(account)
        let deleteStatus = SecItemDelete(query as CFDictionary)
        guard deleteStatus == errSecSuccess || deleteStatus == errSecItemNotFound else {
            throw VaultError.keychain(deleteStatus)
        }
        guard let value else { return }
        var item = query
        item[kSecValueData as String] = value
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else { throw VaultError.keychain(status) }
    }
}
