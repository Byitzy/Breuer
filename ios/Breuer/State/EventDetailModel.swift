import Foundation
import Observation

/// One joint event: schedule (server-readable, with Hebrew dates), members,
/// joining and leaving, and for admins of a linked family: inviting another
/// family, removing people, archiving. The feed and chat are `FeedModel` and
/// `ChatModel` on the event's groups.
@MainActor
@Observable
final class EventDetailModel {
    private(set) var event: JointEventRecord
    private(set) var members: [String] = []
    private(set) var names: [String: String] = [:]
    private(set) var days: [ScheduleDay] = []
    private(set) var feedGroupId: String?
    private(set) var chatGroupId: String?
    private(set) var linkCode: String?
    private(set) var isWorking = false
    private(set) var hasLoadedOnce = false
    var errorMessage: String?

    let me: String
    let myRoles: [String: MemberRole]
    let secure: SecureModel?
    @ObservationIgnored private let server: JointEventServer
    @ObservationIgnored private let repository: Repository
    /// This person's own families' names.
    @ObservationIgnored private let familyNames: [String: String]
    @ObservationIgnored let headerFormatter = DayHeaderFormatter()
    @ObservationIgnored private let timeRange: DateIntervalFormatter = {
        let f = DateIntervalFormatter()
        f.dateStyle = .none
        f.timeStyle = .short
        return f
    }()
    @ObservationIgnored private let timeOnly: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .none
        f.timeStyle = .short
        return f
    }()

    init(event: JointEventRecord, server: JointEventServer, repository: Repository, secure: SecureModel?,
         me: UUID, myRoles: [String: MemberRole], ownFamilyNames: [String: String]) {
        self.event = event
        self.server = server
        self.repository = repository
        self.secure = secure
        self.me = me.lowercasedString
        self.myRoles = myRoles
        self.familyNames = ownFamilyNames
    }

    var isMember: Bool { members.contains(me) }
    var access: JointEventAccess { JointEventAccess(event: event, isMember: isMember, myRoles: myRoles) }

    /// "Breuer and Klein".
    var familiesText: String { JointEventText.families(event, ownNames: familyNames) }

    func name(of user: String) -> String { ChatText.personName(user, names: names) }

    func header(for day: Date) -> String { headerFormatter.header(for: day) }

    func timeText(for item: ScheduleItemRecord) -> String {
        guard let end = item.endsAt, end > item.startsAt else { return timeOnly.string(from: item.startsAt) }
        return timeRange.string(from: item.startsAt, to: end)
    }

    // MARK: Loading

    func refresh() async {
        defer { hasLoadedOnce = true }
        do {
            try await load()
        } catch {
            errorMessage = EventErrorText.message(for: error)
        }
    }

    /// After a realtime change (members, schedule, archiving): quietly.
    func reload() async {
        try? await load()
    }

    private func load() async throws {
        if let fresh = try await server.jointEvents().first(where: { $0.id == event.id }) {
            event = fresh
        }
        members = try await server.jointEventMembers(eventId: event.id)
        days = ScheduleGrouping.groupByDay(try await server.schedule(eventId: event.id))
        if let loaded = try? await repository.displayNames(userIds: members) {
            names.merge(loaded) { _, new in new }
        }
        if isMember, let secure {
            let groups = try await secure.core.jointEventGroups(eventId: event.id)
            feedGroupId = groups.feed
            chatGroupId = groups.chat
        } else {
            feedGroupId = nil
            chatGroupId = nil
        }
    }

    private func perform(_ body: () async throws -> Void) async -> Bool {
        isWorking = true
        defer { isWorking = false }
        do {
            try await body()
            return true
        } catch {
            errorMessage = EventErrorText.message(for: error)
            return false
        }
    }

    // MARK: Membership

    func join() async {
        guard access.canJoin else { return }
        if await perform({ try await server.joinJointEvent(eventId: event.id) }) { await refresh() }
    }

    func leave() async {
        if await perform({ try await server.leaveJointEvent(eventId: event.id) }) { await refresh() }
    }

    func remove(_ user: String) async {
        guard access.canRemoveMembers else { return }
        if await perform({ try await server.removeJointEventMember(eventId: event.id, userId: user) }) {
            await refresh()
        }
    }

    func archive() async {
        guard access.canArchive else { return }
        if await perform({ try await server.archiveJointEvent(eventId: event.id) }) { await refresh() }
    }

    func createLink() async {
        guard access.canInviteFamily else { return }
        var code: String?
        if await perform({ code = try await server.createJointEventLink(eventId: event.id) }) { linkCode = code }
    }

    // MARK: Schedule

    func save(_ draft: ScheduleItemDraft, replacing item: ScheduleItemRecord?) async -> Bool {
        var clean = draft
        clean.title = InputRules.trimmed(draft.title)
        clean.location = InputRules.trimmed(draft.location)
        clean.notes = InputRules.trimmed(draft.notes)
        guard access.canEditSchedule else { return false }
        guard ScheduleGrouping.isValid(clean) else {
            errorMessage = String(localized: "error.eventEndBeforeStart")
            return false
        }
        let saved = await perform {
            if let item {
                try await server.updateScheduleItem(id: item.id, clean)
            } else {
                try await server.addScheduleItem(eventId: event.id, clean)
            }
        }
        if saved { await refresh() }
        return saved
    }

    func delete(_ item: ScheduleItemRecord) async {
        guard access.canEditSchedule else { return }
        if await perform({ try await server.deleteScheduleItem(id: item.id) }) { await refresh() }
    }
}
