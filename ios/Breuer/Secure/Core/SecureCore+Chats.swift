import Foundation

// Chats (docs/CLIENT-PROTOCOL.md, section 7) and the groups of joint events
// (section 8). Phones only: a web device never founds, joins or writes to a
// chat group.

extension SecureCore {
    private func requireChatDevice() throws {
        guard status == .ready else { throw SecureError.notReady }
        guard platform != .web else { throw SecureError.groupUnavailable }
    }

    /// Starts a chat with `people` (`create_chat`; a direct chat with the same
    /// person returns the existing one), founds its group and adds every
    /// member's phones. A group chat may get a title right away.
    @discardableResult
    func createChat(with people: [String], isDirect: Bool, title: String? = nil) async throws -> ChatRecord {
        try requireChatDevice()
        let others = Array(Set(people.map { $0.lowercased() }).subtracting([userId])).sorted()
        let created = try await server.createChat(memberIds: others, isDirect: isDirect)
        let groupId = created.groupId.lowercased()
        _ = try await syncGroup(id: groupId)
        try? await reconcile(groupId: groupId, triggeredByChange: true, jitter: false)
        if !isDirect, let title = title.map(ChatRules.cleanTitle), !title.isEmpty {
            try await setChatTitle(groupId: groupId, title: title)
        }
        return ChatRecord(id: created.chatId, isDirect: isDirect, groupId: groupId,
                          memberIds: others + [userId], createdAt: clock.now())
    }

    /// Sends a chat message with photos and an optional reply (the `id` of
    /// the message answered). Returns the stored message.
    @discardableResult
    func sendChat(groupId: String, body: String, images: [PreparedImage], replyTo: String?) async throws -> ChatMessage {
        try requireChatDevice()
        let groupId = groupId.lowercased()
        guard try await kind(of: groupId).isChat else { throw SecureError.groupUnavailable }
        var uploaded: [String] = []
        do {
            let attachments = try await encryptImages(images, groupId: groupId, uploaded: &uploaded)
            let payload = ChatPayload(id: UUID().lowercasedString, body: body, attachments: attachments,
                                      replyTo: replyTo, sentAt: clock.now())
            let plaintext = try payload.encoded()
            let messageId = try await locked { try await sendApplicationLocked(plaintext, groupId: groupId) }
            let message = ChatMessage(messageId: messageId, groupId: groupId, senderUser: userId,
                                      senderDevice: try requireEngine().deviceId, content: .message(payload),
                                      receivedAt: clock.now(), fromBackup: false)
            try await store.saveChatMessages([message])
            try await store.setLastReadId(messageId, groupId: groupId)
            try await store.setBackupDirty(true)
            listener?(.chatsChanged(groupId: groupId))
            return message
        } catch {
            if !uploaded.isEmpty { try? await server.removeMedia(paths: uploaded) }
            throw error
        }
    }

    /// Names a group chat (`chat_title`; the newest one wins). The server
    /// never sees it.
    func setChatTitle(groupId: String, title: String) async throws {
        try requireChatDevice()
        let groupId = groupId.lowercased()
        guard try await kind(of: groupId) == .chat else { throw SecureError.groupUnavailable }
        let text = ChatRules.cleanTitle(title)
        let plaintext = try ChatTitlePayload(title: text).encoded()
        let messageId = try await locked { try await sendApplicationLocked(plaintext, groupId: groupId) }
        let message = ChatMessage(messageId: messageId, groupId: groupId, senderUser: userId,
                                  senderDevice: try requireEngine().deviceId, content: .title(text),
                                  receivedAt: clock.now(), fromBackup: false)
        try await store.saveChatMessages([message])
        try await store.setBackupDirty(true)
        listener?(.chatsChanged(groupId: groupId))
    }

    /// `add_chat_member`, then adds the new member's phones right away and
    /// sends the current title again, since new members cannot read the
    /// messages from before they joined (section 5a).
    func addChatMember(_ person: String, to chat: ChatRecord) async throws {
        try requireChatDevice()
        try await server.addChatMember(chatId: chat.id, userId: person.lowercased())
        try? await reconcile(groupId: chat.groupId, triggeredByChange: true, jitter: false)
        if !chat.isDirect, let title = try await store.chatTitle(groupId: chat.groupId.lowercased())?.title,
           !title.isEmpty {
            try? await setChatTitle(groupId: chat.groupId, title: title)
        }
    }

    /// `leave_chat`; the remaining members' devices remove this person's
    /// devices. This phone forgets the group (its messages stay on the phone).
    func leaveChat(_ chat: ChatRecord) async throws {
        try await server.leaveChat(chatId: chat.id)
        try await locked {
            let engine = try requireEngine()
            let bytes = try groupBytes(chat.groupId)
            if try engine.groupIds().contains(bytes) {
                try engine.deleteGroup(bytes)
                try persist()
            }
            try await store.setCursor(0, groupId: chat.groupId)
        }
        listener?(.chatsChanged(groupId: chat.groupId))
    }

    /// The chats this person is in (from the server).
    func chatList() async throws -> [ChatRecord] {
        try await server.chats()
    }

    /// Brings every chat group up to date (welcomes, founding, new messages).
    func syncChats(_ chats: [ChatRecord]) async {
        guard platform != .web else { return }
        for chat in chats {
            _ = try? await syncGroup(id: chat.groupId)
        }
    }

    /// The Chats list, newest activity first, from the local store.
    func chatSummaries(_ chats: [ChatRecord]) async throws -> [ChatSummary] {
        var result: [ChatSummary] = []
        for chat in chats {
            let titleMessage = try await store.chatTitle(groupId: chat.groupId)
            let last = try await store.chatMessages(groupId: chat.groupId, beforeId: nil, limit: 1).first
            let lastRead = try await store.lastReadId(groupId: chat.groupId)
            let unread = try await store.unreadCount(groupId: chat.groupId, afterId: lastRead, excludingUser: userId)
            result.append(ChatSummary(chat: chat, title: ChatRules.storedTitle(for: chat, titleMessage: titleMessage),
                                      lastMessage: last, unread: unread))
        }
        return ChatRules.sorted(result)
    }

    /// The chat is on screen: everything in it counts as read.
    func markChatRead(groupId: String) async throws {
        let groupId = groupId.lowercased()
        guard let newest = try await store.chatMessages(groupId: groupId, beforeId: nil, limit: 1).first else { return }
        if newest.messageId > (try await store.lastReadId(groupId: groupId)) {
            try await store.setLastReadId(newest.messageId, groupId: groupId)
            listener?(.chatsChanged(groupId: groupId))
        }
    }

    // MARK: - Joint events (section 8)

    /// The event's feed and chat group ids (once this person has joined).
    func jointEventGroups(eventId: String) async throws -> (feed: String?, chat: String?) {
        let groups = try await server.eventGroups(eventId: eventId.lowercased())
        return (groups.first { $0.kind == .eventFeed }?.id, groups.first { $0.kind == .eventChat }?.id)
    }
}
