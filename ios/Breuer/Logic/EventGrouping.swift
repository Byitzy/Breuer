import Foundation

/// One section of the Calendar tab: a local calendar day and its events.
struct EventDay: Identifiable, Sendable, Hashable {
    /// Start of the day (in the grouping calendar's time zone).
    let day: Date
    var events: [FamilyEvent]

    var id: Date { day }
}

enum EventGrouping {
    /// Groups events by the local day they start on, days ascending and events
    /// within a day ascending by start time (all-day events first on ties).
    static func groupByDay(_ events: [FamilyEvent], calendar: Calendar = .current) -> [EventDay] {
        let sorted = events.sorted { lhs, rhs in
            if lhs.startsAt != rhs.startsAt { return lhs.startsAt < rhs.startsAt }
            if lhs.allDay != rhs.allDay { return lhs.allDay }
            return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
        }

        var days: [EventDay] = []
        for event in sorted {
            let day = calendar.startOfDay(for: event.startsAt)
            if let last = days.indices.last, days[last].day == day {
                days[last].events.append(event)
            } else {
                days.append(EventDay(day: day, events: [event]))
            }
        }
        return days
    }

    /// The lower bound for "upcoming" events: `starts_at >= start of today`.
    static func startOfToday(now: Date = Date(), calendar: Calendar = .current) -> Date {
        calendar.startOfDay(for: now)
    }

    /// Normalises an all-day event's dates to local midnight so it groups under
    /// the chosen day and satisfies `ends_at >= starts_at`.
    static func normalizedRange(
        start: Date,
        end: Date?,
        allDay: Bool,
        calendar: Calendar = .current
    ) -> (start: Date, end: Date?) {
        guard allDay else { return (start, end) }
        let s = calendar.startOfDay(for: start)
        let e = end.map { calendar.startOfDay(for: $0) }
        return (s, e)
    }
}
