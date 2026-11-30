import Foundation
@testable import Breuer

// In-memory stand-ins for the server, the Keychain vault, the SwiftData
// store and the clock. FakeBackend follows the rules of
// supabase/migrations/20261129000002_encryption.sql that the protocol
// depends on: the epoch compare-and-set, no device-list or backup rollback,
// one-time key packages before the last-resort one, revoked devices.

actor FakeBackend {
    struct KeyPackageRow { let id: Int; let deviceId: String; let data: Data; let lastResort: Bool }
    struct LinkRow { let id: String; let userId: String; let request: Data; var response: Data?; let expiresAt: Date }
    struct WelcomeRow { let record: WelcomeRecord; let recipient: String }

    var devices: [String: DeviceRecord] = [:]
    var lists: [String: SignedListRecord] = [:]
    var backups: [String: BackupRecord] = [:]
    var keyPackages: [KeyPackageRow] = []
    var groups: [String: (familyId: String, epoch: UInt64)] = [:]
    var groupMembers: [String: Set<String>] = [:]
    var messages: [MessageRecord] = []
    var welcomes: [WelcomeRow] = []
    var linkRows: [String: LinkRow] = [:]
    var media: [String: Data] = [:]
    private var nextId = 1

    /// When set, the next `postMessage` fails with `epoch_conflict` once.
    var injectEpochConflict = false

    private func newId() -> Int {
        defer { nextId += 1 }
        return nextId
    }

    // Setup helpers
    func createFamily(_ familyId: String, members: [String]) -> String {
        let groupId = UUID().lowercasedString
        groups[groupId] = (familyId, 0)
        groupMembers[groupId] = Set(members)
        return groupId
    }

    func addMember(_ user: String, to groupId: String) { groupMembers[groupId, default: []].insert(user) }
    func removeMember(_ user: String, from groupId: String) { groupMembers[groupId]?.remove(user) }
    func epoch(of groupId: String) -> UInt64 { groups[groupId]?.epoch ?? 0 }
    func setInjectEpochConflict(_ value: Bool) { injectEpochConflict = value }
    /// What a malicious server could do: replace a person's stored list.
    func replaceList(of user: String, with record: SignedListRecord) { lists[user] = record }
    func messageCount(kind: String) -> Int { messages.filter { $0.kind == kind }.count }
    func keyPackageCount(deviceId: String, lastResort: Bool) -> Int {
        keyPackages.filter { $0.deviceId == deviceId && $0.lastResort == lastResort }.count
    }
    func ciphertexts() -> [Data] { messages.map(\.ciphertext) + Array(media.values) }

    // SecureServer, for `user`
    func registerDevice(user: String, id: String, platform: DevicePlatform, label: String?, key: Data) throws {
        guard devices[id] == nil else { throw FakeError.duplicate }
        devices[id] = DeviceRecord(id: id, userId: user, platform: platform.rawValue, label: label,
                                   signatureKey: key, createdAt: Date(timeIntervalSince1970: Double(newId())),
                                   revokedAt: nil)
    }

    func device(id: String) -> DeviceRecord? { devices[id] }

    func devices(userIds: [String]) -> [DeviceRecord] {
        devices.values.filter { userIds.contains($0.userId) }
    }

    func revokeDevice(user: String, id: String) throws {
        guard let row = devices[id], row.userId == user else { throw FakeError.denied }
        devices[id] = DeviceRecord(id: row.id, userId: row.userId, platform: row.platform, label: row.label,
                                   signatureKey: row.signatureKey, createdAt: row.createdAt, revokedAt: Date())
    }

    func deviceLists(userIds: [String]) -> [SignedListRecord] { userIds.compactMap { lists[$0] } }

    func publishDeviceList(user: String, version: UInt64, signed: Data) throws {
        if let current = lists[user], current.version >= version { throw ServerFailure.versionRollback }
        lists[user] = SignedListRecord(userId: user, version: version, signedList: signed)
    }

    func backup(user: String) -> BackupRecord? { backups[user] }

    func putBackup(user: String, version: UInt64, blob: Data) throws {
        if let current = backups[user], current.version >= version { throw ServerFailure.versionRollback }
        backups[user] = BackupRecord(version: version, blob: blob)
    }

    func keyPackageStock(deviceId: String) -> KeyPackageStock {
        KeyPackageStock(oneTime: keyPackageCount(deviceId: deviceId, lastResort: false),
                        hasLastResort: keyPackageCount(deviceId: deviceId, lastResort: true) > 0)
    }

    func uploadKeyPackages(user: String, deviceId: String, packages: [Data], lastResort: Bool) throws {
        guard let row = devices[deviceId], row.userId == user, !row.isRevoked else { throw FakeError.denied }
        if lastResort {
            guard packages.count == 1, keyPackageCount(deviceId: deviceId, lastResort: true) == 0 else {
                throw FakeError.duplicate
            }
        }
        for package in packages {
            keyPackages.append(KeyPackageRow(id: newId(), deviceId: deviceId, data: package, lastResort: lastResort))
        }
    }

    func claimKeyPackage(user: String, deviceId: String, groupId: String) throws -> Data {
        guard groupMembers[groupId]?.contains(user) == true else { throw FakeError.denied }
        guard let device = devices[deviceId], !device.isRevoked else { throw ServerFailure.deviceRevoked }
        guard groupMembers[groupId]?.contains(device.userId) == true else { throw FakeError.denied }
        if let index = keyPackages.firstIndex(where: { $0.deviceId == deviceId && !$0.lastResort }) {
            return keyPackages.remove(at: index).data
        }
        if let lastResort = keyPackages.first(where: { $0.deviceId == deviceId && $0.lastResort }) {
            return lastResort.data
        }
        throw ServerFailure.noKeyPackage
    }

    func familyGroup(familyId: String) -> GroupRecord? {
        groups.first { $0.value.familyId == familyId }.map { GroupRecord(id: $0.key, epoch: $0.value.epoch) }
    }

    func group(id: String) -> GroupRecord? { groups[id].map { GroupRecord(id: id, epoch: $0.epoch) } }

    func groupMembers(groupId: String) -> [String] { Array(groupMembers[groupId] ?? []) }

    func postMessage(user: String, groupId: String, epoch: UInt64, kind: String, ciphertext: Data,
                     senderDevice: String) throws -> (id: Int64, epoch: UInt64) {
        guard var group = groups[groupId], groupMembers[groupId]?.contains(user) == true else { throw FakeError.denied }
        guard let device = devices[senderDevice], device.userId == user, !device.isRevoked else { throw FakeError.denied }
        if injectEpochConflict {
            injectEpochConflict = false
            throw ServerFailure.epochConflict
        }
        guard epoch == group.epoch else { throw ServerFailure.epochConflict }
        if kind == "commit" {
            group.epoch += 1
            groups[groupId] = group
        }
        let id = Int64(newId())
        messages.append(MessageRecord(id: id, groupId: groupId, epoch: epoch, kind: kind, senderUser: user,
                                      senderDevice: senderDevice, ciphertext: ciphertext, createdAt: Date()))
        return (id, group.epoch)
    }

    func messages(groupId: String, afterId: Int64, minEpoch: UInt64?, limit: Int) -> [MessageRecord] {
        Array(messages
            .filter { row in row.groupId == groupId && row.id > afterId && (minEpoch.map { row.epoch >= $0 } ?? true) }
            .sorted { $0.id < $1.id }
            .prefix(limit))
    }

    func existingMessageIds(groupId: String, among ids: [Int64]) -> Set<Int64> {
        Set(messages.filter { $0.groupId == groupId && ids.contains($0.id) }.map(\.id))
    }

    func deleteMessage(user: String, id: Int64) throws {
        guard let row = messages.first(where: { $0.id == id }), row.kind == "application",
              row.senderUser == user else { throw FakeError.denied }
        messages.removeAll { $0.id == id }
    }

    func welcomes(deviceId: String) -> [WelcomeRecord] {
        welcomes.filter { $0.recipient == deviceId }.map(\.record)
    }

    func sendWelcome(user: String, recipientDevice: String, groupId: String, welcome: Data) throws {
        guard groupMembers[groupId]?.contains(user) == true,
              let device = devices[recipientDevice], !device.isRevoked,
              groupMembers[groupId]?.contains(device.userId) == true else { throw FakeError.denied }
        welcomes.append(WelcomeRow(record: WelcomeRecord(id: UUID().lowercasedString, groupId: groupId, welcome: welcome),
                                   recipient: recipientDevice))
    }

    func deleteWelcome(id: String) { welcomes.removeAll { $0.record.id == id } }

    func createLinkRequest(user: String, request: Data) -> String {
        let id = UUID().lowercasedString
        linkRows[id] = LinkRow(id: id, userId: user, request: request, response: nil,
                               expiresAt: Date().addingTimeInterval(600))
        return id
    }

    func linkRequests(user: String) -> [LinkRequestRecord] {
        linkRows.values.filter { $0.userId == user }.map {
            LinkRequestRecord(id: $0.id, request: $0.request, response: $0.response, expiresAt: $0.expiresAt)
        }
    }

    func respond(user: String, id: String, response: Data) throws {
        guard var row = linkRows[id], row.userId == user else { throw FakeError.denied }
        row.response = response
        linkRows[id] = row
    }

    func deleteLinkRequest(id: String) { linkRows[id] = nil }

    func upload(path: String, data: Data) throws {
        guard media[path] == nil else { throw FakeError.duplicate }
        media[path] = data
    }

    func download(path: String) throws -> Data {
        guard let data = media[path] else { throw FakeError.missing }
        return data
    }

    func remove(paths: [String]) { for path in paths { media[path] = nil } }
}

