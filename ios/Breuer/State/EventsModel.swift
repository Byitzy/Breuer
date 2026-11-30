import Foundation
import Observation
import Supabase

/// The Events tab (docs/CLIENT-PROTOCOL.md, section 8): joint events of this
/// person's families, creating one (admins) and linking a family with a code.
@MainActor
@Observable
final class EventsModel {
    private(set) var events: [JointEventRecord] = []
    /// Event id to member user ids.
    private(set) var members: [String: [String]] = [:]
    private(set) var isLoading = false
    private(set) var hasLoadedOnce = false
    var errorMessage: String?

    let me: String
    let memberships: [Membership]
    let currentFamilyId: UUID
    @ObservationIgnored let server: JointEventServer

    init(server: JointEventServer, me: UUID, memberships: [Membership], currentFamilyId: UUID) {
        self.server = server
        self.me = me.lowercasedString
        self.memberships = memberships
        self.currentFamilyId = currentFamilyId
    }

    /// This person's role in each of their families, by lowercase id.
    var myRoles: [String: MemberRole] {
        Dictionary(memberships.map { ($0.family.id.lowercasedString, $0.role) }, uniquingKeysWith: { a, _ in a })
    }

    var currentRole: MemberRole? { myRoles[currentFamilyId.lowercasedString] }
    var currentFamilyName: String {
        memberships.first { $0.family.id == currentFamilyId }?.family.name ?? ""
    }

    var canCreate: Bool { JointEventRules.canCreate(role: currentRole) }
    var canAcceptLink: Bool { JointEventRules.canAcceptLink(role: currentRole) }

    var active: [JointEventRecord] { events.filter { !$0.isArchived } }
    var archived: [JointEventRecord] { events.filter(\.isArchived) }

    func isMember(_ event: JointEventRecord) -> Bool { members[event.id]?.contains(me) ?? false }

    func access(_ event: JointEventRecord) -> JointEventAccess {
        JointEventAccess(event: event, isMember: isMember(event), myRoles: myRoles)
    }

    /// Names of this person's own families, by lowercase id.
    var ownFamilyNames: [String: String] {
        Dictionary(memberships.map { ($0.family.id.lowercasedString, $0.family.name) },
                   uniquingKeysWith: { a, _ in a })
    }

    /// "Breuer and Klein": the families linked to the event.
    func familiesText(_ event: JointEventRecord) -> String {
        JointEventText.families(event, ownNames: ownFamilyNames)
    }

    /// The error to show on a sheet instead of behind it.
    func takeError() -> String {
        defer { errorMessage = nil }
        return errorMessage ?? String(localized: "error.generic")
    }

    func refresh() async {
        isLoading = true
        defer {
            isLoading = false
            hasLoadedOnce = true
        }
        do {
            try await load()
        } catch {
            errorMessage = ErrorText.message(for: error)
        }
    }

    /// After a realtime change: the list again, quietly (the next refresh
    /// reports errors).
    func reload() async {
        try? await load()
    }

    private func load() async throws {
        let list = try await server.jointEvents()
        var loaded: [String: [String]] = [:]
        for event in list {
            loaded[event.id] = (try? await server.jointEventMembers(eventId: event.id)) ?? []
        }
        members = loaded
        events = JointEventRules.sorted(list)
    }

    /// Returns the new event's id.
    func create(title: String) async -> String? {
        let text = InputRules.trimmed(title)
        guard canCreate, !text.isEmpty, text.count <= 200 else { return nil }
        do {
            let id = try await server.createJointEvent(familyId: currentFamilyId.lowercasedString, title: text)
            await refresh()
            return id
        } catch {
            errorMessage = ErrorText.message(for: error)
            return nil
        }
    }

    /// Links the current family to the event of `code`; returns its id.
    func acceptLink(code: String) async -> String? {
        let cleaned = JointEventRules.sanitizeLinkCode(code)
        guard canAcceptLink, cleaned.count == InputRules.inviteCodeLength else { return nil }
        do {
            let id = try await server.acceptJointEventLink(code: cleaned, familyId: currentFamilyId.lowercasedString)
            await refresh()
            return id
        } catch {
            errorMessage = EventErrorText.message(for: error)
            return nil
        }
    }
}

/// Localized phrases for joint events.
enum JointEventText {
    static func families(_ event: JointEventRecord, ownNames: [String: String]) -> String {
        JointEventRules.familiesText(event, ownNames: ownNames, unknown: String(localized: "events.otherFamily")) {
            String(localized: "events.families.and \($0) \($1)")
        }
    }
}

/// Sentences for the joint-event RPC errors.
enum EventErrorText {
    static func message(for error: Error) -> String {
        let text = ((error as? PostgrestError)?.message ?? "").lowercased()
        if text.contains("link code is invalid or expired") { return String(localized: "events.error.code") }
        if text.contains("already linked") { return String(localized: "events.error.alreadyLinked") }
        if text.contains("event_archived") { return String(localized: "events.error.archived") }
        return ErrorText.message(for: error)
    }
}
