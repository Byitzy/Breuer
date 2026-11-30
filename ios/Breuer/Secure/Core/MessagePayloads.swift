import Foundation

// The plaintexts of the application messages other than feed posts
// (docs/CLIENT-PROTOCOL.md, sections 7 and 9), and of tracker entries. All
// are UTF-8 JSON with `"v":1` and a `"type"`. Unknown types and versions are
// ignored, not errors.

private let payloadVersion = 1

private func jsonEncoder() -> JSONEncoder {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    return encoder
}

/// A chat message (section 7):
///
/// ```json
/// {"v":1,"type":"chat","id":"<uuid>","body":"text","attachments":[...same as posts...],
///  "reply_to":"<message uuid or null>","sent_at":"<ISO>"}
/// ```
struct ChatPayload: Codable, Hashable, Sendable {
    static let type = "chat"

    var id: String
    var body: String
    var attachments: [PostPayload.Attachment]
    /// The `id` (not the server row id) of the message this one answers.
    var replyTo: String?
    var sentAt: Date

    init(id: String, body: String, attachments: [PostPayload.Attachment], replyTo: String?, sentAt: Date) {
        self.id = id.lowercased()
        self.body = body
        self.attachments = attachments
        self.replyTo = replyTo?.lowercased()
        self.sentAt = sentAt
    }

    enum CodingKeys: String, CodingKey {
        case v, type, id, body, attachments
        case replyTo = "reply_to"
        case sentAt = "sent_at"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guard try c.decode(Int.self, forKey: .v) == payloadVersion,
              try c.decode(String.self, forKey: .type) == Self.type else {
            throw DecodingError.dataCorruptedError(forKey: .type, in: c, debugDescription: "not a v1 chat message")
        }
        id = try c.decode(String.self, forKey: .id).lowercased()
        body = try c.decodeIfPresent(String.self, forKey: .body) ?? ""
        attachments = try c.decodeIfPresent([PostPayload.Attachment].self, forKey: .attachments) ?? []
        replyTo = try c.decodeIfPresent(String.self, forKey: .replyTo)?.lowercased()
        guard let date = ISODate.parse(try c.decode(String.self, forKey: .sentAt)) else {
            throw DecodingError.dataCorruptedError(forKey: .sentAt, in: c, debugDescription: "bad sent_at")
        }
        sentAt = date
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(payloadVersion, forKey: .v)
        try c.encode(Self.type, forKey: .type)
        try c.encode(id, forKey: .id)
        try c.encode(body, forKey: .body)
        try c.encode(attachments, forKey: .attachments)
        if let replyTo {
            try c.encode(replyTo, forKey: .replyTo)
        } else {
            try c.encodeNil(forKey: .replyTo)
        }
        try c.encode(ISODate.format(sentAt), forKey: .sentAt)
    }

    func encoded() throws -> Data { try jsonEncoder().encode(self) }

    var fullImage: PostPayload.Attachment? { attachments.first { !$0.isThumbnail && $0.mime.hasPrefix("image/") } }
    var thumbnail: PostPayload.Attachment? { attachments.first { $0.isThumbnail } }
}

/// A group chat's name (section 7): `{"v":1,"type":"chat_title","title":"..."}`.
/// The newest one (highest message id) wins.
struct ChatTitlePayload: Codable, Hashable, Sendable {
    static let type = "chat_title"
    static let maxLength = 100

    var title: String

    init(title: String) { self.title = title }

    enum CodingKeys: String, CodingKey { case v, type, title }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guard try c.decode(Int.self, forKey: .v) == payloadVersion,
              try c.decode(String.self, forKey: .type) == Self.type else {
            throw DecodingError.dataCorruptedError(forKey: .type, in: c, debugDescription: "not a v1 chat title")
        }
        title = String(try c.decode(String.self, forKey: .title).prefix(Self.maxLength))
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(payloadVersion, forKey: .v)
        try c.encode(Self.type, forKey: .type)
        try c.encode(title, forKey: .title)
    }

    func encoded() throws -> Data { try jsonEncoder().encode(self) }
}

/// The key of a tracker entry, sent to the entry's audience group (section 9):
/// `{"v":1,"type":"terms_key","entry_id":"<terms_entries id>","key":"<base64>"}`.
struct TermsKeyPayload: Codable, Hashable, Sendable {
    static let type = "terms_key"

    var entryId: String
    /// The 77-byte `AttachmentKey` encoding.
    var key: Data

    init(entryId: String, key: Data) {
        self.entryId = entryId.lowercased()
        self.key = key
    }

    enum CodingKeys: String, CodingKey {
        case v, type, key
        case entryId = "entry_id"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guard try c.decode(Int.self, forKey: .v) == payloadVersion,
              try c.decode(String.self, forKey: .type) == Self.type else {
            throw DecodingError.dataCorruptedError(forKey: .type, in: c, debugDescription: "not a v1 terms key")
        }
        entryId = try c.decode(String.self, forKey: .entryId).lowercased()
        guard let key = Data(base64Encoded: try c.decode(String.self, forKey: .key)) else {
            throw DecodingError.dataCorruptedError(forKey: .key, in: c, debugDescription: "key is not base64")
        }
        self.key = key
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(payloadVersion, forKey: .v)
        try c.encode(Self.type, forKey: .type)
        try c.encode(entryId, forKey: .entryId)
        try c.encode(key.base64EncodedString(), forKey: .key)
    }