enum FakeError: Error { case duplicate, denied, missing }

/// The server as seen by one signed-in person.
struct FakeServer: SecureServer {
    let backend: FakeBackend
    let user: String

    func registerDevice(id: String, platform: DevicePlatform, label: String?, signatureKey: Data) async throws {
        try await backend.registerDevice(user: user, id: id, platform: platform, label: label, key: signatureKey)
    }
    func device(id: String) async throws -> DeviceRecord? { await backend.device(id: id) }
    func devices(userIds: [String]) async throws -> [DeviceRecord] { await backend.devices(userIds: userIds) }
    func revokeDevice(id: String) async throws { try await backend.revokeDevice(user: user, id: id) }
    func deviceLists(userIds: [String]) async throws -> [SignedListRecord] { await backend.deviceLists(userIds: userIds) }
    func publishDeviceList(version: UInt64, signed: Data) async throws {
        try await backend.publishDeviceList(user: user, version: version, signed: signed)
    }
    func backup() async throws -> BackupRecord? { await backend.backup(user: user) }
    func putBackup(version: UInt64, blob: Data) async throws {
        try await backend.putBackup(user: user, version: version, blob: blob)
    }
    func keyPackageStock(deviceId: String) async throws -> KeyPackageStock {
        await backend.keyPackageStock(deviceId: deviceId)
    }
    func uploadKeyPackages(deviceId: String, packages: [Data], lastResort: Bool) async throws {
        try await backend.uploadKeyPackages(user: user, deviceId: deviceId, packages: packages, lastResort: lastResort)
    }
    func claimKeyPackage(deviceId: String, groupId: String) async throws -> Data {
        try await backend.claimKeyPackage(user: user, deviceId: deviceId, groupId: groupId)
    }
    func familyGroup(familyId: String) async throws -> GroupRecord? { await backend.familyGroup(familyId: familyId) }
    func group(id: String) async throws -> GroupRecord? { await backend.group(id: id) }
    func groupMembers(groupId: String) async throws -> [String] { await backend.groupMembers(groupId: groupId) }
    func postMessage(groupId: String, epoch: UInt64, kind: String, ciphertext: Data,
                     senderDevice: String) async throws -> (id: Int64, epoch: UInt64) {
        try await backend.postMessage(user: user, groupId: groupId, epoch: epoch, kind: kind,
                                      ciphertext: ciphertext, senderDevice: senderDevice)
    }
    func messages(groupId: String, afterId: Int64, minEpoch: UInt64?, limit: Int) async throws -> [MessageRecord] {
        await backend.messages(groupId: groupId, afterId: afterId, minEpoch: minEpoch, limit: limit)
    }
    func existingMessageIds(groupId: String, among ids: [Int64]) async throws -> Set<Int64> {
        await backend.existingMessageIds(groupId: groupId, among: ids)
    }
    func deleteMessage(id: Int64) async throws { try await backend.deleteMessage(user: user, id: id) }
    func welcomes(deviceId: String) async throws -> [WelcomeRecord] { await backend.welcomes(deviceId: deviceId) }
    func sendWelcome(recipientDevice: String, groupId: String, welcome: Data) async throws {
        try await backend.sendWelcome(user: user, recipientDevice: recipientDevice, groupId: groupId, welcome: welcome)
    }
    func deleteWelcome(id: String) async throws { await backend.deleteWelcome(id: id) }
    func createLinkRequest(request: Data) async throws -> String {
        await backend.createLinkRequest(user: user, request: request)
    }
    func linkRequests() async throws -> [LinkRequestRecord] { await backend.linkRequests(user: user) }
    func linkRequest(id: String) async throws -> LinkRequestRecord? {
        await backend.linkRequests(user: user).first { $0.id == id }
    }
    func respondToLinkRequest(id: String, response: Data) async throws {
        try await backend.respond(user: user, id: id, response: response)
    }
    func deleteLinkRequest(id: String) async throws { await backend.deleteLinkRequest(id: id) }
    func uploadMedia(path: String, data: Data) async throws { try await backend.upload(path: path, data: data) }
    func downloadMedia(path: String) async throws -> Data { try await backend.download(path: path) }
    func removeMedia(paths: [String]) async throws { await backend.remove(paths: paths) }
}

