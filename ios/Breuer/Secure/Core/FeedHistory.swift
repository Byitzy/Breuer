import Foundation

/// A decrypted feed post as kept on the device. A device can decrypt each
/// MLS message only once, so this local copy (and the encrypted backup) is
/// the only place the post exists in readable form.
struct FeedPost: Hashable, Sendable, Identifiable {
    /// `mls_messages.id`; unique per post.
    let messageId: Int64
    let groupId: String
    /// The MLS sender (authenticated by the group), not anything in the JSON.
    let senderUser: String
    let senderDevice: String
    let payload: PostPayload
    let receivedAt: Date
    /// Restored from the encrypted backup rather than received from the group.
    let fromBackup: Bool

    var id: Int64 { messageId }
    var sentAt: Date { payload.sentAt }
}

/// Opaque `history` inside the encrypted backup (crypto `seal_backup`): the
/// person's decrypted posts, so a new device can show what was posted before
/// it joined. Deleted posts are kept as ids so a merge does not bring them
/// back. One shape for every app (docs/CLIENT-PROTOCOL.md, section 1a):
///
/// ```json
/// {"v":1,
///  "posts":[{"message_id":12,"group_id":"<uuid>","sender_user":"<uuid>",
///            "sender_device":"<uuid>","post":{ ...post JSON... }}],
///  "chats":[{"message_id":14,"group_id":"<uuid>","sender_user":"<uuid>",
///            "sender_device":"<uuid>","message":{ ...chat or chat_title JSON... }}],
///  "terms_keys":{"<terms_entries id>":"<base64 AttachmentKey>"},
///  "deleted":[7, 9]}
/// ```
///
/// Every app keeps what it does not use: top-level keys it does not know,
/// entries it cannot read, and the fields of an entry it does not read are
/// written back unchanged, so a merge here never erases another app's data.
struct FeedHistory: Codable, Hashable, Sendable {
    struct Entry: Codable, Hashable, Sendable {
        var messageId: Int64
        var groupId: String
        var senderUser: String
        var senderDevice: String
        var post: PostPayload
        /// The entry exactly as read from a backup (with any fields this
        /// app does not know); written back as is. Not part of equality.
        var original: JSONValue?

        enum CodingKeys: String, CodingKey {
            case messageId = "message_id"
            case groupId = "group_id"
            case senderUser = "sender_user"
            case senderDevice = "sender_device"
            case post
        }

        init(messageId: Int64, groupId: String, senderUser: String, senderDevice: String, post: PostPayload) {
            self.messageId = messageId
            self.groupId = groupId
            self.senderUser = senderUser
            self.senderDevice = senderDevice
            self.post = post
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            messageId = try c.decode(Int64.self, forKey: .messageId)
            groupId = try c.decode(String.self, forKey: .groupId)
            senderUser = try c.decode(String.self, forKey: .senderUser)
            senderDevice = try c.decodeIfPresent(String.self, forKey: .senderDevice) ?? ""
            post = try c.decode(PostPayload.self, forKey: .post)
        }

        func encode(to encoder: Encoder) throws {
            if let original { return try original.encode(to: encoder) }
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(messageId, forKey: .messageId)
            try c.encode(groupId, forKey: .groupId)
            try c.encode(senderUser, forKey: .senderUser)
            try c.encode(senderDevice, forKey: .senderDevice)
            try c.encode(post, forKey: .post)
        }

        static func == (lhs: Entry, rhs: Entry) -> Bool {
            lhs.messageId == rhs.messageId && lhs.groupId == rhs.groupId && lhs.senderUser == rhs.senderUser
                && lhs.senderDevice == rhs.senderDevice && lhs.post == rhs.post
        }

        func hash(into hasher: inout Hasher) {
            hasher.combine(messageId)
            hasher.combine(groupId)
            hasher.combine(post)
        }
    }

