import Foundation
import Observation
import UIKit

/// The Chats tab (docs/CLIENT-PROTOCOL.md, section 7): every chat with its
/// title (or the other people), last message and local unread count, and the
/// people this person may start a chat with.
@MainActor
@Observable
final class ChatsModel {
    private(set) var summaries: [ChatSummary] = []
    private(set) var names: [String: String] = [:]
    private(set) var isLoading = false
    private(set) var hasLoadedOnce = false
    /// People who share a family or an active joint event with this person.
    private(set) var people: [String] = []
    var errorMessage: String?

    let me: String
    let secure: SecureModel
    @ObservationIgnored private let repository: Repository
    @ObservationIgnored private let events: JointEventServer
    @ObservationIgnored private let familyIds: [UUID]

    init(repository: Repository, events: JointEventServer, secure: SecureModel, me: UUID, familyIds: [UUID]) {
        self.repository = repository
        self.events = events
        self.secure = secure
        self.me = me.lowercasedString
        self.familyIds = familyIds
    }

    var chats: [ChatRecord] { summaries.map(\.chat) }

    func displayName(of summary: ChatSummary) -> String {
        ChatText.name(of: summary.chat, title: summary.title, me: me, names: names)
    }

    func preview(of summary: ChatSummary) -> String {
        guard let message = summary.lastMessage, let payload = message.payload else {
            return String(localized: "chats.noMessages")
        }
        let text = ChatRules.preview(of: payload, photoText: String(localized: "chats.photo"))
        if message.senderUser == me { return String(localized: "chats.youPrefix \(text)") }
        return text
    }

    func name(of user: String) -> String { ChatText.personName(user, names: names) }

    // MARK: Loading

    /// Fetches the chats, brings every chat group up to date, then reads the
    /// summaries from the local store.
    func refresh() async {
        isLoading = true
        defer {
            isLoading = false
            hasLoadedOnce = true
        }
        do {
            let list = try await secure.core.chatList()
            await secure.core.syncChats(list)
            summaries = try await secure.core.chatSummaries(list)
            await loadNames(for: list.flatMap(\.memberIds))
        } catch {
            errorMessage = SecureErrorText.message(for: error)
        }
    }

    /// After a realtime change: the list again (new chats appear), without
    /// syncing every group (the change itself was already processed).
    func reload() async {
        do {
            let list = try await secure.core.chatList()
            summaries = try await secure.core.chatSummaries(list)
            await loadNames(for: list.flatMap(\.memberIds))
        } catch {
            // Keep what is shown; the next refresh reports errors.
        }
    }

    private func loadNames(for ids: [String]) async {
        let missing = Set(ids).subtracting(names.keys)
        guard !missing.isEmpty, let loaded = try? await repository.displayNames(userIds: Array(missing)) else { return }
        names.merge(loaded) { _, new in new }
    }

    /// Everyone this person may chat with: their families' members and the
    /// members of active joint events they joined.
    func loadPeople() async {
        var familyMembers: [String] = []
        for familyId in familyIds {
            if let members = try? await repository.members(familyId: familyId) {
                familyMembers += members.map(\.userId.lowercasedString)
                for member in members where !member.displayName.isEmpty {
                    names[member.userId.lowercasedString] = member.displayName
                }
            }
        }
        var eventMembers: [String] = []
        if let list = try? await events.jointEvents() {
            for event in list where !event.isArchived {
                guard let members = try? await events.jointEventMembers(eventId: event.id), members.contains(me) else {
                    continue
                }
                eventMembers += members
            }
        }
        let eligible = ChatRules.eligiblePeople(familyMembers: familyMembers, activeEventMembers: eventMembers, me: me)
        await loadNames(for: Array(eligible))
        people = eligible.sorted { name(of: $0).localizedCaseInsensitiveCompare(name(of: $1)) == .orderedAscending }
    }

    /// Starts (or, with one person, opens the existing) chat.
    func startChat(with selection: Set<String>, title: String) async -> ChatRecord? {
        guard !selection.isEmpty else { return nil }
        let isDirect = ChatRules.isDirect(selection: selection)
        do {
            let chat = try await secure.core.createChat(with: Array(selection), isDirect: isDirect,
                                                        title: isDirect ? nil : title)
            await reload()
            return summaries.first { $0.chat.id == chat.id }?.chat ?? chat
        } catch {
            errorMessage = SecureErrorText.message(for: error)
            return nil
        }
    }
}

/// Names shown for chats and people.
enum ChatText {
    static func personName(_ user: String, names: [String: String]) -> String {
        let name = names[user.lowercased()] ?? ""
        return name.isEmpty ? String(localized: "feed.author.unknown") : name
    }

    static func name(of chat: ChatRecord, title: String?, me: String, names: [String: String]) -> String {
        ChatRules.displayName(for: chat, title: title, me: me, names: names,
                              unknown: String(localized: "feed.author.unknown"),
                              joiner: { ListFormatter.localizedString(byJoining: $0) })
    }
}