/// One phone's Keychain and container.
final class FakeVault: DeviceVault, @unchecked Sendable {
    private let lock = NSLock()
    private var deviceIds: [String: String] = [:]
    private var stateKeys: [String: Data] = [:]
    private var sealed: [String: Data] = [:]
    private var backupKeys: [String: Data] = [:]
    private var pins: [String: Data] = [:]

    func deviceId(for userId: String) throws -> String? { lock.withLock { deviceIds[userId] } }
    func setDeviceId(_ deviceId: String?, for userId: String) throws { lock.withLock { deviceIds[userId] = deviceId } }
    func stateKey(for userId: String, create: Bool) throws -> Data? {
        lock.withLock {
            if let key = stateKeys[userId] { return key }
            guard create else { return nil }
            let key = Data((0..<32).map { _ in UInt8.random(in: 0...255) })
            stateKeys[userId] = key
            return key
        }
    }
    func loadSealedState(for userId: String) throws -> Data? { lock.withLock { sealed[userId] } }
    func saveSealedState(_ data: Data, for userId: String) throws { lock.withLock { sealed[userId] = data } }
    func backupKey(for userId: String) throws -> Data? { lock.withLock { backupKeys[userId] } }
    func setBackupKey(_ key: Data?, for userId: String) throws { lock.withLock { backupKeys[userId] = key } }
    func pinnedIdentityKey(of user: String, owner: String) throws -> Data? { lock.withLock { pins[owner + "/" + user] } }
    func pinIdentityKey(_ key: Data, of user: String, owner: String) throws {
        lock.withLock { pins[owner + "/" + user] = key }
    }
    func wipe(userId: String) throws {
        lock.withLock {
            deviceIds[userId] = nil
            stateKeys[userId] = nil
            sealed[userId] = nil
            backupKeys[userId] = nil
        }
    }
}

