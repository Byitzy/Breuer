import Foundation

/// Client-side mirror of the joint-event rules in
/// supabase/migrations/20261129000002_encryption.sql (section 8 of
/// docs/CLIENT-PROTOCOL.md). The server is the source of truth; these only
/// decide which controls to show.
struct JointEventAccess: Equatable, Sendable {
    let isActive: Bool
    /// In `joint_event_members`.
    let isMember: Bool
    /// This person's roles in the families linked to the event.
    let linkedRoles: [MemberRole]

    init(event: JointEventRecord, isMember: Bool, myRoles: [String: MemberRole]) {
        isActive = !event.isArchived
        self.isMember = isMember
        linkedRoles = event.familyIds.compactMap { myRoles[$0.lowercased()] }
    }

    var isInLinkedFamily: Bool { !linkedRoles.isEmpty }
    var isLinkedAdmin: Bool { linkedRoles.contains(.admin) }

    /// `join_joint_event`: members of a linked family, while active.
    var canJoin: Bool { isActive && !isMember && isInLinkedFamily }
    var canLeave: Bool { isMember }
    /// `can_edit_joint_schedule`: members who are an adult or admin in a
    /// linked family, while active.
    var canEditSchedule: Bool {
        isActive && isMember && linkedRoles.contains { $0 == .admin || $0 == .adult }
    }
    /// `create_joint_event_link`: admins of a linked family, while active.
    var canInviteFamily: Bool { isActive && isLinkedAdmin }
    /// `remove_joint_event_member`: admins of a linked family.
    var canRemoveMembers: Bool { isLinkedAdmin }
    /// `archive_joint_event`: admins of a linked family.
    var canArchive: Bool { isActive && isLinkedAdmin }
    /// `is_group_family_admin` for the event feed: admins of a linked family
    /// may delete other people's posts (and their photos), archived or not.
    var canDeleteOthersPosts: Bool { isLinkedAdmin }
    /// Archived events are read-only (`post_mls_message` refuses new posts).
    var canPost: Bool { isActive && isMember }
    /// The event chat is phones only; this app is one.
    var canChat: Bool { isActive && isMember }
}

enum JointEventRules {
    /// `create_joint_event`: family admins only.
    static func canCreate(role: MemberRole?) -> Bool { role == .admin }

    /// `accept_joint_event_link`: an admin of the family being linked.
    static func canAcceptLink(role: MemberRole?) -> Bool { role == .admin }

    /// Active events first (by title), then archived ones.
    static func sorted(_ events: [JointEventRecord]) -> [JointEventRecord] {
        events.sorted { lhs, rhs in
            if lhs.isArchived != rhs.isArchived { return !lhs.isArchived }
            let order = lhs.title.localizedCaseInsensitiveCompare(rhs.title)
            if order != .orderedSame { return order == .orderedAscending }
            return lhs.id < rhs.id
        }
    }

    /// The linked families as one phrase, for example "Breuer and Klein" or
    /// "Breuer, Klein and Weiss": the creating family first, then by name.
    /// A family's name comes from `ownNames` (this person's families), else
    /// from the event (`familyNames`); `unknown` if neither has it. `and`
    /// joins the last two ("%1$@ and %2$@", in Yiddish with "און").
    static func familiesText(_ event: JointEventRecord, ownNames: [String: String], unknown: String,
                             and: (String, String) -> String) -> String {
        func name(_ id: String) -> String {
            let text = ownNames[id] ?? event.familyNames[id] ?? ""
            return text.isEmpty ? unknown : text
        }
        let creator = event.createdByFamily.flatMap { id in event.familyIds.contains(id) ? id : nil }
        let others = event.familyIds.filter { $0 != creator }.map(name).sorted {
            $0.localizedCaseInsensitiveCompare($1) == .orderedAscending
        }
        let names = (creator.map { [name($0)] } ?? []) + others
        guard let last = names.last else { return "" }
        guard names.count > 1 else { return last }
        return and(names.dropLast().joined(separator: ", "), last)
    }

    /// Link codes look like invite codes: 8 letters and digits.
    static func sanitizeLinkCode(_ raw: String) -> String {
        InputRules.sanitizeInviteCode(raw)
    }
}

/// One day of an event's schedule.
struct ScheduleDay: Identifiable, Hashable, Sendable {
    let day: Date
    var items: [ScheduleItemRecord]

    var id: Date { day }
}

enum ScheduleGrouping {
    /// Items by the local day they start on; days and items ascending.
    static func groupByDay(_ items: [ScheduleItemRecord], calendar: Calendar = .current) -> [ScheduleDay] {
        let sorted = items.sorted { lhs, rhs in
            if lhs.startsAt != rhs.startsAt { return lhs.startsAt < rhs.startsAt }
            return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
        }
        var days: [ScheduleDay] = []
        for item in sorted {
            let day = calendar.startOfDay(for: item.startsAt)
            if let last = days.indices.last, days[last].day == day {
                days[last].items.append(item)
            } else {
                days.append(ScheduleDay(day: day, items: [item]))
            }
        }
        return days
    }

    /// A schedule item needs a title (1 to 200 characters) and an end that is
    /// not before its start.
    static func isValid(_ draft: ScheduleItemDraft) -> Bool {
        let title = InputRules.trimmed(draft.title)
        guard !title.isEmpty, title.count <= 200 else { return false }
        if let end = draft.endsAt, end < draft.startsAt { return false }
        return draft.location.count <= 500 && draft.notes.count <= 5000
    }
}