    func encoded() throws -> Data { try jsonEncoder().encode(self) }
}

/// The five statuses of the good-terms tracker.
enum TermsStatus: String, Hashable, Sendable, Codable, CaseIterable, Identifiable {
    case great
    case fine
    case cool
    case notTalking = "not_talking"
    case complicated

    var id: String { rawValue }

    /// Great and fine put the person in the author's circle.
    var isGoodTerms: Bool { self == .great || self == .fine }
}

/// A tracker entry's plaintext (section 9), stored encrypted in
/// `terms_entries.ciphertext`:
///
/// ```json
/// {"v":1,"type":"terms","entry_id":"<uuid>","subject_user":"<uuid>",
///  "status":"great|fine|cool|not_talking|complicated","note":"...","since":"YYYY-MM-DD"}
/// ```
///
/// `entry_id` is the `terms_entries` row id, so a ciphertext copied into
/// another row is refused.
struct TermsEntryPayload: Codable, Hashable, Sendable {
    static let type = "terms"
    static let maxNoteLength = 2000

    var entryId: String
    var subjectUser: String
    var status: TermsStatus
    var note: String
    /// `YYYY-MM-DD`; empty when unknown.
    var since: String

    init(entryId: String, subjectUser: String, status: TermsStatus, note: String, since: String) {
        self.entryId = entryId.lowercased()
        self.subjectUser = subjectUser.lowercased()
        self.status = status
        self.note = note
        self.since = since
    }

    enum CodingKeys: String, CodingKey {
        case v, type, status, note, since
        case entryId = "entry_id"
        case subjectUser = "subject_user"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guard try c.decode(Int.self, forKey: .v) == payloadVersion,
              try c.decode(String.self, forKey: .type) == Self.type else {
            throw DecodingError.dataCorruptedError(forKey: .type, in: c, debugDescription: "not a v1 terms entry")
        }
        entryId = try c.decode(String.self, forKey: .entryId).lowercased()
        subjectUser = try c.decode(String.self, forKey: .subjectUser).lowercased()
        status = try c.decode(TermsStatus.self, forKey: .status)
        note = try c.decodeIfPresent(String.self, forKey: .note) ?? ""
        since = try c.decodeIfPresent(String.self, forKey: .since) ?? ""
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(payloadVersion, forKey: .v)
        try c.encode(Self.type, forKey: .type)
        try c.encode(entryId, forKey: .entryId)
        try c.encode(subjectUser, forKey: .subjectUser)
        try c.encode(status, forKey: .status)
        try c.encode(note, forKey: .note)
        try c.encode(since, forKey: .since)
    }

    func encoded() throws -> Data { try jsonEncoder().encode(self) }

    static func decode(_ plaintext: Data) -> TermsEntryPayload? {
        try? JSONDecoder().decode(TermsEntryPayload.self, from: plaintext)
    }
}

/// `YYYY-MM-DD` for the tracker's "since" (a calendar day, no time zone).
enum TermsDay {
    static func string(from date: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    /// Noon of that day in `calendar`, or nil for anything else.
    static func date(from text: String, calendar: Calendar = .current) -> Date? {
        let parts = text.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
              let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]),
              (1...12).contains(month), (1...31).contains(day) else { return nil }
        let components = DateComponents(year: year, month: month, day: day, hour: 12)
        guard let date = calendar.date(from: components),
              calendar.component(.day, from: date) == day else { return nil }
        return date
    }
}

/// Any application message, by its `type`.
enum AppMessage: Hashable, Sendable {
    case post(PostPayload)
    case chat(ChatPayload)
    case chatTitle(ChatTitlePayload)
    case termsKey(TermsKeyPayload)

    private struct Header: Decodable {
        let v: Int
        let type: String
    }

    static func decode(_ plaintext: Data) -> AppMessage? {
        guard let header = try? JSONDecoder().decode(Header.self, from: plaintext), header.v == payloadVersion else {
            return nil
        }
        let decoder = JSONDecoder()
        switch header.type {
        case PostPayload.postType: return (try? decoder.decode(PostPayload.self, from: plaintext)).map(AppMessage.post)
        case ChatPayload.type: return (try? decoder.decode(ChatPayload.self, from: plaintext)).map(AppMessage.chat)
        case ChatTitlePayload.type:
            return (try? decoder.decode(ChatTitlePayload.self, from: plaintext)).map(AppMessage.chatTitle)
        case TermsKeyPayload.type:
            return (try? decoder.decode(TermsKeyPayload.self, from: plaintext)).map(AppMessage.termsKey)
        default: return nil
        }
    }
}
