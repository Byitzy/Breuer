import Foundation
import SwiftData

// Decrypted posts and chat messages, and the keys of tracker entries, kept on
// the device (docs/CLIENT-PROTOCOL.md, sections 5, 7 and 9): a device can
// decrypt each MLS message only once, so this store is where the feeds and
// chats are read from. One store file per signed-in person, in Application
// Support, complete-until-first-unlock protection, excluded from iCloud
// backups (the encrypted Breuer backup covers it).

@Model
final class StoredPost {
    @Attribute(.unique) var messageId: Int64
    var groupId: String
    var senderUser: String
    var senderDevice: String
    /// The post JSON as received (`PostPayload`).
    var payloadJSON: Data
    var sentAt: Date
    var receivedAt: Date
    var fromBackup: Bool

    init(messageId: Int64, groupId: String, senderUser: String, senderDevice: String, payloadJSON: Data,
         sentAt: Date, receivedAt: Date, fromBackup: Bool) {
        self.messageId = messageId
        self.groupId = groupId
        self.senderUser = senderUser
        self.senderDevice = senderDevice
        self.payloadJSON = payloadJSON
        self.sentAt = sentAt
        self.receivedAt = receivedAt
        self.fromBackup = fromBackup
    }
}

@Model
final class DeletedPost {
    @Attribute(.unique) var messageId: Int64
    init(messageId: Int64) { self.messageId = messageId }
}

@Model
final class GroupCursor {
    @Attribute(.unique) var groupId: String
    var lastMessageId: Int64
    init(groupId: String, lastMessageId: Int64) {
        self.groupId = groupId
        self.lastMessageId = lastMessageId
    }
}

@Model
final class StoreFlag {
    @Attribute(.unique) var name: String
    var value: Bool
    init(name: String, value: Bool) {
        self.name = name
        self.value = value
    }
}

/// A chat message or chat title (`isTitle`).
@Model
final class StoredChatMessage {
    @Attribute(.unique) var messageId: Int64
    var groupId: String
    var senderUser: String
    var senderDevice: String
    var isTitle: Bool
    /// The `chat` payload id (for replies); empty for titles.
    var payloadId: String
    /// The message JSON as received (`ChatPayload` or `ChatTitlePayload`).
    var payloadJSON: Data
    var receivedAt: Date
    var fromBackup: Bool

    init(messageId: Int64, groupId: String, senderUser: String, senderDevice: String, isTitle: Bool,
         payloadId: String, payloadJSON: Data, receivedAt: Date, fromBackup: Bool) {
        self.messageId = messageId
        self.groupId = groupId
        self.senderUser = senderUser
        self.senderDevice = senderDevice
        self.isTitle = isTitle
        self.payloadId = payloadId
        self.payloadJSON = payloadJSON
        self.receivedAt = receivedAt
        self.fromBackup = fromBackup
    }
}

/// How far each chat has been read on this phone.
@Model
final class ChatReadMark {
    @Attribute(.unique) var groupId: String
    var lastReadId: Int64
    init(groupId: String, lastReadId: Int64) {
        self.groupId = groupId
        self.lastReadId = lastReadId
    }
}

@Model
final class StoredTermsKey {
    var entryId: String
    var key: Data
    var senderUser: String?
    var groupId: String?
    var messageId: Int64?
    var savedAt: Date

    init(_ key: TermsKey) {
        entryId = key.entryId
        self.key = key.key
        senderUser = key.senderUser
        groupId = key.groupId
        messageId = key.messageId
        savedAt = key.savedAt
    }

    var value: TermsKey {
        TermsKey(entryId: entryId, key: key, senderUser: senderUser, groupId: groupId, messageId: messageId,
                 savedAt: savedAt)
    }
}

/// The devices of an audience group that have the author's tracker keys.
@Model
final class KeyedDevices {
    @Attribute(.unique) var groupId: String
    var deviceIds: [String]
    /// The last time every key was sent, and to which devices.
    var resendAt: Date?
    var resendDeviceIds: [String] = []
    init(groupId: String, deviceIds: [String]) {
        self.groupId = groupId
        self.deviceIds = deviceIds
    }
}

