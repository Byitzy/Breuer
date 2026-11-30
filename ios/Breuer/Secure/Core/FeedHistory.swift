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
/// back. Written in the same shape as the Android app; the web app's flat
/// entries are read too.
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
/// `terms_keys` is section 9 of docs/CLIENT-PROTOCOL.md. `chats` (the
/// person's decrypted chat messages, phones only) is this app's addition:
/// section 7 does not say how chat history is backed up yet.
struct FeedHistory: Codable, Hashable, Sendable {
    struct Entry: Codable, Hashable, Sendable {
        var messageId: Int64
        var groupId: String
        var senderUser: String
        var senderDevice: String
        var post: PostPayload

        enum CodingKeys: String, CodingKey {
            case messageId = "message_id"
            case groupId = "group_id"
            case senderUser = "sender_user"
            case senderDevice = "sender_device"
            case post
        }

        /// The web app's entries: `{groupId, messageId, id, author,
        /// authorDevice, body, attachments, sentAt}`.
        private enum WebKeys: String, CodingKey {
            case groupId, messageId, id, author, authorDevice, body, attachments, sentAt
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
            if c.contains(.post) {
                messageId = try c.decode(Int64.self, forKey: .messageId)
                groupId = try c.decode(String.self, forKey: .groupId)
                senderUser = try c.decode(String.self, forKey: .senderUser)
                senderDevice = try c.decode(String.self, forKey: .senderDevice)
                post = try c.decode(PostPayload.self, forKey: .post)
                return
            }
            let w = try decoder.container(keyedBy: WebKeys.self)
            messageId = try w.decode(Int64.self, forKey: .messageId)
            groupId = try w.decode(String.self, forKey: .groupId)
            senderUser = try w.decode(String.self, forKey: .author)
            senderDevice = try w.decodeIfPresent(String.self, forKey: .authorDevice) ?? ""
            let sent = try w.decode(String.self, forKey: .sentAt)
            guard let sentAt = ISODate.parse(sent) else {
                throw DecodingError.dataCorruptedError(forKey: .sentAt, in: w, debugDescription: "bad sentAt")
            }
            post = PostPayload(id: try w.decode(String.self, forKey: .id),
                               body: try w.decodeIfPresent(String.self, forKey: .body) ?? "",
                               attachments: try w.decodeIfPresent([PostPayload.Attachment].self, forKey: .attachments) ?? [],
                               sentAt: sentAt)
        }

        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(messageId, forKey: .messageId)
            try c.encode(groupId, forKey: .groupId)
            try c.encode(senderUser, forKey: .senderUser)
            try c.encode(senderDevice, forKey: .senderDevice)
            try c.encode(post, forKey: .post)
        }
    }

    /// A chat message or chat title.
    struct ChatEntry: Codable, Hashable, Sendable {
        var messageId: Int64
        var groupId: String
        var senderUser: String
        var senderDevice: String
        var content: ChatContent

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
    }

    static let version = 1

    var posts: [Entry]
    var chats: [ChatEntry]
    /// `terms_entries` id to the newest key of that entry.
    var termsKeys: [String: Data]
    var deleted: [Int64]

    init(posts: [Entry] = [], chats: [ChatEntry] = [], termsKeys: [String: Data] = [:], deleted: [Int64] = []) {
        self.posts = posts
        self.chats = chats
        self.termsKeys = termsKeys
        self.deleted = deleted
    }

    enum CodingKeys: String, CodingKey {
        case v, posts, chats, deleted
        case termsKeys = "terms_keys"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guard try c.decode(Int.self, forKey: .v) == Self.version else {
            throw DecodingError.dataCorruptedError(forKey: .v, in: c, debugDescription: "unknown history version")
        }
        // Skip entries this version cannot read instead of failing the whole backup.
        posts = (try c.decodeIfPresent([Lossy<Entry>].self, forKey: .posts) ?? []).compactMap(\.value)
        chats = ((try? c.decodeIfPresent([Lossy<ChatEntry>].self, forKey: .chats)) ?? []).compactMap(\.value)
        let keys = (try? c.decodeIfPresent([String: String].self, forKey: .termsKeys)) ?? [:]
        var decodedKeys: [String: Data] = [:]
        for (id, text) in keys {
            if let key = Data(base64Encoded: text) { decodedKeys[id.lowercased()] = key }
        }
        termsKeys = decodedKeys
        deleted = try c.decodeIfPresent([Int64].self, forKey: .deleted) ?? []
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(Self.version, forKey: .v)
        try c.encode(posts, forKey: .posts)
        try c.encode(chats, forKey: .chats)
        try c.encode(termsKeys.mapValues { $0.base64EncodedString() }, forKey: .termsKeys)
        try c.encode(deleted, forKey: .deleted)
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
    /// For a tracker entry in both, this side's key is kept.
    func merged(with other: FeedHistory) -> FeedHistory {
        let gone = Set(deleted).union(other.deleted)
        var byId: [Int64: Entry] = [:]
        for entry in posts + other.posts where !gone.contains(entry.messageId) {
            byId[entry.messageId] = byId[entry.messageId] ?? entry
        }
        var chatsById: [Int64: ChatEntry] = [:]
        for entry in chats + other.chats where !gone.contains(entry.messageId) {
            chatsById[entry.messageId] = chatsById[entry.messageId] ?? entry
        }
        return FeedHistory(posts: byId.values.sorted { $0.messageId < $1.messageId },
                           chats: chatsById.values.sorted { $0.messageId < $1.messageId },
                           termsKeys: termsKeys.merging(other.termsKeys) { mine, _ in mine },
                           deleted: gone.sorted())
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

/// Decodes an element if it can, else nil.
struct Lossy<T: Decodable>: Decodable {
    let value: T?
    init(from decoder: Decoder) throws {
        value = try? T(from: decoder)
    }
}
