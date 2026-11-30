import Foundation

/// The plaintext of a feed post: UTF-8 JSON inside an MLS application
/// message (docs/CLIENT-PROTOCOL.md, section 5).
///
/// ```json
/// {"v":1,"type":"post","id":"<uuid>","body":"text",
///  "attachments":[{"path":"<group_id>/<uuid>","mime":"image/jpeg","w":2048,"h":1536,
///                  "key":"<base64 AttachmentKey bytes>"}],
///  "sent_at":"<ISO 8601>"}
/// ```
struct PostPayload: Codable, Hashable, Sendable {
    struct Attachment: Codable, Hashable, Sendable {
        var path: String
        var mime: String
        var width: Int
        var height: Int
        /// The 77-byte `AttachmentKey` encoding.
        var key: Data
        /// `"thumb"` for the 400 px thumbnail; absent for the full image.
        var role: String?

        var isThumbnail: Bool { role == PostPayload.thumbRole }

        enum CodingKeys: String, CodingKey {
            case path, mime, key, role
            case width = "w"
            case height = "h"
        }

        init(path: String, mime: String, width: Int, height: Int, key: Data, role: String? = nil) {
            self.path = path
            self.mime = mime
            self.width = width
            self.height = height
            self.key = key
            self.role = role
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            path = try c.decode(String.self, forKey: .path)
            mime = try c.decodeIfPresent(String.self, forKey: .mime) ?? "application/octet-stream"
            width = try c.decodeIfPresent(Int.self, forKey: .width) ?? 0
            height = try c.decodeIfPresent(Int.self, forKey: .height) ?? 0
            let keyText = try c.decode(String.self, forKey: .key)
            guard let keyData = Data(base64Encoded: keyText) else {
                throw DecodingError.dataCorruptedError(forKey: .key, in: c, debugDescription: "key is not base64")
            }
            key = keyData
            role = try c.decodeIfPresent(String.self, forKey: .role)
        }

        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(path, forKey: .path)
            try c.encode(mime, forKey: .mime)
            try c.encode(width, forKey: .width)
            try c.encode(height, forKey: .height)
            try c.encode(key.base64EncodedString(), forKey: .key)
            try c.encodeIfPresent(role, forKey: .role)
        }
    }

    static let version = 1
    static let postType = "post"
    static let thumbRole = "thumb"

    var id: String
    var body: String
    var attachments: [Attachment]
    var sentAt: Date

    init(id: String, body: String, attachments: [Attachment], sentAt: Date) {
        self.id = id.lowercased()
        self.body = body
        self.attachments = attachments
        self.sentAt = sentAt
    }

    enum CodingKeys: String, CodingKey {
        case v, type, id, body, attachments
        case sentAt = "sent_at"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let v = try c.decode(Int.self, forKey: .v)
        let type = try c.decode(String.self, forKey: .type)
        guard v == Self.version, type == Self.postType else {
            throw DecodingError.dataCorruptedError(forKey: .type, in: c, debugDescription: "not a v1 post")
        }
        id = try c.decode(String.self, forKey: .id).lowercased()
        body = try c.decodeIfPresent(String.self, forKey: .body) ?? ""
        attachments = try c.decodeIfPresent([Attachment].self, forKey: .attachments) ?? []
        let sent = try c.decode(String.self, forKey: .sentAt)
        guard let date = ISODate.parse(sent) else {
            throw DecodingError.dataCorruptedError(forKey: .sentAt, in: c, debugDescription: "bad sent_at")
        }
        sentAt = date
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(Self.version, forKey: .v)
        try c.encode(Self.postType, forKey: .type)
        try c.encode(id, forKey: .id)
        try c.encode(body, forKey: .body)
        try c.encode(attachments, forKey: .attachments)
        try c.encode(ISODate.format(sentAt), forKey: .sentAt)
    }

    /// UTF-8 JSON for `encrypt_message`.
    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }

    /// Nil for anything that is not a well-formed v1 post (other message
    /// types are ignored, not errors).
    static func decode(_ plaintext: Data) -> PostPayload? {
        try? JSONDecoder().decode(PostPayload.self, from: plaintext)
    }

    var fullImage: Attachment? { attachments.first { !$0.isThumbnail && $0.mime.hasPrefix("image/") } }
    var thumbnail: Attachment? { attachments.first { $0.isThumbnail } }
}

/// ISO 8601 with fractional seconds when writing; accepts both forms.
enum ISODate {
    static func format(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: date)
    }

    static func parse(_ text: String) -> Date? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: text) { return date }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: text)
    }
}

/// Storage paths in bucket `encrypted-media`: `<group_id>/<uuid>`.
enum EncryptedMediaPath {
    static let bucket = "encrypted-media"

    static func make(groupId: String, fileId: UUID = UUID()) -> String {
        "\(groupId.lowercased())/\(fileId.lowercasedString)"
    }

    /// True when `path` lies in `groupId`'s folder (other paths are refused:
    /// a post must not point at another group's files).
    static func belongs(_ path: String, to groupId: String) -> Bool {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        return parts.count == 2 && parts[0] == Substring(groupId.lowercased()) && !parts[1].isEmpty
    }
}