@ModelActor
actor SwiftDataPostStore: SecureStore {
    private static let backupDirtyFlag = "backupDirty"

    /// The store for `userId`, creating its file if needed.
    static func open(userId: String) throws -> SwiftDataPostStore {
        let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                               appropriateFor: nil, create: true)
        var folder = base.appendingPathComponent("Feed", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)
        let schema = Schema([StoredPost.self, DeletedPost.self, GroupCursor.self, StoreFlag.self,
                             StoredChatMessage.self, ChatReadMark.self, StoredTermsKey.self, KeyedDevices.self])
        let configuration = ModelConfiguration(schema: schema,
                                               url: folder.appendingPathComponent("\(userId.lowercased()).store"),
                                               cloudKitDatabase: .none)
        let container = try ModelContainer(for: schema, configurations: [configuration])
        return SwiftDataPostStore(modelContainer: container)
    }

    private func feedPost(_ stored: StoredPost) -> FeedPost? {
        guard let payload = PostPayload.decode(stored.payloadJSON) else { return nil }
        return FeedPost(messageId: stored.messageId, groupId: stored.groupId, senderUser: stored.senderUser,
                        senderDevice: stored.senderDevice, payload: payload, receivedAt: stored.receivedAt,
                        fromBackup: stored.fromBackup)
    }

    func save(_ posts: [FeedPost]) async throws {
        let deleted = try loadDeletedIds()
        for post in posts where !deleted.contains(post.messageId) {
            let id = post.messageId
            let existing = try modelContext.fetch(FetchDescriptor<StoredPost>(predicate: #Predicate { $0.messageId == id }))
            guard existing.isEmpty else { continue }
            modelContext.insert(StoredPost(messageId: post.messageId, groupId: post.groupId,
                                           senderUser: post.senderUser, senderDevice: post.senderDevice,
                                           payloadJSON: try post.payload.encoded(), sentAt: post.sentAt,
                                           receivedAt: post.receivedAt, fromBackup: post.fromBackup))
        }
        try modelContext.save()
    }

    func markDeleted(messageIds: [Int64]) async throws {
        let known = try loadDeletedIds()
        for id in Set(messageIds) {
            let rows = try modelContext.fetch(FetchDescriptor<StoredPost>(predicate: #Predicate { $0.messageId == id }))
            rows.forEach { modelContext.delete($0) }
            let chats = try modelContext.fetch(FetchDescriptor<StoredChatMessage>(
                predicate: #Predicate { $0.messageId == id }))
            chats.forEach { modelContext.delete($0) }
            if !known.contains(id) { modelContext.insert(DeletedPost(messageId: id)) }
        }
        try modelContext.save()
    }

    private func loadDeletedIds() throws -> Set<Int64> {
        Set(try modelContext.fetch(FetchDescriptor<DeletedPost>()).map(\.messageId))
    }

    func deletedIds() async throws -> Set<Int64> {
        try loadDeletedIds()
    }

    func posts(groupId: String, before: (sentAt: Date, messageId: Int64)?, limit: Int) async throws -> [FeedPost] {
        var descriptor: FetchDescriptor<StoredPost>
        if let before {
            let date = before.sentAt
            let id = before.messageId
            descriptor = FetchDescriptor(predicate: #Predicate {
                $0.groupId == groupId && ($0.sentAt < date || ($0.sentAt == date && $0.messageId < id))
            })
        } else {
            descriptor = FetchDescriptor(predicate: #Predicate { $0.groupId == groupId })
        }
        descriptor.sortBy = [SortDescriptor(\.sentAt, order: .reverse), SortDescriptor(\.messageId, order: .reverse)]
        descriptor.fetchLimit = limit
        return try modelContext.fetch(descriptor).compactMap(feedPost)
    }

    func allPosts() async throws -> [FeedPost] {
        try modelContext.fetch(FetchDescriptor<StoredPost>()).compactMap(feedPost)
    }

    func post(messageId: Int64) async throws -> FeedPost? {
        let id = messageId
        return try modelContext.fetch(FetchDescriptor<StoredPost>(predicate: #Predicate { $0.messageId == id }))
            .first
            .flatMap(feedPost)
    }

    func cursor(groupId: String) async throws -> Int64 {
        try modelContext.fetch(FetchDescriptor<GroupCursor>(predicate: #Predicate { $0.groupId == groupId }))
            .first?.lastMessageId ?? 0
    }

    func setCursor(_ id: Int64, groupId: String) async throws {
        if let row = try modelContext.fetch(FetchDescriptor<GroupCursor>(predicate: #Predicate { $0.groupId == groupId })).first {
            row.lastMessageId = id
        } else {
            modelContext.insert(GroupCursor(groupId: groupId, lastMessageId: id))
        }
        try modelContext.save()
    }

    func isBackupDirty() async throws -> Bool {
        let name = Self.backupDirtyFlag
        return try modelContext.fetch(FetchDescriptor<StoreFlag>(predicate: #Predicate { $0.name == name }))
            .first?.value ?? false
    }

    func setBackupDirty(_ dirty: Bool) async throws {
        let name = Self.backupDirtyFlag
        if let row = try modelContext.fetch(FetchDescriptor<StoreFlag>(predicate: #Predicate { $0.name == name })).first {
            row.value = dirty
        } else {
            modelContext.insert(StoreFlag(name: name, value: dirty))
        }
        try modelContext.save()
    }

    // MARK: - Chats

    private func chatMessage(_ stored: StoredChatMessage) -> ChatMessage? {
        let content: ChatContent
        if stored.isTitle {
            guard let title = try? JSONDecoder().decode(ChatTitlePayload.self, from: stored.payloadJSON) else { return nil }
            content = .title(title.title)
        } else {
            guard let payload = try? JSONDecoder().decode(ChatPayload.self, from: stored.payloadJSON) else { return nil }
            content = .message(payload)
        }
        return ChatMessage(messageId: stored.messageId, groupId: stored.groupId, senderUser: stored.senderUser,
                           senderDevice: stored.senderDevice, content: content, receivedAt: stored.receivedAt,
                           fromBackup: stored.fromBackup)
    }

    func saveChatMessages(_ messages: [ChatMessage]) async throws {
        let deleted = try loadDeletedIds()
        for message in messages where !deleted.contains(message.messageId) {
            let id = message.messageId
            let existing = try modelContext.fetch(FetchDescriptor<StoredChatMessage>(
                predicate: #Predicate { $0.messageId == id }))
            guard existing.isEmpty else { continue }
            let json: Data
            switch message.content {
            case .message(let payload): json = try payload.encoded()
            case .title(let title): json = try ChatTitlePayload(title: title).encoded()
            }
            modelContext.insert(StoredChatMessage(
                messageId: id, groupId: message.groupId, senderUser: message.senderUser,
                senderDevice: message.senderDevice, isTitle: message.title != nil,
                payloadId: message.payload?.id ?? "", payloadJSON: json, receivedAt: message.receivedAt,
                fromBackup: message.fromBackup))
        }
        try modelContext.save()
    }

    func chatMessages(groupId: String, beforeId: Int64?, limit: Int) async throws -> [ChatMessage] {
        var descriptor: FetchDescriptor<StoredChatMessage>
        if let beforeId {
            descriptor = FetchDescriptor(predicate: #Predicate {
                $0.groupId == groupId && !$0.isTitle && $0.messageId < beforeId
            })
        } else {
            descriptor = FetchDescriptor(predicate: #Predicate { $0.groupId == groupId && !$0.isTitle })
        }
        descriptor.sortBy = [SortDescriptor(\.messageId, order: .reverse)]
        descriptor.fetchLimit = limit
        return try modelContext.fetch(descriptor).compactMap(chatMessage)
    }

    func chatMessage(messageId: Int64) async throws -> ChatMessage? {
        let id = messageId
        return try modelContext.fetch(FetchDescriptor<StoredChatMessage>(predicate: #Predicate { $0.messageId == id }))
            .first
            .flatMap(chatMessage)
    }

    func chatMessage(groupId: String, payloadId: String) async throws -> ChatMessage? {
        let wanted = payloadId.lowercased()
        var descriptor = FetchDescriptor<StoredChatMessage>(predicate: #Predicate {
            $0.groupId == groupId && $0.payloadId == wanted
        })
        descriptor.fetchLimit = 1
        return try modelContext.fetch(descriptor).first.flatMap(chatMessage)
    }

    func allChatMessages() async throws -> [ChatMessage] {
        try modelContext.fetch(FetchDescriptor<StoredChatMessage>()).compactMap(chatMessage)
    }

    func chatTitle(groupId: String) async throws -> ChatMessage? {
        var descriptor = FetchDescriptor<StoredChatMessage>(predicate: #Predicate {
            $0.groupId == groupId && $0.isTitle
        })
        descriptor.sortBy = [SortDescriptor(\.messageId, order: .reverse)]
        descriptor.fetchLimit = 1
        return try modelContext.fetch(descriptor).first.flatMap(chatMessage)
    }

    func unreadCount(groupId: String, afterId: Int64, excludingUser: String) async throws -> Int {
        try modelContext.fetchCount(FetchDescriptor<StoredChatMessage>(predicate: #Predicate {
            $0.groupId == groupId && !$0.isTitle && $0.messageId > afterId && $0.senderUser != excludingUser
        }))
    }

    func lastReadId(groupId: String) async throws -> Int64 {
        try modelContext.fetch(FetchDescriptor<ChatReadMark>(predicate: #Predicate { $0.groupId == groupId }))
            .first?.lastReadId ?? 0
    }

    func setLastReadId(_ id: Int64, groupId: String) async throws {
        if let row = try modelContext.fetch(FetchDescriptor<ChatReadMark>(predicate: #Predicate { $0.groupId == groupId })).first {
            row.lastReadId = max(row.lastReadId, id)
        } else {
            modelContext.insert(ChatReadMark(groupId: groupId, lastReadId: id))
        }
        try modelContext.save()
    }

    // MARK: - Tracker keys

    func saveTermsKeys(_ keys: [TermsKey]) async throws {
        for key in keys {
            let entryId = key.entryId
            let rows = try modelContext.fetch(FetchDescriptor<StoredTermsKey>(predicate: #Predicate { $0.entryId == entryId }))
            if let row = rows.first(where: { $0.key == key.key }) {
                let updated = row.value.updated(with: key)
                row.senderUser = updated.senderUser
                row.groupId = updated.groupId
                row.messageId = updated.messageId
            } else {
                modelContext.insert(StoredTermsKey(key))
            }
        }
        try modelContext.save()
    }

    func termsKeys(entryId: String) async throws -> [TermsKey] {
        var descriptor = FetchDescriptor<StoredTermsKey>(predicate: #Predicate { $0.entryId == entryId })
        descriptor.sortBy = [SortDescriptor(\.savedAt, order: .reverse)]
        return try modelContext.fetch(descriptor).map(\.value)
    }

    func allTermsKeys() async throws -> [TermsKey] {
        try modelContext.fetch(FetchDescriptor<StoredTermsKey>()).map(\.value)
    }

    func deleteTermsKeys(entryId: String) async throws {
        try modelContext.fetch(FetchDescriptor<StoredTermsKey>(predicate: #Predicate { $0.entryId == entryId }))
            .forEach { modelContext.delete($0) }
        try modelContext.save()
    }

    func keyedDevices(groupId: String) async throws -> Set<String> {
        Set(try modelContext.fetch(FetchDescriptor<KeyedDevices>(predicate: #Predicate { $0.groupId == groupId }))
            .first?.deviceIds ?? [])
    }

    func keyResend(groupId: String) async throws -> KeyResend? {
        guard let row = try modelContext.fetch(FetchDescriptor<KeyedDevices>(predicate: #Predicate { $0.groupId == groupId })).first,
              let at = row.resendAt else { return nil }
        return KeyResend(at: at, devices: Set(row.resendDeviceIds))
    }

    func setKeyResend(_ resend: KeyResend, groupId: String) async throws {
        let row: KeyedDevices
        if let existing = try modelContext.fetch(FetchDescriptor<KeyedDevices>(predicate: #Predicate { $0.groupId == groupId })).first {
            row = existing
        } else {
            row = KeyedDevices(groupId: groupId, deviceIds: [])
            modelContext.insert(row)
        }
        row.resendAt = resend.at
        row.resendDeviceIds = resend.devices.sorted()
        try modelContext.save()
    }

    func setKeyedDevices(_ devices: Set<String>, groupId: String) async throws {
        if let row = try modelContext.fetch(FetchDescriptor<KeyedDevices>(predicate: #Predicate { $0.groupId == groupId })).first {
            row.deviceIds = devices.sorted()
        } else {
            modelContext.insert(KeyedDevices(groupId: groupId, deviceIds: devices.sorted()))
        }
        try modelContext.save()
    }
}