    /// A chat message or chat title.
    struct ChatEntry: Codable, Hashable, Sendable {
        var messageId: Int64
        var groupId: String
        var senderUser: String
        var senderDevice: String
        var content: ChatContent
        /// As for `Entry.original`.
        var original: JSONValue?

        enum CodingKeys: String, CodingKey {
            case messageId = "message_id"
            case groupId = "group_id"
            case senderUser = "sender_user"
            case senderDevice = "sender_device"
            case message
        }

        init(messageId: Int64, groupId: String, senderUser: String, senderDevice: String, content: ChatContent) {
            self.messageId = messageId
            self.groupId = groupId
            self.senderUser = senderUser
            self.senderDevice = senderDevice
            self.content = content
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            messageId = try c.decode(Int64.self, forKey: .messageId)
            groupId = try c.decode(String.self, forKey: .groupId)
            senderUser = try c.decode(String.self, forKey: .senderUser)
            senderDevice = try c.decodeIfPresent(String.self, forKey: .senderDevice) ?? ""
            if let chat = try? c.decode(ChatPayload.self, forKey: .message) {
                content = .message(chat)
            } else {
                content = .title(try c.decode(ChatTitlePayload.self, forKey: .message).title)
            }
        }

        func encode(to encoder: Encoder) throws {
            if let original { return try original.encode(to: encoder) }
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(messageId, forKey: .messageId)
            try c.encode(groupId, forKey: .groupId)
            try c.encode(senderUser, forKey: .senderUser)
            try c.encode(senderDevice, forKey: .senderDevice)
            switch content {
            case .message(let chat): try c.encode(chat, forKey: .message)
            case .title(let title): try c.encode(ChatTitlePayload(title: title), forKey: .message)
            }
        }

        static func == (lhs: ChatEntry, rhs: ChatEntry) -> Bool {
            lhs.messageId == rhs.messageId && lhs.groupId == rhs.groupId && lhs.senderUser == rhs.senderUser
                && lhs.senderDevice == rhs.senderDevice && lhs.content == rhs.content
        }

        func hash(into hasher: inout Hasher) {
            hasher.combine(messageId)
            hasher.combine(groupId)
            hasher.combine(content)
        }
    }

    static let version = 1

    var posts: [Entry]
    var chats: [ChatEntry]
    /// `terms_entries` id to the newest key of that entry.
    var termsKeys: [String: Data]
    var deleted: [Int64]
    /// Kept for other apps: `posts` and `chats` entries this app cannot read,
    /// `terms_keys` values it cannot read, and top-level keys it does not know.
    var otherPosts: [JSONValue] = []
    var otherChats: [JSONValue] = []
    var otherTermsKeys: [String: JSONValue] = [:]
    var otherKeys: [String: JSONValue] = [:]

    init(posts: [Entry] = [], chats: [ChatEntry] = [], termsKeys: [String: Data] = [:], deleted: [Int64] = []) {
        self.posts = posts
        self.chats = chats
        self.termsKeys = termsKeys
        self.deleted = deleted
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case v, posts, chats, deleted
        case termsKeys = "terms_keys"
    }

    private struct AnyKey: CodingKey {
        let stringValue: String
        var intValue: Int? { nil }
        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guard try c.decode(Int.self, forKey: .v) == Self.version else {
            throw DecodingError.dataCorruptedError(forKey: .v, in: c, debugDescription: "unknown history version")
        }
        // Entries this version cannot read are kept as they are, not dropped.
        (posts, otherPosts) = try Self.split(c, .posts, as: Entry.self)
        (chats, otherChats) = try Self.split(c, .chats, as: ChatEntry.self)
        let keys = (try? c.decodeIfPresent([String: JSONValue].self, forKey: .termsKeys)) ?? [:]
        var decodedKeys: [String: Data] = [:]
        for (id, value) in keys {
            if case .string(let text) = value, let key = Data(base64Encoded: text) {
                decodedKeys[id.lowercased()] = key
            } else {
                otherTermsKeys[id] = value
            }
        }
        termsKeys = decodedKeys
        deleted = try c.decodeIfPresent([Int64].self, forKey: .deleted) ?? []
        let all = try decoder.container(keyedBy: AnyKey.self)
        let known = Set(CodingKeys.allCases.map(\.stringValue))
        for key in all.allKeys where !known.contains(key.stringValue) {
            otherKeys[key.stringValue] = try all.decode(JSONValue.self, forKey: key)
        }
    }