actor MemoryPostStore: PostStore {
    private var posts: [Int64: FeedPost] = [:]
    private var deleted: Set<Int64> = []
    private var cursors: [String: Int64] = [:]
    private var dirty = false

    func save(_ new: [FeedPost]) async throws {
        for post in new where !deleted.contains(post.messageId) { posts[post.messageId] = post }
    }
    func markDeleted(messageIds: [Int64]) async throws {
        for id in messageIds {
            deleted.insert(id)
            posts[id] = nil
        }
    }
    func deletedIds() async throws -> Set<Int64> { deleted }
    func posts(groupId: String, before: (sentAt: Date, messageId: Int64)?, limit: Int) async throws -> [FeedPost] {
        let sorted = posts.values
            .filter { $0.groupId == groupId }
            .sorted { ($0.sentAt, $0.messageId) > ($1.sentAt, $1.messageId) }
        let page = sorted.filter { post in
            guard let before else { return true }
            return (post.sentAt, post.messageId) < (before.sentAt, before.messageId)
        }
        return Array(page.prefix(limit))
    }
    func allPosts() async throws -> [FeedPost] { Array(posts.values) }
    func post(messageId: Int64) async throws -> FeedPost? { posts[messageId] }
    func cursor(groupId: String) async throws -> Int64 { cursors[groupId] ?? 0 }
    func setCursor(_ id: Int64, groupId: String) async throws { cursors[groupId] = id }
    func isBackupDirty() async throws -> Bool { dirty }
    func setBackupDirty(_ value: Bool) async throws { dirty = value }
}

struct ImmediateClock: SecureClock {
    func now() -> Date { Date() }
    func sleep(seconds: TimeInterval) async throws {}
    func randomJitter() -> TimeInterval { 0 }
}

/// A phone signed in as `user`, built on the real crypto core.
struct TestPhone {
    let core: SecureCore
    let vault: FakeVault
    let store: MemoryPostStore
    let user: String

    init(user: String, backend: FakeBackend, vault: FakeVault = FakeVault(), store: MemoryPostStore = MemoryPostStore()) {
        self.user = user
        self.vault = vault
        self.store = store
        core = SecureCore(userId: user, deviceLabel: "Test phone", server: FakeServer(backend: backend, user: user),
                          toolkit: BreuerCryptoToolkit(), vault: vault, store: store, clock: ImmediateClock())
    }

    /// Same phone, as after the app was relaunched.
    func relaunched(backend: FakeBackend) -> TestPhone {
        TestPhone(user: user, backend: backend, vault: vault, store: store)
    }
}
