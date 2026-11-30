import Foundation

// The local stores next to `PostStore`: decrypted chat messages and the keys
// of tracker entries. Like posts, a device can decrypt each MLS message only
// once, so these copies (and the encrypted backup) are the only readable
// form. Production: `SwiftDataPostStore`; tests: an in-memory store.

/// Everything `SecureCore` keeps on the device.
typealias SecureStore = PostStore & ChatStore & TermsKeyStore

/// What a stored chat message holds.
enum ChatContent: Hashable, Sendable {
    case message(ChatPayload)
    /// A group chat's name (`chat_title`).
    case title(String)
}

/// A decrypted chat message or chat title as kept on the device.
struct ChatMessage: Hashable, Sendable, Identifiable {
    /// `mls_messages.id`; unique and in send order.
    let messageId: Int64
    let groupId: String
    /// The MLS sender (authenticated by the group).
    let senderUser: String
    let senderDevice: String
    let content: ChatContent
    let receivedAt: Date
    let fromBackup: Bool

    var id: Int64 { messageId }

    var payload: ChatPayload? {
        if case .message(let payload) = content { return payload }
        return nil
    }

    var title: String? {
        if case .title(let title) = content { return title }
        return nil
    }

    var sentAt: Date { payload?.sentAt ?? receivedAt }
}

protocol ChatStore: Sendable {
    /// Stores messages and titles (ids already stored or deleted are skipped).
    func saveChatMessages(_ messages: [ChatMessage]) async throws
    /// Messages (not titles) of a chat group, newest first; `beforeId` pages
    /// backwards by message id.
    func chatMessages(groupId: String, beforeId: Int64?, limit: Int) async throws -> [ChatMessage]
    func chatMessage(messageId: Int64) async throws -> ChatMessage?
    /// The message with this payload id in the group (for replies).
    func chatMessage(groupId: String, payloadId: String) async throws -> ChatMessage?
    func allChatMessages() async throws -> [ChatMessage]
    /// The newest `chat_title` of the group.
    func chatTitle(groupId: String) async throws -> ChatMessage?
    /// Messages (not titles) after `afterId` that `excludingUser` did not send.
    func unreadCount(groupId: String, afterId: Int64, excludingUser: String) async throws -> Int
    func lastReadId(groupId: String) async throws -> Int64
    func setLastReadId(_ id: Int64, groupId: String) async throws
}

/// The key of a tracker entry this device can use.
struct TermsKey: Hashable, Sendable {
    let entryId: String
    /// The 77-byte `AttachmentKey` encoding.
    let key: Data
    /// Who sent it: the MLS sender of a `terms_key` message, or this person
    /// for their own entries. Nil for keys restored from the person's own
    /// encrypted backup (trusted, but no longer tied to a sender).
    let senderUser: String?
    /// The audience group it travels in; nil for "only me" entries.
    let groupId: String?
    /// The `terms_key` message that carried it. For the author's own keys of
    /// group entries, nil until it has been sent.
    let messageId: Int64?
    let savedAt: Date

    init(entryId: String, key: Data, senderUser: String?, groupId: String?, messageId: Int64?, savedAt: Date) {
        self.entryId = entryId.lowercased()
        self.key = key
        self.senderUser = senderUser?.lowercased()
        self.groupId = groupId?.lowercased()
        self.messageId = messageId
        self.savedAt = savedAt
    }
}

protocol TermsKeyStore: Sendable {
    /// Adds keys; a key already stored for the same entry is updated (its
    /// group, sender and message id are filled in when the new copy has them).
    func saveTermsKeys(_ keys: [TermsKey]) async throws
    /// Newest first.
    func termsKeys(entryId: String) async throws -> [TermsKey]
    func allTermsKeys() async throws -> [TermsKey]
    func deleteTermsKeys(entryId: String) async throws
    /// The devices of an audience group that have been sent the author's
    /// keys (so devices added later get them too).
    func keyedDevices(groupId: String) async throws -> Set<String>
    func setKeyedDevices(_ devices: Set<String>, groupId: String) async throws
    /// The last time every key of the group was sent (for the daily re-send).
    func keyResend(groupId: String) async throws -> KeyResend?
    func setKeyResend(_ resend: KeyResend, groupId: String) async throws
}

extension TermsKey {
    /// The same key with the fields of `newer` filled in where they are set.
    /// It keeps the time it was first saved, so a key sent again does not
    /// look newer than a later key of the same entry.
    func updated(with newer: TermsKey) -> TermsKey {
        TermsKey(entryId: entryId, key: key, senderUser: senderUser ?? newer.senderUser,
                 groupId: newer.groupId ?? groupId, messageId: newer.messageId ?? messageId,
                 savedAt: savedAt)
    }
}
