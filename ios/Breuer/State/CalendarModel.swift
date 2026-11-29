import Foundation
import Observation

/// Upcoming events for one family, grouped by day.
@MainActor
@Observable
final class CalendarModel {
    private(set) var days: [EventDay] = []
    private(set) var isLoading = false
    private(set) var hasLoadedOnce = false
    var errorMessage: String?

    let familyId: UUID
    let currentUserId: UUID?
    let role: MemberRole?
    @ObservationIgnored private let repository: Repository
    @ObservationIgnored let headerFormatter = DayHeaderFormatter()
    @ObservationIgnored private let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .none
        f.timeStyle = .short
        return f
    }()
    @ObservationIgnored private let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .none
        return f
    }()
    /// Locale-aware ranges, e.g. "3:00 – 5:00 PM".
    @ObservationIgnored private let sameDayRange: DateIntervalFormatter = {
        let f = DateIntervalFormatter()
        f.dateStyle = .none
        f.timeStyle = .short
        return f
    }()
    @ObservationIgnored private let multiDayRange: DateIntervalFormatter = {
        let f = DateIntervalFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        return f
    }()

    init(repository: Repository, familyId: UUID, currentUserId: UUID?, role: MemberRole?) {
        self.repository = repository
        self.familyId = familyId
        self.currentUserId = currentUserId
        self.role = role
    }

    var canCreateEvents: Bool { Permissions.canCreateEvents(role: role) }

    func canDelete(_ event: FamilyEvent) -> Bool {
        Permissions.canDeleteEvent(createdBy: event.createdBy, currentUserId: currentUserId, role: role)
    }

    func header(for day: Date) -> String {
        headerFormatter.header(for: day)
    }

    /// "All day", "3:00 PM", "3:00 – 5:00 PM" (formatted with the current locale).
    func timeText(for event: FamilyEvent) -> String {
        let calendar = Calendar.current
        if event.allDay {
            if let end = event.endsAt, !calendar.isDate(end, inSameDayAs: event.startsAt) {
                return String(localized: "calendar.allDayUntil \(dateFormatter.string(from: end))")
            }
            return String(localized: "calendar.allDay")
        }
        guard let end = event.endsAt, end > event.startsAt else {
            return timeFormatter.string(from: event.startsAt)
        }
        let formatter = calendar.isDate(end, inSameDayAs: event.startsAt) ? sameDayRange : multiDayRange
        return formatter.string(from: event.startsAt, to: end)
    }

    func refresh() async {
        isLoading = true
        defer {
            isLoading = false
            hasLoadedOnce = true
        }
        do {
            let events = try await repository.upcomingEvents(
                familyId: familyId,
                from: EventGrouping.startOfToday()
            )
            days = EventGrouping.groupByDay(events)
        } catch {
            errorMessage = ErrorText.message(for: error)
        }
    }

    /// Returns true when the event was saved.
    func create(
        title: String,
        allDay: Bool,
        start: Date,
        end: Date?,
        location: String,
        description: String
    ) async -> Bool {
        let range = EventGrouping.normalizedRange(start: start, end: end, allDay: allDay)
        if let end = range.end, end < range.start {
            errorMessage = String(localized: "error.eventEndBeforeStart")
            return false
        }
        let event = NewFamilyEvent(
            familyId: familyId,
            title: InputRules.trimmed(title),
            description: InputRules.trimmed(description),
            location: InputRules.trimmed(location),
            startsAt: range.start,
            endsAt: range.end,
            allDay: allDay
        )
        do {
            _ = try await repository.createEvent(event)
            await refresh()
            return true
        } catch {
            errorMessage = ErrorText.message(for: error)
            return false
        }
    }

    func delete(_ event: FamilyEvent) async {
        do {
            try await repository.deleteEvent(id: event.id)
            for index in days.indices {
                days[index].events.removeAll { $0.id == event.id }
            }
            days.removeAll { $0.events.isEmpty }
        } catch {
            errorMessage = ErrorText.message(for: error)
        }
    }
}
