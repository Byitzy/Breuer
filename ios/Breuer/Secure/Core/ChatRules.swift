import Foundation

// Pure decisions for chats (docs/CLIENT-PROTOCOL.md, section 7), kept apart
// from I/O so they can be unit-tested.

/// One row of the Chats list.
struct ChatSummary: Hashable, Sendable, Identifiable {
    let chat: ChatRecord
    /// The newest `chat_title` (group chats only).
    let title: String?
    let lastMessage: ChatMessage?
    /// Messages from others since this phone last showed the chat.
    let unread: Int

    var id: String { chat.id }

    /// When the chat last changed: its newest message, else its creation.
    var lastActivity: Date { lastMessage?.sentAt ?? chat.createdAt }
}

enum ChatRules {
    static let maxMembers = 256

    /// The other people in the chat (for a direct chat, exactly one).
    static func otherMembers(of chat: ChatRecord, me: String) -> [String] {
        chat.memberIds.filter { $0 != me.lowercased() }
    }

    /// Direct chats have no title; a group chat shows its newest title, if any.
    static func storedTitle(for chat: ChatRecord, titleMessage: ChatMessage?) -> String? {
        guard !chat.isDirect, let title = titleMessage?.title else { return nil }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// What the list and the chat screen show as the name: the group title,
    /// else the names of the others (for a direct chat, the other person).
    static func displayName(for chat: ChatRecord, title: String?, me: String,
                            names: [String: String], unknown: String, joiner: ([String]) -> String) -> String {
        if let title { return title }
        let others = otherMembers(of: chat, me: me).map { names[$0].flatMap { $0.isEmpty ? nil : $0 } ?? unknown }
        if others.isEmpty { return unknown }
        return joiner(others.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending })
    }

    /// Newest activity first.
    static func sorted(_ summaries: [ChatSummary]) -> [ChatSummary] {
        summaries.sorted { lhs, rhs in
            if lhs.lastActivity != rhs.lastActivity { return lhs.lastActivity > rhs.lastActivity }
            return lhs.chat.id < rhs.chat.id
        }
    }

    /// The people this person may chat with: anyone who shares a family, or
    /// an active joint event they both joined (`can_chat_with`).
    static func eligiblePeople(familyMembers: [String], activeEventMembers: [String], me: String) -> Set<String> {
        Set((familyMembers + activeEventMembers).map { $0.lowercased() }).subtracting([me.lowercased()])
    }

    /// People who can still be added to a group chat.
    static func addable(to chat: ChatRecord, eligible: Set<String>) -> Set<String> {
        guard !chat.isDirect else { return [] }
        return eligible.subtracting(chat.memberIds)
    }

    /// A new chat with exactly one other person is a direct chat.
    static func isDirect(selection: Set<String>) -> Bool { selection.count == 1 }

    /// The direct chat with `person`, if there is one already.
    static func directChat(with person: String, in chats: [ChatRecord], me: String) -> ChatRecord? {
        let wanted = Set([person.lowercased(), me.lowercased()])
        return chats.first { $0.isDirect && Set($0.memberIds) == wanted }
    }

    /// A chat title as sent: whitespace (new lines too) collapsed to single
    /// spaces, trimmed, at most 100 characters.
    static func cleanTitle(_ text: String) -> String {
        String(text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ").prefix(ChatTitlePayload.maxLength))
    }

    /// The text shown for a reply's quote, or for a message in the list.
    static func preview(of payload: ChatPayload, photoText: String) -> String {
        let body = payload.body.trimmingCharacters(in: .whitespacesAndNewlines)
        if !body.isEmpty { return String(body.prefix(140)) }
        return payload.fullImage != nil ? photoText : ""
    }
}