    /// Readable entries (each remembering its original JSON) and the rest.
    private static func split<T: HistoryEntry>(_ c: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys,
                                               as type: T.Type) throws -> ([T], [JSONValue]) {
        let raw = try c.decodeIfPresent([JSONValue].self, forKey: key) ?? []
        var readable: [T] = []
        var other: [JSONValue] = []
        for value in raw {
            if var entry = try? value.decode(T.self) {
                entry.original = value
                readable.append(entry)
            } else {
                other.append(value)
            }
        }
        return (readable, other)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: AnyKey.self)
        for (key, value) in otherKeys { try c.encode(value, forKey: AnyKey(stringValue: key)) }
        try c.encode(Self.version, forKey: AnyKey(stringValue: CodingKeys.v.stringValue))
        var postList = c.nestedUnkeyedContainer(forKey: AnyKey(stringValue: CodingKeys.posts.stringValue))
        for entry in posts { try postList.encode(entry) }
        for entry in otherPosts { try postList.encode(entry) }
        var chatList = c.nestedUnkeyedContainer(forKey: AnyKey(stringValue: CodingKeys.chats.stringValue))
        for entry in chats { try chatList.encode(entry) }
        for entry in otherChats { try chatList.encode(entry) }
        var keys = otherTermsKeys
        for (id, key) in termsKeys { keys[id] = .string(key.base64EncodedString()) }
        try c.encode(keys, forKey: AnyKey(stringValue: CodingKeys.termsKeys.stringValue))
        try c.encode(deleted, forKey: AnyKey(stringValue: CodingKeys.deleted.stringValue))
    }

    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }

    /// Empty history for empty data (a backup sealed before any post).
    static func decode(_ data: Data) -> FeedHistory? {
        if data.isEmpty { return FeedHistory() }
        return try? JSONDecoder().decode(FeedHistory.self, from: data)
    }

    init(posts feedPosts: [FeedPost], chats chatMessages: [ChatMessage] = [], termsKeys keys: [TermsKey] = [],
         deleted: Set<Int64>) {
        self.posts = feedPosts
            .filter { !deleted.contains($0.messageId) }
            .sorted { $0.messageId < $1.messageId }
            .map { Entry(messageId: $0.messageId, groupId: $0.groupId, senderUser: $0.senderUser,
                         senderDevice: $0.senderDevice, post: $0.payload) }
        self.chats = chatMessages
            .filter { !deleted.contains($0.messageId) }
            .sorted { $0.messageId < $1.messageId }
            .map { ChatEntry(messageId: $0.messageId, groupId: $0.groupId, senderUser: $0.senderUser,
                             senderDevice: $0.senderDevice, content: $0.content) }
        self.termsKeys = Self.newestKeys(keys)
        self.deleted = deleted.sorted()
    }

    /// The newest key of each entry.
    static func newestKeys(_ keys: [TermsKey]) -> [String: Data] {
        var newest: [String: TermsKey] = [:]
        for key in keys {
            if let known = newest[key.entryId], known.savedAt >= key.savedAt { continue }
            newest[key.entryId] = key
        }
        return newest.mapValues(\.key)
    }

    /// Union of both histories; anything deleted on either side stays deleted.
    /// For a tracker entry in both, this side's key is kept. An entry read
    /// from a backup wins over the same message from the local store, so
    /// fields only other apps know survive; so do the parts this app cannot
    /// read.
    func merged(with other: FeedHistory) -> FeedHistory {
        let gone = Set(deleted).union(other.deleted)
        func union<T: HistoryEntry>(_ mine: [T], _ theirs: [T]) -> [T] {
            var byId: [Int64: T] = [:]
            for entry in mine + theirs where !gone.contains(entry.messageId) {
                if let known = byId[entry.messageId], known.original != nil || entry.original == nil { continue }
                byId[entry.messageId] = entry
            }
            return byId.values.sorted { $0.messageId < $1.messageId }
        }
        func unionOther(_ mine: [JSONValue], _ theirs: [JSONValue]) -> [JSONValue] {
            var result: [JSONValue] = []
            for value in mine + theirs where !result.contains(value) {
                if let id = value.messageId, gone.contains(id) { continue }
                result.append(value)
            }
            return result
        }
        var result = FeedHistory(posts: union(posts, other.posts),
                                 chats: union(chats, other.chats),
                                 termsKeys: termsKeys.merging(other.termsKeys) { mine, _ in mine },
                                 deleted: gone.sorted())
        result.otherPosts = unionOther(otherPosts, other.otherPosts)
        result.otherChats = unionOther(otherChats, other.otherChats)
        result.otherTermsKeys = otherTermsKeys.merging(other.otherTermsKeys) { mine, _ in mine }
            .filter { result.termsKeys[$0.key.lowercased()] == nil }
        result.otherKeys = otherKeys.merging(other.otherKeys) { mine, _ in mine }
        return result
    }

    func chatMessages(receivedAt: Date) -> [ChatMessage] {
        chats.map {
            ChatMessage(messageId: $0.messageId, groupId: $0.groupId.lowercased(),
                        senderUser: $0.senderUser.lowercased(), senderDevice: $0.senderDevice.lowercased(),
                        content: $0.content, receivedAt: receivedAt, fromBackup: true)
        }
    }

    /// Keys restored from the backup (not tied to a sender any more).
    func restoredTermsKeys(savedAt: Date) -> [TermsKey] {
        termsKeys.sorted { $0.key < $1.key }.map {
            TermsKey(entryId: $0.key, key: $0.value, senderUser: nil, groupId: nil, messageId: nil, savedAt: savedAt)
        }
    }

    func feedPosts(receivedAt: Date) -> [FeedPost] {
        posts.map {
            FeedPost(messageId: $0.messageId, groupId: $0.groupId.lowercased(),
                     senderUser: $0.senderUser.lowercased(), senderDevice: $0.senderDevice.lowercased(),
                     payload: $0.post, receivedAt: receivedAt, fromBackup: true)
        }
    }
}

