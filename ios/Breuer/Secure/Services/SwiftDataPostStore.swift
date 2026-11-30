import Foundation
import SwiftData

// Decrypted posts kept on the device (docs/CLIENT-PROTOCOL.md, section 5): a
// device can decrypt each MLS message only once, so this store is where the
// feed is read from. One store file per signed-in person, in Application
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

@ModelActor
actor SwiftDataPostStore: PostStore {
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
        let schema = Schema([StoredPost.self, DeletedPost.self, GroupCursor.self, StoreFlag.self])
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
}
