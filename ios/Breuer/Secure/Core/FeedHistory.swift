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
///  "deleted":[7, 9]}
/// ```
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

    static let version = 1

    var posts: [Entry]
    var deleted: [Int64]

    init(posts: [Entry] = [], deleted: [Int64] = []) {
        self.posts = posts
        self.deleted = deleted
    }

    enum CodingKeys: String, CodingKey { case v, posts, deleted }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guard try c.decode(Int.self, forKey: .v) == Self.version else {
            throw DecodingError.dataCorruptedError(forKey: .v, in: c, debugDescription: "unknown history version")
        }
        // Skip entries this version cannot read instead of failing the whole backup.
        posts = (try c.decodeIfPresent([Lossy<Entry>].self, forKey: .posts) ?? []).compactMap(\.value)
        deleted = try c.decodeIfPresent([Int64].self, forKey: .deleted) ?? []
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(Self.version, forKey: .v)
        try c.encode(posts, forKey: .posts)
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

    init(posts feedPosts: [FeedPost], deleted: Set<Int64>) {
        self.posts = feedPosts
            .filter { !deleted.contains($0.messageId) }
            .sorted { $0.messageId < $1.messageId }
            .map { Entry(messageId: $0.messageId, groupId: $0.groupId, senderUser: $0.senderUser,
                         senderDevice: $0.senderDevice, post: $0.payload) }
        self.deleted = deleted.sorted()
    }

    /// Union of both histories; anything deleted on either side stays deleted.
    func merged(with other: FeedHistory) -> FeedHistory {
        let gone = Set(deleted).union(other.deleted)
        var byId: [Int64: Entry] = [:]
        for entry in posts + other.posts where !gone.contains(entry.messageId) {
            byId[entry.messageId] = byId[entry.messageId] ?? entry
        }
        return FeedHistory(posts: byId.values.sorted { $0.messageId < $1.messageId }, deleted: gone.sorted())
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