/// A `posts` or `chats` entry of the backup.
protocol HistoryEntry: Decodable {
    var messageId: Int64 { get }
    var original: JSONValue? { get set }
}

extension FeedHistory.Entry: HistoryEntry {}
extension FeedHistory.ChatEntry: HistoryEntry {}

/// Any JSON value, kept as read so it can be written back unchanged.
enum JSONValue: Codable, Hashable, Sendable {
    case null
    case bool(Bool)
    case int(Int64)
    case double(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() {
            self = .null
        } else if let value = try? c.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? c.decode(Int64.self) {
            self = .int(value)
        } else if let value = try? c.decode(Double.self) {
            self = .double(value)
        } else if let value = try? c.decode(String.self) {
            self = .string(value)
        } else if let value = try? c.decode([JSONValue].self) {
            self = .array(value)
        } else {
            self = .object(try c.decode([String: JSONValue].self))
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let value): try c.encode(value)
        case .int(let value): try c.encode(value)
        case .double(let value): try c.encode(value)
        case .string(let value): try c.encode(value)
        case .array(let value): try c.encode(value)
        case .object(let value): try c.encode(value)
        }
    }

    /// Reads this value as `T`.
    func decode<T: Decodable>(_ type: T.Type) throws -> T {
        try JSONDecoder().decode(T.self, from: JSONEncoder().encode(self))
    }

    /// The `message_id` of an entry, if it has one.
    var messageId: Int64? {
        if case .object(let fields) = self, case .int(let id)? = fields["message_id"] { return id }
        return nil
    }
}
