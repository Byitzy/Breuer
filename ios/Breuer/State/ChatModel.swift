import Foundation
import Observation
import UIKit

/// One conversation: a chat (section 7) or a joint event's chat (section 8).
/// Messages come from the local store of decrypted messages, oldest at the
/// top; new ones arrive through `SecureModel`'s realtime listener.
@MainActor
@Observable
final class ChatModel {
    enum Kind: Equatable {
        case chat(ChatRecord)
        /// A joint event's chat; no title, no members of its own. Writing
        /// stops when the event is archived.
        case eventChat(groupId: String, canWrite: Bool)
    }

    static let pageSize = 50

    private(set) var kind: Kind
    /// Oldest first.
    private(set) var messages: [ChatMessage] = []
    private(set) var title: String?
    private(set) var hasMore = false
    private(set) var isSending = false
    private(set) var hasLoadedOnce = false
    private(set) var names: [String: String]
    var errorMessage: String?

    let me: String
    let secure: SecureModel
    @ObservationIgnored private let repository: Repository
    @ObservationIgnored private let images = DecryptedImageCache.shared

    init(repository: Repository, secure: SecureModel, kind: Kind, me: UUID, names: [String: String]) {
        self.repository = repository
        self.secure = secure
        self.kind = kind
        self.me = me.lowercasedString
        self.names = names
    }

    var groupId: String {
        switch kind {
        case .chat(let chat): chat.groupId
        case .eventChat(let groupId, _): groupId
        }
    }

    var chat: ChatRecord? {
        if case .chat(let chat) = kind { return chat }
        return nil
    }

    var isGroupChat: Bool { chat.map { !$0.isDirect } ?? false }
    var groupState: GroupState? { secure.groupStates[groupId] }
    var revision: Int { secure.chatsRevision[groupId] ?? 0 }

    var canCompose: Bool {
        guard groupState == .ready else { return false }
        if case .eventChat(_, let canWrite) = kind { return canWrite }
        return true
    }

    var displayName: String {
        guard let chat else { return String(localized: "events.chat") }
        return ChatText.name(of: chat, title: title, me: me, names: names)
    }

    func name(of user: String) -> String { ChatText.personName(user, names: names) }

    func isMine(_ message: ChatMessage) -> Bool { message.senderUser == me }

    // MARK: Loading

    func refresh() async {
        defer { hasLoadedOnce = true }
        _ = await secure.syncGroup(groupId)
        if let chat, let list = try? await secure.core.chatList(),
           let fresh = list.first(where: { $0.id == chat.id }) {
            kind = .chat(fresh)
            await loadNames(fresh.memberIds)
        }
        await reloadFromStore()
    }

    func loadNames(_ ids: [String]) async {
        let missing = Set(ids).subtracting(names.keys)
        guard !missing.isEmpty, let loaded = try? await repository.displayNames(userIds: Array(missing)) else { return }
        names.merge(loaded) { _, new in new }
    }

    /// Re-reads the loaded range (after new messages) and marks it read.
    func reloadFromStore() async {
        let count = max(Self.pageSize, messages.count)
        do {
            let page = try await secure.store.chatMessages(groupId: groupId, beforeId: nil, limit: count)
            messages = page.reversed()
            hasMore = page.count == count
            if let chat {
                let titleMessage = try await secure.store.chatTitle(groupId: groupId)
                title = ChatRules.storedTitle(for: chat, titleMessage: titleMessage)
            }
            try? await secure.core.markChatRead(groupId: groupId)
        } catch {
            errorMessage = ErrorText.message(for: error)
        }
    }

    func loadEarlier() async {
        guard hasMore, let first = messages.first else { return }
        do {
            let page = try await secure.store.chatMessages(groupId: groupId, beforeId: first.messageId,
                                                           limit: Self.pageSize)
            messages.insert(contentsOf: page.reversed(), at: 0)
            hasMore = page.count == Self.pageSize
        } catch {
            errorMessage = ErrorText.message(for: error)
        }
    }

    /// The message a reply quotes, if this phone has it.
    func quoted(_ message: ChatMessage) async -> ChatMessage? {
        guard let replyTo = message.payload?.replyTo else { return nil }
        if let loaded = messages.first(where: { $0.payload?.id == replyTo }) { return loaded }
        return try? await secure.store.chatMessage(groupId: groupId, payloadId: replyTo)
    }

    // MARK: Writing

    /// Returns true when the message was sent.
    func send(body: String, photoData: Data?, replyTo: ChatMessage?) async -> Bool {
        let text = InputRules.trimmed(body)
        guard !isSending, canCompose, !text.isEmpty || photoData != nil else { return false }
        isSending = true
        defer { isSending = false }
        var prepared: [PreparedImage] = []
        if let photoData {
            let image = await Task.detached(priority: .userInitiated) {
                ImageProcessing.prepare(from: photoData)
            }.value
            guard let image else {
                errorMessage = String(localized: "error.photoUnreadable")
                return false
            }
            prepared.append(image)
        }
        do {
            let message = try await secure.core.sendChat(groupId: groupId, body: text, images: prepared,
                                                         replyTo: replyTo?.payload?.id)
            if let image = prepared.first, let full = message.payload?.fullImage, let thumb = message.payload?.thumbnail {
                if let ui = UIImage(data: image.full) { images.insert(ui, for: full.path) }
                if let ui = UIImage(data: image.thumbnail) { images.insert(ui, for: thumb.path) }
            }
            await reloadFromStore()
            return true
        } catch {
            errorMessage = SecureErrorText.message(for: error)
            return false
        }
    }

    func rename(to newTitle: String) async -> Bool {
        let text = ChatRules.cleanTitle(newTitle)
        guard isGroupChat, !text.isEmpty else { return false }
        do {
            try await secure.core.setChatTitle(groupId: groupId, title: text)
            await reloadFromStore()
            return true
        } catch {
            errorMessage = SecureErrorText.message(for: error)
            return false
        }
    }

    func addMember(_ person: String) async -> Bool {
        guard let chat else { return false }
        do {
            try await secure.core.addChatMember(person, to: chat)
            await refresh()
            return true
        } catch {
            errorMessage = SecureErrorText.message(for: error)
            return false
        }
    }

    func leave() async -> Bool {
        guard let chat else { return false }
        do {
            try await secure.core.leaveChat(chat)
            return true
        } catch {
            errorMessage = SecureErrorText.message(for: error)
            return false
        }
    }

    // MARK: Photos

    func image(for attachment: PostPayload.Attachment) async -> UIImage? {
        if let cached = images.image(for: attachment.path) { return cached }
        guard let data = try? await secure.core.attachmentData(attachment, groupId: groupId) else { return nil }
        let image = UIImage(data: data)
        if let image { images.insert(image, for: attachment.path) }
        return image
    }
}
